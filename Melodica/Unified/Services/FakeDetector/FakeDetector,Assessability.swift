// FakeDetector,Assessability.swift
// Validates whether an audio file meets minimum sample rate, duration, RMS, and spectrum requirements for bitrate analysis.

import Foundation
import AVFoundation

/// Determines whether the forensic transcode rules can meaningfully evaluate an audio file.
/// Port of `analysis/assessability.py`.
nonisolated enum Assessability {

    // Below this sample rate there is no frequency band above 16 kHz for transcode rules to inspect.
    static let minAssessableRateHz = 32000

    // Digital silence floor below which there is no measurable signal.
    static let silenceFloorRms = 1e-6

    // Frame-based witness arithmetic (stereo_image.MIN_FRAMES = 16, FFT_SIZE = 2048, HOP = 1024).
    static let stereoFftSize = 2048
    static let stereoHop = 1024
    static let stereoMinFrames = 16
    static let minAssessableSamples = stereoFftSize + stereoHop * (stereoMinFrames - 1)

    /// Returns a human-readable reason why the file cannot be assessed, or `nil` if assessable.
    static func unassessableReason(
        sampleRate: Int?,
        durationS: Double?,
        cutoffFreq: Double?,
        rms: Double?
    ) -> String? {
        guard let sr = sampleRate else {
            return "the sample rate could not be read"
        }
        if sr < minAssessableRateHz {
            return "sampled at \(sr) Hz, below \(minAssessableRateHz) Hz — there is no band here for the transcode rules to read"
        }
        if let r = rms, r.isFinite, r <= silenceFloorRms {
            return "there is no measurable signal in this file"
        }
        guard let cut = cutoffFreq, cut.isFinite, cut > 0 else {
            return "the spectrum could not be analysed, so no rule had an input"
        }
        if let dur = durationS, dur.isFinite,
           dur * Double(sr) < Double(minAssessableSamples) {
            return String(
                format: "only %.2f s long — fewer than the %d samples the frame-based witness needs for a single reading",
                dur, minAssessableSamples
            )
        }
        return nil
    }

    /// Computes the RMS amplitude over the first 30 seconds of the audio file, or `nil` on failure.
    static func sampledRms(_ url: URL, sampleRate: Int) -> Double? {
        guard let file = MediaFormatDetector.openAudioFile(for: url) else { return nil }
        let probeFrames = min(file.length, AVAudioFramePosition(30 * sampleRate))
        guard probeFrames > 0 else { return nil }
        file.framePosition = 0
        guard let buf = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(probeFrames)
        ) else { return nil }
        do { try file.read(into: buf) } catch { return nil }
        guard let ch = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength)
        let chCount = Int(buf.format.channelCount)
        guard n > 0, chCount > 0 else { return nil }
        var sum: Double = 0
        for c in 0..<chCount {
            let src = ch[c]
            for i in 0..<n {
                let v = Double(src[i])
                sum += v * v
            }
        }
        return (sum / Double(n * chCount)).squareRoot()
    }
}
