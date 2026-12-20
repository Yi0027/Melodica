// FakeDetector,FlacEquivalentSize.swift
// Measures the FLAC-recompressed byte size of an uncompressed audio file (WAV/AIFF) for Rule 1 container bitrate comparison.

import Foundation
import AVFoundation

/// Measures the FLAC-compressed byte size of an audio file so uncompressed formats (WAV/AIFF) and FLAC share a common compression ruler for Rule 1.
nonisolated enum FlacEquivalentSize {

    static let chunkFrames: AVAudioFrameCount = 1 << 20   // 1 Mi

    /// Re-encodes the audio file to a temporary FLAC file and returns its byte size, or `nil` on failure.
    static func measure(
        _ url: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) -> Int? {
        guard let srcFile = MediaFormatDetector.openAudioFile(for: url) else { return nil }
        let format = srcFile.processingFormat
        let sampleRate = format.sampleRate
        let chCount = format.channelCount
        guard sampleRate > 0, chCount > 0 else { return nil }

        // Determine bit depth from stream description (16-bit for <=16, 24-bit otherwise).
        let asbd = format.streamDescription.pointee
        let srcBits = Int(asbd.mBitsPerChannel)
        let effectiveBits = srcBits <= 16 ? 16 : 24

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: chCount,
            AVEncoderBitDepthHintKey: effectiveBits,
        ]

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("feq_\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: tmp) }

        do {
            let dstFile = try AVAudioFile(forWriting: tmp, settings: settings)
            guard let buf = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: chunkFrames
            ) else { return nil }
            let totalFrames = Double(srcFile.length)
            var processedFrames: Double = 0
            srcFile.framePosition = 0
            while srcFile.framePosition < srcFile.length {
                buf.frameLength = 0
                try srcFile.read(into: buf, frameCount: chunkFrames)
                if buf.frameLength == 0 { break }
                try dstFile.write(from: buf)
                processedFrames += Double(buf.frameLength)
                if totalFrames > 0 {
                    onProgress?(min(1.0, processedFrames / totalFrames))
                }
            }
        } catch {
            return nil
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tmp.path),
              let size = attrs[.size] as? Int, size > 0 else {
            return nil
        }
        return size
    }
}
