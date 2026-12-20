// Services,VisualizationEngine.swift
// Real-time FFT spectrum analyzer and chunked audio waveform generator with disk caching.

import AVFoundation
import Accelerate
import QuartzCore
import Combine

/// Engine responsible for real-time FFT spectrum analysis and 64-bar track waveform generation.
@MainActor
final class VisualizationEngine: ObservableObject {
    static let shared = VisualizationEngine()

    @Published var isRunning = false
    @Published var mode: VisualizationMode = .off
    @Published var waveformData: [Float] = Array(repeating: 0, count: 64)

    /// Dedicated observable holder for high-frequency 32-band spectrum updates.
    @MainActor
    final class SpectrumHolder: ObservableObject {
        @Published var data: [Float] = Array(repeating: 0, count: 32)
    }
    let spectrumHolder = SpectrumHolder()

    var spectrumData: [Float] {
        get { spectrumHolder.data }
        set { spectrumHolder.data = newValue }
    }

    /// Available audio visualization rendering modes.
    enum VisualizationMode: String, CaseIterable {
        case off = "Off"
        case spectrum = "Spectrum"
        case waveform = "Waveform"
        case circular = "Circular"
    }

    private(set) var currentTrack: Track? = nil
    private var currentAudioFile: AVAudioFile?
    var currentSampleRate: Double = 44100.0
    nonisolated(unsafe) private var fftSetup: FFTSetup?
    private let bufferSize = 2048
    private let spectrumBands = 32
    private var sampleRingBuffer = [Float]()
    private var lastProcessTime: Double = 0
    private var decayTask: Task<Void, Never>?
    nonisolated(unsafe) private var observerTokens: [any NSObjectProtocol] = []

    // Scratch buffers to avoid repeated heap reallocations during FFT
    private var windowedBuffer = [Float](repeating: 0, count: 2048)
    private var realPartBuffer = [Float](repeating: 0, count: 1024)
    private var imagPartBuffer = [Float](repeating: 0, count: 1024)
    private var magnitudesBuffer = [Float](repeating: 0, count: 1024)
    private var spectrumBuffer = [Float](repeating: 0, count: 32)
    
    private lazy var hannWindow: [Float] = {
        var window = [Float](repeating: 0, count: bufferSize)
        vDSP_hann_window(&window, vDSP_Length(bufferSize), Int32(vDSP_HANN_DENORM))
        return window
    }()

    private init() {
        fftSetup = vDSP_create_fftsetup(vDSP_Length(log2(Float(bufferSize))), FFTRadix(kFFTRadix2))

        let t1 = NotificationCenter.default.addObserver(
            forName: .trackChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let track = notification.object as? Track
            MainActor.assumeIsolated {
                if let track {
                    self?.loadWaveformForTrack(track)
                }
            }
        }
        observerTokens.append(t1)

        let t2 = NotificationCenter.default.addObserver(
            forName: .waveformCacheModeChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                if let track = self.currentTrack {
                    self.loadWaveformForTrack(track)
                }
            }
        }
        observerTokens.append(t2)
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    /// Synchronizes the active visualization mode with persisted user settings on app launch.
    func syncModeWithSettings() {
        if let savedMode = VisualizationMode(rawValue: SettingsManager.shared.visualizationMode) {
            self.mode = savedMode
            if savedMode != .off {
                isRunning = true
            }
        }
    }

    /// Starts visualization processing.
    func start() {
        decayTask?.cancel()
        decayTask = nil
        guard !isRunning else { return }
        isRunning = true
    }

    /// Stops visualization processing and clears active buffers.
    func stop() {
        decayTask?.cancel()
        decayTask = nil
        isRunning = false
        currentAudioFile = nil
        sampleRingBuffer.removeAll()
        spectrumData = Array(repeating: 0, count: spectrumBands)
        waveformData = Array(repeating: 0, count: 64)
        lastProcessTime = 0
    }

    /// Smoothly decays live spectrum and circular energy bars to zero when playback pauses.
    func decayToSilence() {
        sampleRingBuffer.removeAll()
        guard isRunning, mode == .spectrum || mode == .circular else { return }
        decayTask?.cancel()
        decayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let decayFactor: Float = 0.78
            let threshold: Float = 0.005

            for _ in 0..<45 {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard !Task.isCancelled, self.isRunning else { break }

                var hasRemainingEnergy = false

                var nextSpectrum = self.spectrumData
                for i in nextSpectrum.indices {
                    let scaled = nextSpectrum[i] * decayFactor
                    if scaled > threshold {
                        nextSpectrum[i] = scaled
                        hasRemainingEnergy = true
                    } else {
                        nextSpectrum[i] = 0
                    }
                }
                self.spectrumData = nextSpectrum

                if self.mode == .circular {
                    var nextWave = self.waveformData
                    for i in nextWave.indices {
                        let scaled = nextWave[i] * decayFactor
                        if scaled > threshold {
                            nextWave[i] = scaled
                            hasRemainingEnergy = true
                        } else {
                            nextWave[i] = 0
                        }
                    }
                    self.waveformData = nextWave
                }

                if !hasRemainingEnergy {
                    break
                }
            }

            guard !Task.isCancelled else { return }
            self.sampleRingBuffer.removeAll()
            self.spectrumData = Array(repeating: 0, count: self.spectrumBands)
            if self.mode == .circular {
                self.waveformData = Array(repeating: 0, count: 64)
            }
            self.decayTask = nil
        }
    }

    /// Updates the active visualization mode, persists the setting, and triggers waveform loading if needed.
    func setMode(_ mode: VisualizationMode) {
        self.mode = mode
        SettingsManager.shared.setVisualizationMode(mode.rawValue)

        if mode != .off {
            start()
        } else {
            stop()
        }

        if mode == .waveform {
            let targetTrack = currentTrack ?? PlayerViewModel.shared?.currentTrack
            if let track = targetTrack {
                loadWaveformForTrack(track)
            }
        }

        NotificationCenter.default.post(name: NSNotification.Name("visualizationModeChanged"), object: nil)
    }

    /// Processes incoming mono PCM audio tap samples for real-time spectrum and circular visualizers.
    func processSamples(_ samples: [Float]) {
        guard isRunning, mode != .off else { return }
        guard mode == .spectrum || mode == .circular else { return }
        decayTask?.cancel()
        decayTask = nil

        let fpsLimit = SettingsManager.shared.spectrumFPSLimit
        if fpsLimit > 0 {
            let now = CACurrentMediaTime()
            let minInterval = 1.0 / Double(fpsLimit)
            guard now - lastProcessTime >= minInterval else { return }
            lastProcessTime = now
        }

        // Replenish buffer avoiding expensive removeFirst array memory shifting
        if samples.count >= bufferSize {
            sampleRingBuffer = Array(samples.suffix(bufferSize))
        } else {
            sampleRingBuffer.append(contentsOf: samples)
            if sampleRingBuffer.count > bufferSize {
                sampleRingBuffer = Array(sampleRingBuffer.suffix(bufferSize))
            }
        }
        guard sampleRingBuffer.count >= bufferSize else { return }

        let monoSamples = sampleRingBuffer

        if mode == .waveform {
            // Static waveform is already loaded from the audio file
        } else if mode == .circular {
            let chunkSize = monoSamples.count / 64
            var waveform = [Float](repeating: 0, count: 64)
            for i in 0..<64 {
                let start = i * chunkSize
                let end = min(start + chunkSize, monoSamples.count)
                var maxAmp: Float = 0
                for j in start..<end {
                    maxAmp = max(maxAmp, abs(monoSamples[j]))
                }
                waveform[i] = min(maxAmp * 1.5, 1.0)
            }
            self.waveformData = waveform
        }

        if mode == .spectrum || mode == .circular {
            processSpectrumImproved(monoSamples)
        }
    }

    /// Stores a reference to the currently playing `AVAudioFile`.
    func setAudioFile(_ file: AVAudioFile) {
        currentAudioFile = file
    }

    // MARK: - Waveform Loading (with Cache)

    /// Loads or asynchronously computes the 64-bar RMS waveform for the specified track.
    func loadWaveformForTrack(_ track: Track) {
        self.currentTrack = track
        let cacheMode = SettingsManager.shared.waveformCacheMode

        guard cacheMode != "off" || mode == .waveform else { return }

        let trackURL = track.url
        let duration = track.duration
        let trackID = track.id

        Task { [weak self] in
            // 1. Check cache first
            if cacheMode != "off",
               let cached = WaveformCache.shared.get(for: trackURL) {
                await MainActor.run {
                    guard self?.currentTrack?.id == trackID else { return }
                    self?.waveformData = cached.samples
                }
                return
            }

            // 2. Compute in the background without blocking MainActor or playback
            let samples = await Task.detached(priority: .utility) {
                await Self.computeWaveform(for: track)
            }.value

            // 3. Save to cache when caching is enabled (passive or active)
            if cacheMode != "off" {
                await WaveformCache.shared.set(
                    for: trackURL,
                    samples: samples,
                    duration: duration
                )
            }

            // 4. Update displayed waveform if this track is still active
            await MainActor.run {
                guard self?.currentTrack?.id == trackID else { return }
                self?.waveformData = samples
            }
        }
    }

    /// Triggers waveform generation for the provided or currently active track.
    func generateWaveformForCurrentTrack(track: Track? = nil) {
        if let target = track ?? currentTrack ?? PlayerViewModel.shared?.currentTrack {
            loadWaveformForTrack(target)
        }
    }

    /// Pre-computes and caches the waveform for an upcoming track in the background without overwriting the current UI waveform.
    func preloadWaveform(for track: Track) {
        let cacheMode = SettingsManager.shared.waveformCacheMode
        guard cacheMode != "off" else { return }

        let trackURL = track.url
        let duration = track.duration

        Task.detached(priority: .utility) {
            if WaveformCache.shared.get(for: trackURL) != nil {
                return
            }

            let samples = await Self.computeWaveform(for: track)

            await WaveformCache.shared.set(
                for: trackURL,
                samples: samples,
                duration: duration
            )
        }
    }

    // MARK: - Public Active Caching Helper

    /// Generates or retrieves 64 normalized waveform bars for a given file URL and optional track slice.
    nonisolated func generateWaveformSamples(for url: URL, duration: TimeInterval, track: Track? = nil) async -> [Float] {
        if let cached = WaveformCache.shared.get(for: url) {
            return cached.samples
        }

        let realURL: URL = {
            if url.fragment?.hasPrefix("cue_") == true {
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                components?.fragment = nil
                return components?.url ?? url
            }
            return url
        }()

        let didAccess = SecurityScopeManager.shared.startAccessing(realURL)
        defer {
            if didAccess {
                SecurityScopeManager.shared.stopAccessing(realURL)
            }
        }

        guard let file = MediaFormatDetector.openAudioFile(for: realURL) else {
            return Array(repeating: 0, count: 64)
        }

        return Self.generateRawWaveform(from: file, track: track)
    }

    // MARK: - Pure Background Calculations (nonisolated static)

    /// Opens the audio file for a track and computes its 64-bar waveform off the main thread.
    nonisolated private static func computeWaveform(for track: Track) async -> [Float] {
        let realURL: URL = {
            if track.url.fragment?.hasPrefix("cue_") == true {
                var components = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
                components?.fragment = nil
                return components?.url ?? track.url
            }
            return track.url
        }()

        let didAccess = SecurityScopeManager.shared.startAccessing(realURL)
        defer {
            if didAccess {
                SecurityScopeManager.shared.stopAccessing(realURL)
            }
        }

        guard let file = MediaFormatDetector.openAudioFile(for: realURL) else {
            return Array(repeating: 0, count: 64)
        }
        return generateRawWaveform(from: file, track: track)
    }

    /// Streams audio in small fixed-size chunks to compute 64 normalized RMS bars without allocating the entire track in RAM.
    nonisolated private static func generateRawWaveform(from file: AVAudioFile, track: Track?) -> [Float] {
        let startTime = track?.cueStartTime ?? 0
        let sampleRate = max(1.0, file.processingFormat.sampleRate)
        let totalFrames = file.length
        let startFrame = max(0, min(AVAudioFramePosition(startTime * sampleRate), totalFrames))
        let availableFrames = max(0, totalFrames - startFrame)

        let rawTargetFrames: AVAudioFramePosition
        if let duration = track?.duration, duration > 0 {
            let durFrames = AVAudioFramePosition(duration * sampleRate)
            rawTargetFrames = min(durFrames, availableFrames)
        } else {
            rawTargetFrames = availableFrames
        }

        // Cap analysis to at most 10 minutes of samples to keep computation fast on long mixes
        let maxAnalyzedFrames = AVAudioFramePosition(sampleRate * 600.0)
        let sampleCount = Int(min(rawTargetFrames, maxAnalyzedFrames))
        guard sampleCount > 0 else {
            return Array(repeating: 0, count: 64)
        }

        // Read in fixed 32K-frame chunks (~256 KB buffer) to prevent Jetsam OOM on iOS with Hi-Res or full-album FLAC/WAV files
        let readChunkCapacity: AVAudioFrameCount = 32768
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: readChunkCapacity) else {
            return Array(repeating: 0, count: 64)
        }

        file.framePosition = startFrame

        let channelCount = Int(file.processingFormat.channelCount)
        let bucketSize = max(1, sampleCount / 64)

        var sumSquares = [Float](repeating: 0, count: 64)
        var sampleCounts = [Float](repeating: 0, count: 64)

        var framesProcessed = 0
        while framesProcessed < sampleCount {
            let remaining = sampleCount - framesProcessed
            let framesToRead = AVAudioFrameCount(min(Int(readChunkCapacity), remaining))
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: framesToRead)
            } catch {
                break
            }

            let readCount = Int(buffer.frameLength)
            guard readCount > 0, let channelData = buffer.floatChannelData else { break }

            // Distribute this chunk's frames across the 64 buckets using vDSP
            var offsetInChunk = 0
            while offsetInChunk < readCount {
                let globalFrame = framesProcessed + offsetInChunk
                let bucketIndex = min(63, globalFrame / bucketSize)
                let nextBucketStartGlobal = (bucketIndex < 63) ? ((bucketIndex + 1) * bucketSize) : sampleCount
                let framesUntilNextBucket = max(1, nextBucketStartGlobal - globalFrame)
                let span = min(readCount - offsetInChunk, framesUntilNextBucket)

                for ch in 0..<channelCount {
                    var sq: Float = 0
                    vDSP_svesq(channelData[ch].advanced(by: offsetInChunk), 1, &sq, vDSP_Length(span))
                    sumSquares[bucketIndex] += sq
                    sampleCounts[bucketIndex] += Float(span)
                }

                offsetInChunk += span
            }

            framesProcessed += readCount
        }

        var waveform = [Float](repeating: 0, count: 64)
        for i in 0..<64 {
            waveform[i] = sampleCounts[i] > 0 ? sqrt(sumSquares[i] / sampleCounts[i]) : 0
        }

        let minRMS = waveform.min() ?? 0
        let maxRMS = waveform.max() ?? 1.0
        if maxRMS > minRMS {
            let range = maxRMS - minRMS
            for i in 0..<waveform.count {
                waveform[i] = (waveform[i] - minRMS) / range
            }
        }

        return waveform
    }

    // MARK: - Spectrum Analysis

    /// Performs a 2048-point Hann-windowed real FFT and maps magnitudes to 32 logarithmic frequency bands.
    private func processSpectrumImproved(_ samples: [Float]) {
        guard samples.count >= bufferSize else { return }
        let halfSize = bufferSize / 2

        // 1. Apply Hann window
        vDSP_vmul(samples, 1, hannWindow, 1, &windowedBuffer, 1, vDSP_Length(bufferSize))

        // 2. Pack real signal into even-odd split complex representation for vDSP_fft_zrip
        for i in 0..<halfSize {
            realPartBuffer[i] = windowedBuffer[2 * i]
            imagPartBuffer[i] = windowedBuffer[2 * i + 1]
        }

        // 3. Execute forward real FFT
        realPartBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagPartBuffer.withUnsafeMutableBufferPointer { imagPtr in
                var splitComplex = DSPSplitComplex(
                    realp: realPtr.baseAddress!,
                    imagp: imagPtr.baseAddress!
                )

                if let fftSetup = fftSetup {
                    vDSP_fft_zrip(
                        fftSetup,
                        &splitComplex,
                        1,
                        vDSP_Length(log2(Float(bufferSize))),
                        FFTDirection(kFFTDirection_Forward)
                    )
                }
            }
        }

        // 4. Compute vector magnitudes sqrt(re^2 + im^2)
        realPartBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagPartBuffer.withUnsafeMutableBufferPointer { imagPtr in
                var splitComplex = DSPSplitComplex(
                    realp: realPtr.baseAddress!,
                    imagp: imagPtr.baseAddress!
                )
                vDSP_zvabs(&splitComplex, 1, &magnitudesBuffer, 1, vDSP_Length(halfSize))
            }
        }

        let normFactor = Float(bufferSize)
        for i in 0..<halfSize {
            magnitudesBuffer[i] /= normFactor
        }

        // 5. Distribute logarithmically across 32 frequency bands (30 Hz to 16 kHz)
        let minFrequency: Float = 30.0
        let maxFrequency: Float = 16000.0
        let nyquist: Float = Float(currentSampleRate > 0 ? currentSampleRate / 2.0 : 22050.0)
        let binWidth = nyquist / Float(halfSize)

        for i in 0..<spectrumBands {
            spectrumBuffer[i] = 0
        }

        let logMin = log10(minFrequency)
        let logMax = log10(min(maxFrequency, nyquist))
        let logStep = (logMax - logMin) / Float(spectrumBands)

        for i in 0..<spectrumBands {
            let freqLow = pow(10, logMin + Float(i) * logStep)
            let freqHigh = pow(10, logMin + Float(i + 1) * logStep)

            let rawBinLow = max(1, Int(freqLow / binWidth))
            let binLow = min(halfSize - 1, rawBinLow)
            let binHigh = min(halfSize - 1, max(binLow, Int(freqHigh / binWidth)))

            guard binLow <= binHigh else { continue }

            var maxMag: Float = 0
            var sumMag: Float = 0
            var count: Float = 0

            for j in binLow...binHigh {
                let m = magnitudesBuffer[j]
                if m > maxMag { maxMag = m }
                sumMag += m
                count += 1
            }

            let avgMag = count > 0 ? sumMag / count : 0
            // Blend peak and average values for responsive transient reaction without high-band attenuation
            let bandVal = maxMag * 0.7 + avgMag * 0.3

            // Pink-noise tilt compensation to balance lower average energy at high frequencies
            let centerFreq = sqrt(freqLow * freqHigh)
            let tilt = pow(centerFreq / 1000.0, 0.35)

            spectrumBuffer[i] = bandVal * tilt
        }

        // 6. Apply user-configured sensitivity multiplier
        let mult = Float(SettingsManager.shared.spectrumMultiplier)
        for i in 0..<spectrumBands {
            spectrumBuffer[i] = spectrumBuffer[i] * mult
        }

        // 7. Dynamic logarithmic compression (dB-like perceptual scaling)
        if SettingsManager.shared.spectrumProcessingEnabled {
            let compMultiplier: Float = 9.0
            let maxPossible = log10(1 + compMultiplier)
            for i in 0..<spectrumBands {
                let compressed = log10(1 + min(spectrumBuffer[i], 1.5) * compMultiplier) / maxPossible
                spectrumBuffer[i] = min(max(compressed, 0.0), 1.0)
            }
        }

        // 8. Temporal attack/decay smoothing
        let smoothDecay = SettingsManager.shared.spectrumSmoothDecayEnabled
        let decayFactor: Float = smoothDecay ? 0.15 : 0.7

        var newSpectrumData = self.spectrumData
        for i in 0..<min(spectrumBands, newSpectrumData.count) {
            let target = spectrumBuffer[i]
            let current = newSpectrumData[i]

            if target > current {
                newSpectrumData[i] = current + (target - current) * 0.7
            } else {
                newSpectrumData[i] = current + (target - current) * decayFactor
            }
        }
        self.spectrumData = newSpectrumData
    }
}
