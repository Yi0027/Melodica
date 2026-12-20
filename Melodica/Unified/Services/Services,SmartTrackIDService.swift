// Services,SmartTrackIDService.swift
// Generates fast content-based SHA-256 identifiers from the first 64 KB of an audio file.

import Foundation
import CryptoKit

/// Computes a content-based SHA-256 hash prefix for identifying audio files across renames or moves.
enum SmartTrackIDService {

    /// Reads the first 64 KB of the file at `url` and returns its lowercase hexadecimal SHA-256 digest.
    static func makeHash(for url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }

        let data = handle.readData(ofLength: 65536)
        try? handle.close()

        guard !data.isEmpty else { return nil }

        let hash = SHA256.hash(data: data)
        return hash.compactMap { String(format: "%02x", $0) }.joined()
    }
}
