// Models,Track.swift
// Core audio track model holding file URL, tags, artwork, ReplayGain, lyrics, and CUE offsets.

import Foundation
import CryptoKit

/// Represents an audio track in the library with its metadata, file location, and playback properties.
nonisolated struct Track: Identifiable, Hashable, Codable {
    var id = UUID()
    var url: URL
    let fileName: String
    var title: String
    var artist: String
    var albumArtist: String?
    var album: String
    var year: Int?
    var duration: TimeInterval
    var trackNumber: Int?
    var genre: String?
    var rating: Int?
    var albumArtURL: URL?
    var replayGain: Float?
    var replayGainPeak: Float?
    var replayGainAlbum: Float?
    var replayGainAlbumPeak: Float?
    var lyricsURL: URL?
    var unsyncedLyrics: String?
    var cueStartTime: TimeInterval?
    var smartHash: String?
    var videoURL: URL? = nil
    
    var hasLyrics: Bool { lyricsURL != nil || unsyncedLyrics != nil }
    var hasVideo: Bool { videoURL != nil }
    
    var hasKnownAlbum: Bool {
        let localizedUnknown = NSLocalizedString("unknown_album", comment: "")
        return !album.isEmpty
            && album != "Неизвестный альбом"
            && album != "Unknown album"
            && album != "Unknown Album"
            && album != localizedUnknown
    }
    
    var starRating: Int {              
        guard let r = rating, r > 0 else { return 0 }
        if r <= 51  { return 1 }
        if r <= 102 { return 2 }
        if r <= 153 { return 3 }
        if r <= 204 { return 4 }
        return 5
    }
    
    enum SortField: String, CaseIterable {
        case recommendations
        case title
        case artist
        case album
        case genre
        case year
        case rating
        case duration
        case playlists
        case smart
        case cue
    }
    
    /// Returns the URL to a cached artwork thumbnail of the specified size if it exists on disk.
    func thumbURL(size: String) -> URL? {
        guard let artURL = albumArtURL else { return nil }
        let hash = ImageCache.artworkHash(for: artURL)
        let thumbDir = ImageCache.cacheDirectory()
            .appendingPathComponent("thumb_\(size)")
        let thumbFile = thumbDir.appendingPathComponent("melodica_thumb_\(hash).jpg")
        
        if FileManager.default.fileExists(atPath: thumbFile.path) {
            return thumbFile
        }
        return nil
    }
}
nonisolated extension Track {
    /// Generates a deterministic UUID from a string so CUE track IDs remain stable across reloads.
    static func stableUUID(from string: String) -> UUID {
        let digest = SHA256.hash(data: Data(string.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let chars = Array(hex.prefix(32))
        let uuidString = "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
        return UUID(uuidString: uuidString) ?? UUID()
    }
}
nonisolated extension Track {
    /// Creates a minimal placeholder track for utility tasks (e.g. bitrate calibration) where only the URL is needed.
    static func placeholder(url: URL) -> Track {
        Track(
            url: url,
            fileName: url.lastPathComponent,
            title: url.lastPathComponent,
            artist: "",
            albumArtist: nil,
            album: "",
            year: nil,
            duration: 0,
            trackNumber: nil,
            genre: nil,
            rating: nil,
            albumArtURL: nil,
            replayGain: nil,
            replayGainPeak: nil,
            replayGainAlbum: nil,
            replayGainAlbumPeak: nil,
            lyricsURL: nil,
            unsyncedLyrics: nil,
            cueStartTime: nil,
            smartHash: nil
        )
    }
}
