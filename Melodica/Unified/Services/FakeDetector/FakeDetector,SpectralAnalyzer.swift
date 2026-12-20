// FakeDetector,SpectralAnalyzer.swift
// Multi-window Welch power spectrum analyzer computing cutoff frequency, low-wall cliffs, edge steps, and HF energy ratios.

import Foundation
import AVFoundation
import Accelerate

/// Holds the aggregated spectral cutoff, edge step, noise floor, and shape metrics for an audio file.
nonisolated struct SpectralReading {
    let cutoffHz: Double           // final cutoff frequency (after low-wall fallback)
    let cutoffSliceHz: Double      // slice-based cutoff reading
    let cutoffEnergyHz: Double     // energy-based cutoff reading
    let cutoffStdHz: Double
    let edgeStepDb: Double
    let floorAboveDb: Double
    let residualFloorDb: Double
    let energyRatio: Double
    let isLowWall: Bool
    let lowWallHz: Double
    let dropCutoffHz: Double
    let dropDb: Double
    let dropConfidence: Double
    let spectrumSummary: String
    let hfSlopeDbPerKhz: Double
    let energyAbove18k: Double
}

/// Computes Welch-averaged power spectra across 1 to 3 time windows to measure spectral cutoff and wall characteristics.
nonisolated enum SpectralAnalysis {

    static let windowSeconds: Double = 30.0

    /// Analyzes the audio file at `url` and returns a `SpectralReading`, or `nil` if the file cannot be read.
    nonisolated static func analyze(
        url: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) -> SpectralReading? {
        guard let file = MediaFormatDetector.openAudioFile(for: url) else { return nil }
        let format = file.processingFormat
        let sampleRate = Int(format.sampleRate)
        let totalFrames = file.length
        let duration = Double(totalFrames) / format.sampleRate

        let windowsCount = duration > 90 ? 3 : 1
        let windowFrames = Int(windowSeconds * format.sampleRate)
        let usableFrames = min(windowFrames, Int(totalFrames))
        guard usableFrames > 4096 else { return nil }

        let fftSize = 8192
        let binWidth = Double(sampleRate) / Double(fftSize)
        let nyquist = Double(sampleRate) / 2.0

        // Per-window metrics (cutoff already accounts for low-wall fallback).
        struct WindowReading {
            let cutoff: Double
            let lowWall: Double
            let edgeStep: Double
            let floorAbove: Double
            let energyRatio: Double
            let powerDb: [Float]
        }
        var readings: [WindowReading] = []
        var middlePower: [Float]? = nil

        for w in 0..<windowsCount {
            // Center window around (w+1)/(n+1) of total duration.
            let fraction = Double(w + 1) / Double(windowsCount + 1)
            let centerFrame = Double(totalFrames) * fraction
            var startFrame = AVAudioFramePosition(centerFrame - Double(usableFrames) / 2.0)
            if startFrame < 0 { startFrame = 0 }
            guard startFrame + AVAudioFramePosition(usableFrames) <= totalFrames else { continue }

            file.framePosition = startFrame
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(usableFrames)
            ) else { continue }
            do { try file.read(into: buffer) } catch { continue }
            guard let ch = buffer.floatChannelData else { continue }
            let frameLen = Int(buffer.frameLength)
            guard frameLen >= fftSize else { continue }

            var mono = [Float](repeating: 0, count: frameLen)
            let chCount = Int(buffer.format.channelCount)
            let scale = 1.0 / Float(chCount)
            for c in 0..<chCount {
                let src = ch[c]
                for i in 0..<frameLen { mono[i] += src[i] * scale }
            }

            guard let power = computePowerSpectrum(mono, fftSize: fftSize) else { continue }
            let (sliceCut, _, lowWall) = detectCutoffFromPower(
                power, binWidth: binWidth, sampleRate: sampleRate
            )

            // If detectCutoffFromPower returned "no edge", fall back to lowWall if finite.
            let noEdge = isNoEdgeReading(
                sliceCut, sampleRate: sampleRate, binWidth: binWidth,
                nBins: power.count
            )
            let effectiveCutoff: Double
            if noEdge, lowWall.isFinite {
                effectiveCutoff = lowWall
            } else if sliceCut > 0 {
                effectiveCutoff = sliceCut
            } else {
                continue
            }

            // Compute per-window edge step, floor above edge, and HF energy ratio.
            let (es, fa, er) = computeWindowMetrics(
                mono: mono, sampleRate: sampleRate, cutoffHz: effectiveCutoff
            )

            readings.append(WindowReading(
                cutoff: effectiveCutoff,
                lowWall: lowWall,
                edgeStep: es,
                floorAbove: fa,
                energyRatio: er,
                powerDb: power
            ))

            if windowsCount == 1 || w == windowsCount / 2 {
                middlePower = power
            }

            onProgress?(Double(w + 1) / Double(windowsCount))
        }

        guard !readings.isEmpty else { return nil }

        // Select the window with the minimum cutoff frequency (a transcode cuts HF across all windows).
        let minIdx = readings.indices.min(by: {
            readings[$0].cutoff < readings[$1].cutoff
        })!
        let finalCutoff = readings[minIdx].cutoff
        // Take edgeStep and floorAbove from the same minimum-cutoff window.
        let edgeStep = readings[minIdx].edgeStep
        let floorAbove = readings[minIdx].floorAbove
        // Take minimum energy ratio across windows.
        let energyRatio = readings.map { $0.energyRatio }.min() ?? 0
        // Take lowWallHz from the minimum-cutoff window or the first valid reading.
        let lowWallHz: Double = {
            if readings[minIdx].lowWall.isFinite { return readings[minIdx].lowWall }
            return readings.compactMap { $0.lowWall.isFinite ? $0.lowWall : nil }.first ?? .nan
        }()

        // Cutoff standard deviation across windows (NaN when only one window is used).
        let cutoffs = readings.map { $0.cutoff }
        let std: Double = cutoffs.count > 1 ? standardDeviation(cutoffs) : .nan

        // Residual floor in dB (computed only for near-Nyquist 320 kbps gate).
        var residual: Double = .nan
        if 0.85 * nyquist <= finalCutoff && finalCutoff < 0.94 * nyquist {
            residual = computeResidualFloorDb(
                url: url, sampleRate: sampleRate,
                totalFrames: totalFrames, format: format
            ) ?? .nan
        }

        // Spectral shape analysis on the middle window for UI display.
        let shape: SpectralShapeAnalyzer.ShapeReading
        if let power = middlePower {
            shape = SpectralShapeAnalyzer.analyze(
                powerDb: power, binWidth: binWidth, sampleRate: sampleRate
            )
        } else {
            shape = SpectralShapeAnalyzer.ShapeReading(
                dropCutoffHz: .nan, dropDb: 0, dropConfidence: 0,
                spectrumSummary: "", hfSlopeDbPerKhz: .nan, energyAbove18k: .nan
            )
        }

        // isLowWall is true when the final cutoff lies in [2000, 14000) Hz.
        let isLowWall = FLACDetectiveConstants.isLowWallReading(finalCutoff)

        return SpectralReading(
            cutoffHz: finalCutoff,
            cutoffSliceHz: finalCutoff,
            cutoffEnergyHz: .nan,
            cutoffStdHz: std,
            edgeStepDb: edgeStep,
            floorAboveDb: floorAbove,
            residualFloorDb: residual,
            energyRatio: energyRatio,
            isLowWall: isLowWall,
            lowWallHz: lowWallHz,
            dropCutoffHz: shape.dropCutoffHz,
            dropDb: shape.dropDb,
            dropConfidence: shape.dropConfidence,
            spectrumSummary: shape.spectrumSummary,
            hfSlopeDbPerKhz: shape.hfSlopeDbPerKhz,
            energyAbove18k: shape.energyAbove18k
        )
    }

    /// Computes a Welch-averaged magnitude spectrum (in dB) across the window using 50%-overlapping Hann frames.
    nonisolated private static func computePowerSpectrum(
        _ audio: [Float], fftSize: Int
    ) -> [Float]? {
        guard audio.count >= fftSize else { return nil }
        let hop = fftSize / 2
        let half = fftSize / 2

        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        // Accumulate linear magnitudes |X| across frames before converting to 20*log10.
        var accMag = [Float](repeating: 0, count: half)
        var count = 0
        var start = 0

        while start + fftSize <= audio.count {
            var block = Array(audio[start..<(start + fftSize)])
            vDSP_vmul(block, 1, hann, 1, &block, 1, vDSP_Length(fftSize))

            var real = [Float](repeating: 0, count: half)
            var imag = [Float](repeating: 0, count: half)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    block.withUnsafeMutableBufferPointer { bp in
                        bp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }

            // vDSP packs DC in real[0], Nyquist in imag[0], and bins 1..half-1 as standard complex pairs.
            for j in 1..<half {
                accMag[j] += (real[j] * real[j] + imag[j] * imag[j]).squareRoot()
            }

            count += 1
            start += hop
        }

        guard count > 0 else { return nil }

        var powerDb = [Float](repeating: -160, count: half)
        let inv = 1.0 / Float(count)
        for j in 1..<half {
            let m = accMag[j] * inv
            powerDb[j] = m > 1e-10 ? 20 * log10(m) : -160
        }
        return powerDb
    }
    /// Returns true if the detected cutoff sits at Nyquist or the top FFT bin (indicating no spectral edge was found).
    nonisolated private static func isNoEdgeReading(
        _ cutoffHz: Double, sampleRate: Int, binWidth: Double, nBins: Int
    ) -> Bool {
        let nyq = Double(sampleRate) / 2.0
        let lastBinHz = Double(nBins - 1) * binWidth
        return cutoffHz >= 0.999 * nyq || cutoffHz >= lastBinHz - 1e-6
    }

    /// Computes edge step (dB), noise floor above edge (dB), and HF energy ratio from an in-memory mono window.
    nonisolated private static func computeWindowMetrics(
        mono: [Float], sampleRate: Int, cutoffHz: Double
    ) -> (edgeStep: Double, floorAbove: Double, energyRatio: Double) {
        let fftSize = 8192
        let half = fftSize / 2
        guard mono.count >= fftSize else { return (.nan, .nan, 0) }

        let start = max(0, (mono.count - fftSize) / 2)
        var block = Array(mono[start..<(start + fftSize)])

        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        vDSP_vmul(block, 1, hann, 1, &block, 1, vDSP_Length(fftSize))

        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return (.nan, .nan, 0)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                block.withUnsafeMutableBufferPointer { bp in
                    bp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
        var powerDb = [Float](repeating: -160, count: half)
        for j in 1..<half {
            let p = real[j] * real[j] + imag[j] * imag[j]
            powerDb[j] = p > 1e-20 ? 10 * log10(p) : -160
        }

        let binWidth = Double(sampleRate) / Double(fftSize)
        let refLo = Int(10000.0 / binWidth)
        let refHi = min(half - 1, Int(14000.0 / binWidth))
        guard refLo < refHi else { return (.nan, .nan, 0) }
        var refSum: Float = 0
        for j in refLo...refHi { refSum += powerDb[j] }
        let refLvl = refSum / Float(refHi - refLo + 1)

        let cutoffBin = Int(cutoffHz / binWidth)
        guard cutoffBin >= refHi else { return (.nan, .nan, 0) }

        // Edge step: maximum drop across adjacent 250 Hz cells around cutoff.
        let cellBins = max(1, Int(250.0 / binWidth))
        var maxStep: Float = 0
        let searchLo = max(refHi, cutoffBin - 4 * cellBins)
        let searchHi = min(half - 1 - cellBins, cutoffBin + 4 * cellBins)
        if searchLo < searchHi {
            var j = searchLo
            while j < searchHi {
                let jn = min(half - 1, j + cellBins)
                var sumA: Float = 0, sumB: Float = 0
                var countA = 0, countB = 0
                for k in j..<jn { sumA += powerDb[k]; countA += 1 }
                for k in jn..<min(half, jn + cellBins) { sumB += powerDb[k]; countB += 1 }
                if countA > 0 && countB > 0 {
                    let step = (sumA / Float(countA)) - (sumB / Float(countB))
                    if step > maxStep { maxStep = step }
                }
                j += cellBins
            }
        }

        // Floor above edge.
        let floorStart = min(half - 1, cutoffBin + Int(1000.0 / binWidth))
        let floorEnd = min(half - 1, Int(0.993 * Double(sampleRate) / 2.0 / binWidth))
        var floor: Float = .nan
        if floorEnd > floorStart + 4 {
            var vals: [Float] = []
            for j in floorStart...floorEnd { vals.append(powerDb[j] - refLvl) }
            vals.sort()
            floor = vals[vals.count / 2]
        }

        // HF energy ratio.
        let loBin = max(1, Int(1000.0 / binWidth))
        let hiBin = Int(15000.0 / binWidth)
        var totalE: Double = 0
        var hiE: Double = 0
        for j in loBin..<half {
            let e = pow(10.0, Double(powerDb[j]) / 10.0)
            totalE += e
            if j >= hiBin { hiE += e }
        }
        let ratio = totalE > 0 ? hiE / totalE : 0

        return (
            Double(maxStep),
            floor.isNaN ? .nan : Double(floor),
            ratio
        )
    }

    /// Computes the residual noise floor in `[0.85, 0.94] * Nyquist` when needed for the near-Nyquist 320 kbps gate.
    nonisolated private static func computeResidualFloorDb(
        url: URL, sampleRate: Int,
        totalFrames: AVAudioFramePosition, format: AVAudioFormat
    ) -> Double? {
        let fftSize = 8192
        let half = fftSize / 2
        let start = max(0, Int(totalFrames) / 2 - fftSize / 2)
        guard start + fftSize <= totalFrames else { return nil }

        guard let file = MediaFormatDetector.openAudioFile(for: url) else { return nil }
        file.framePosition = AVAudioFramePosition(start)
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(fftSize)
        ) else { return nil }
        do { try file.read(into: buffer) } catch { return nil }
        guard let ch = buffer.floatChannelData else { return nil }
        let chCount = Int(buffer.format.channelCount)
        var mono = [Float](repeating: 0, count: fftSize)
        let scale = 1.0 / Float(chCount)
        for c in 0..<chCount {
            let src = ch[c]
            for i in 0..<fftSize { mono[i] += src[i] * scale }
        }

        var hann = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&hann, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        vDSP_vmul(mono, 1, hann, 1, &mono, 1, vDSP_Length(fftSize))

        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                mono.withUnsafeMutableBufferPointer { mp in
                    mp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
        var powerDb = [Float](repeating: -160, count: half)
        for j in 1..<half {
            let p = real[j] * real[j] + imag[j] * imag[j]
            powerDb[j] = p > 1e-20 ? 10 * log10(p) : -160
        }

        let binWidth = Double(sampleRate) / Double(fftSize)
        let refLo = Int(10000.0 / binWidth)
        let refHi = min(half - 1, Int(14000.0 / binWidth))
        guard refLo < refHi else { return nil }
        var refSum: Float = 0
        for j in refLo...refHi { refSum += powerDb[j] }
        let refLvl = refSum / Float(refHi - refLo + 1)

        let resStart = Int(0.85 * Double(sampleRate) / 2.0 / binWidth)
        let resEnd = min(half - 1, Int(0.94 * Double(sampleRate) / 2.0 / binWidth))
        guard resEnd > resStart + 4 else { return nil }
        var vals: [Float] = []
        for j in resStart...resEnd { vals.append(powerDb[j] - refLvl) }
        vals.sort()
        return Double(vals[vals.count / 2])
    }

    /// Returns `(sliceHz, energyHz=NaN, lowWallHz)` from a Welch power spectrum.
    nonisolated private static func detectCutoffFromPower(
        _ powerDb: [Float], binWidth: Double, sampleRate: Int
    ) -> (sliceHz: Double, energyHz: Double, lowWallHz: Double) {
        let half = powerDb.count
        let refLo = Int(10000.0 / binWidth)
        let refHi = min(half - 1, Int(14000.0 / binWidth))
        guard refLo < refHi else { return (0, .nan, .nan) }

        var refSum: Float = 0
        for j in refLo...refHi { refSum += powerDb[j] }
        let refLvl = refSum / Float(refHi - refLo + 1)

        let noiseLo = min(half - 1, Int(21000.0 / binWidth))
        let noiseHi = min(half - 1, Int(23000.0 / binWidth))
        var noiseLvl: Float = -160
        if noiseHi > noiseLo {
            var s: Float = 0
            var n = 0
            for j in noiseLo...noiseHi { s += powerDb[j]; n += 1 }
            if n > 0 { noiseLvl = s / Float(n) }
        }

        let threshold = max(refLvl - 30.0, noiseLvl + 5.0)
        var cutoffBin = half - 1
        for j in stride(from: half - 2, through: 1, by: -1) {
            if powerDb[j] > threshold {
                cutoffBin = min(half - 1, j + 2)
                break
            }
        }
        let sliceHz = Double(cutoffBin) * binWidth

        var lowWallHz: Double = .nan
        if sliceHz >= Double(sampleRate) / 2.0 - 500 {
            if let lw = detectLowWall(powerDb, binWidth: binWidth) {
                lowWallHz = lw
            }
        }
        return (sliceHz, .nan, lowWallHz)
    }

    nonisolated private static func detectLowWall(
        _ powerDb: [Float], binWidth: Double
    ) -> Double? {
        let maxBin = min(powerDb.count - 1, Int(FLACDetectiveConstants.lowWallMaxHz / binWidth))
        let cellBins = max(1, Int(500.0 / binWidth))
        guard maxBin > 3 * cellBins else { return nil }

        for j in stride(from: maxBin - 2 * cellBins, through: 4, by: -cellBins) {
            guard j - cellBins >= 1 else { continue }
            var sumA: Float = 0, sumB: Float = 0
            for k in (j - cellBins)..<j { sumA += powerDb[k] }
            for k in j..<min(powerDb.count, j + cellBins) { sumB += powerDb[k] }
            let avgA = sumA / Float(cellBins)
            let avgB = sumB / Float(cellBins)
            let step = avgA - avgB
            if step < Float(FLACDetectiveConstants.lowWallMinStepDb) { continue }

            var maxAbove: Float = -200
            for k in min(powerDb.count - 1, j + cellBins)..<maxBin {
                if powerDb[k] > maxAbove { maxAbove = powerDb[k] }
            }
            if maxAbove < avgB + Float(FLACDetectiveConstants.lowWallMinSilenceDb) {
                return Double(j) * binWidth
            }
        }
        return nil
    }

    nonisolated static func median(_ arr: [Double]) -> Double {
        guard !arr.isEmpty else { return .nan }
        let s = arr.sorted()
        // np.median for even count returns the average of the two center elements.
        if s.count % 2 == 0 {
            return (s[s.count / 2 - 1] + s[s.count / 2]) / 2.0
        }
        return s[s.count / 2]
    }

    nonisolated static func standardDeviation(_ arr: [Double]) -> Double {
        guard arr.count > 1 else { return 0 }
        let m = arr.reduce(0, +) / Double(arr.count)
        let v = arr.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(arr.count)
        return v.squareRoot()
    }
}
