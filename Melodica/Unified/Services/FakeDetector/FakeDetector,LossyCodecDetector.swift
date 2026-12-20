// FakeDetector,LossyCodecDetector.swift
// Identifies the underlying audio codec (MP3, AAC, ALAC, Vorbis, Opus) by inspecting container magic bytes and header atoms.

import Foundation

/// Enumerates audio codecs detected in lossy or MP4/Ogg containers.
nonisolated enum LossyCodec: String {
    case mp3
    case aac          // AAC-LC (without distinguishing SBR)
    case alac         // lossless ALAC inside an M4A container
    case vorbis
    case opus
    case unknown
}

/// Detects the codec of an audio file from its magic bytes and container headers, falling back to file extension.
nonisolated enum LossyCodecDetector {

    /// Inspects container magic bytes and ISO-BMFF codec atoms to identify the audio codec inside Ogg, ISO-BMFF, or MP3 files.
    nonisolated static func detect(url: URL) -> LossyCodec {
        let container = MediaFormatDetector.detectContainer(for: url)
        switch container {
        case .mp3:
            return .mp3
        case .opus:
            return .opus
        case .ogg:
            return .vorbis
        case .aac:
            return .aac
        case .flac, .unsupported:
            return .unknown
        case .mp4, .m4a, .m4v, .mov:
            return detectMP4Codec(url: url)
        }
    }

    /// Searches the first ~40 KB of an ISO-BMFF container for the "alac" or "mp4a" codec atom.
    private nonisolated static func detectMP4Codec(url: URL) -> LossyCodec {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .aac }
        defer { try? fh.close() }
        guard let combined = try? fh.read(upToCount: 40960) else { return .aac }
        if combined.range(of: Data("alac".utf8)) != nil { return .alac }
        if combined.range(of: Data("mp4a".utf8)) != nil { return .aac }
        return .aac
    }
}
