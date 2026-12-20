// FakeDetector,LossyAnalyzer.swift
// Evaluates lossy audio files (MP3, AAC, Vorbis, Opus) by comparing declared bitrate against spectral cutoff and R16 granule holes.

import Foundation

/// Analyzes lossy audio files to detect up-encoded or double-encoded bitrates.
nonisolated enum LossyAnalyzer {

    /// Holds the complete lossy bitrate comparison result and verdict.
    struct Analysis: Sendable {
        let declaredKbps: Int
        let spectralKbps: Int
        let spectralSource: String       // "cutoff" | "energyRatio" | "r16" | "none"
        let cutoffHz: Double
        let r16Holes: Double
        let r16Offset: Int
        let ratio: Double
        let steps: Int                    // legacy field for UI display; not used in score calculation
        let score: Int
        let verdict: VerdictResult
        let confidence: String
        let reasons: [String]
    }

    // MARK: - Bitrate estimators

    /// Estimates the upper bitrate ceiling from the Rule 16 MP3 granule hole ratio.
    /// Calibrated on Musopen (5828 honest + fake files) with separate thresholds for 44.1 kHz and 48 kHz.
    nonisolated static func ceilingFromR16(_ holes: Double, sampleRate: Int) -> Int? {
        if holes.isNaN { return nil }
        switch sampleRate {
        case 44100:
            if holes >= 3.72 { return 96 }
            if holes >= 3.01 { return 128 }
            if holes >= 2.25 { return 160 }
            if holes >= 1.66 { return 192 }
            if holes >= 1.39 { return 224 }
            if holes >= 1.30 { return 256 }
            return 320
        case 48000:
            if holes >= 6.15 { return 96 }
            if holes >= 5.17 { return 128 }
            if holes >= 3.59 { return 160 }
            if holes >= 2.32 { return 192 }
            if holes >= 1.60 { return 224 }
            if holes >= 1.32 { return 256 }
            return 320
        default:
            return nil
        }
    }

    /// Estimates bitrate from the spectral cutoff frequency when the cutoff lies significantly below Nyquist.
    nonisolated static func spectralFromCutoff(
        cutoffHz: Double,
        sampleRate: Int,
        declaredKbps: Int,
        codec: LossyCodec
    ) -> Int? {
        guard cutoffHz > 0 else { return nil }
        let nyquist = Double(sampleRate) / 2.0
        guard cutoffHz < nyquist - 500 else { return nil }
        let table = FLACDetectiveConstants.signatures(for: codec, sampleRate: sampleRate)
        for sig in table {
            if cutoffHz >= sig.lo && cutoffHz < sig.hi {
                return sig.kbps
            }
        }
        return nil
    }

    /// Deprecated energy-ratio bitrate estimator (disabled in primary pipeline due to genre-dependent HF content).
    nonisolated static func spectralFromEnergyRatio(_ er: Double) -> Int? {
        if er.isNaN { return nil }
        if er < 0.0005 { return nil }
        if er < 0.0020 { return 96 }
        if er < 0.0050 { return 128 }
        if er < 0.0085 { return 160 }
        if er < 0.0105 { return 192 }
        if er < 0.0115 { return 224 }
        if er < 0.0130 { return 256 }
        return 320
    }

    // MARK: - Public entry

    /// Compares the file's declared bitrate against spectral and granule-grid estimates to produce a verdict.
    nonisolated static func analyze(
        declaredKbps: Int,
        cutoffHz: Double,
        sampleRate: Int,
        energyRatio: Double,
        r16Holes: Double,
        r16Offset: Int,
        isVBR: Bool,
        codec: LossyCodec
    ) -> Analysis {

        var reasons: [String] = []

        // AAC, Opus, and Vorbis cutoff boundaries vary by encoder and sample rate; note limitations for UI.
        switch codec {
        case .aac:
            reasons.append(NSLocalizedString("reason_aac_not_verifiable", comment: ""))
        case .opus:
            reasons.append(NSLocalizedString("reason_opus_not_verifiable", comment: ""))
        case .vorbis:
            reasons.append(NSLocalizedString("reason_vorbis_approximate", comment: ""))
        default:
            break
        }

        guard declaredKbps > 0 else {
            return Analysis(
                declaredKbps: 0, spectralKbps: 0, spectralSource: "none",
                cutoffHz: cutoffHz, r16Holes: r16Holes, r16Offset: r16Offset,
                ratio: 0, steps: 0, score: 0, verdict: .authentic,
                confidence: NSLocalizedString("verdict_authentic", comment: ""),
                reasons: ["Declared bitrate unknown"]
            )
        }

        let nyquist = Double(sampleRate) / 2.0
        let cutoffNearNyquist = cutoffHz >= nyquist - 500

        // 1. Cutoff is the primary signal when it sits noticeably below Nyquist.
        let cutoffSpectral = spectralFromCutoff(
            cutoffHz: cutoffHz,
            sampleRate: sampleRate,
            declaredKbps: declaredKbps,
            codec: codec
        )

        // 2. energyRatio is disabled as a primary signal (genre-dependent HF energy).
        let energySpectral: Int? = nil

        // 3. r16 is the final fallback for CBR files without a cutoff signature.
        let r16Spectral: Int? = {
            guard cutoffSpectral == nil, energySpectral == nil, !isVBR else { return nil }
            return ceilingFromR16(r16Holes, sampleRate: sampleRate)
        }()

        let spectral: Int
        let source: String
        if let c = cutoffSpectral {
            spectral = c
            source = "cutoff"
            reasons.append("Cutoff: declared \(declaredKbps) kbps, spectral cutoff \(Int(cutoffHz)) Hz → ~\(c) kbps")
        } else if let e = energySpectral {
            spectral = e
            source = "energyRatio"
            reasons.append("Cutoff at Nyquist; energy above 15 kHz (\(String(format: "%.4f", energyRatio))) → ~\(e) kbps")
        } else if let r = r16Spectral {
            spectral = r
            source = "r16"
            reasons.append("R16: declared \(declaredKbps) kbps, holes ratio \(String(format: "%.2f", r16Holes)) → ceiling ~\(r) kbps (corroboration only)")
        } else if cutoffNearNyquist && isVBR {
            // VBR with cutoff near Nyquist has no reliable spectral signature.
            return Analysis(
                declaredKbps: declaredKbps, spectralKbps: 0, spectralSource: "none",
                cutoffHz: cutoffHz, r16Holes: r16Holes, r16Offset: r16Offset,
                ratio: 0, steps: 0, score: 0, verdict: .notAssessed,
                confidence: NSLocalizedString("verdict_not_assessed", comment: ""),
                reasons: ["VBR with cutoff at Nyquist — no reliable spectral signature"]
            )
        } else {
            return Analysis(
                declaredKbps: declaredKbps, spectralKbps: 0, spectralSource: "none",
                cutoffHz: cutoffHz, r16Holes: r16Holes, r16Offset: r16Offset,
                ratio: 0, steps: 0, score: 0, verdict: .notAssessed,
                confidence: NSLocalizedString("verdict_not_assessed", comment: ""),
                reasons: reasons + ["Neither cutoff nor energyRatio measurable"]
            )
        }

        let ratio = Double(declaredKbps) / Double(spectral)

        // steps is kept for UI compatibility; score uses ratio directly.
        let ladder = [96, 128, 160, 192, 224, 256, 320]
        let declaredIdx = nearestIdx(declaredKbps, ladder: ladder)
        let spectralIdx = nearestIdx(spectral, ladder: ladder)
        let steps = max(0, declaredIdx - spectralIdx)

        // Score by ratio (more lenient for VBR where declared bitrate is an average).
        let score: Int
        if isVBR {
            if ratio < 1.30 {
                score = 0
                reasons.append("VBR: declared≈\(declaredKbps), spectral≈\(spectral) — within tolerance")
            } else if ratio < 1.55 {
                score = 31
                reasons.append("VBR: declared≈\(declaredKbps), spectral≈\(spectral) — mild mismatch")
            } else if ratio < 1.90 {
                score = 55
                reasons.append("VBR: declared≈\(declaredKbps), spectral≈\(spectral) — 2× mismatch")
            } else {
                score = 86
                reasons.append("VBR: declared≈\(declaredKbps), spectral≈\(spectral) — severe mismatch")
            }
        } else {
            if ratio < 1.15 {
                score = 0
                reasons.append("CBR: declared \(declaredKbps), spectral \(spectral) — agree")
            } else if ratio < 1.35 {
                score = 31
                reasons.append("CBR: declared \(declaredKbps), spectral \(spectral) — borderline")
            } else if ratio < 1.55 {
                score = 55
                reasons.append("CBR: declared \(declaredKbps), spectral \(spectral) — suspicious")
            } else {
                score = 86
                reasons.append("CBR: declared \(declaredKbps), spectral \(spectral) — fake certain")
            }
        }

        // Suspected double-encode MP3: declared 320 kbps, but spectral measured 224 or 256 kbps in score range [31, 86).
        let isSuspectedDoubleEncode = codec == .mp3
            && declaredKbps == 320
            && (spectral == 224 || spectral == 256)
            && score >= 31 && score < 86

        let verdict: VerdictResult
        let confidence: String
        if isSuspectedDoubleEncode {
            verdict = .suspectedDoubleEncode
            confidence = NSLocalizedString("verdict_suspected_double", comment: "")
            reasons.append(NSLocalizedString("reason_suspected_double_encode", comment: ""))
        } else {
            // Vorbis windows are broad; cap maximum score at suspicious (55).
            let cappedScore: Int = (codec == .vorbis && score >= 86) ? 55 : score
            switch cappedScore {
            case 86...:
                verdict = .fakeCertain
                confidence = NSLocalizedString("verdict_fake_certain", comment: "")
            case 55...:
                verdict = .suspicious
                confidence = NSLocalizedString("verdict_suspicious_single_family", comment: "")
            case 31...:
                verdict = .warning
                confidence = NSLocalizedString("verdict_warning", comment: "")
            default:
                verdict = .authentic
                confidence = NSLocalizedString("verdict_authentic", comment: "")
            }
        }

        return Analysis(
            declaredKbps: declaredKbps,
            spectralKbps: spectral,
            spectralSource: source,
            cutoffHz: cutoffHz,
            r16Holes: r16Holes,
            r16Offset: r16Offset,
            ratio: ratio,
            steps: steps,
            score: score,
            verdict: verdict,
            confidence: confidence,
            reasons: reasons
        )
    }

    nonisolated private static func nearestIdx(_ kbps: Int, ladder: [Int]) -> Int {
        var best = 0
        var bestDiff = Int.max
        for (i, v) in ladder.enumerated() {
            let d = abs(v - kbps)
            if d < bestDiff { bestDiff = d; best = i }
        }
        return best
    }
}
