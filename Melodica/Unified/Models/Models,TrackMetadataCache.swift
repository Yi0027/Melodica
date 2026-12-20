// Models,TrackMetadataCache.swift
// Codable cache entry storing parsed tags, ReplayGain values, lyrics info, and duration for a track.

import Foundation

/// Serializable snapshot of a track's metadata used for fast library loading without re-parsing audio files.
nonisolated struct TrackMetadataCache: Codable, Sendable {
    var title: String
    var artist: String
    var albumArtist: String?
    var album: String
    var year: Int?
    var trackNumber: Int?
    var genre: String?
    var rating: Int?
    var replayGain: Float?
    var replayGainPeak: Float?
    var replayGainAlbum: Float?
    var replayGainAlbumPeak: Float?
    var lyricsURL: String?
    var unsyncedLyrics: String?
    var duration: TimeInterval
    var videoURL: String? = nil
}
