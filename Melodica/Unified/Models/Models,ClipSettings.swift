// Models,ClipSettings.swift
// Codable data models for global music video clip preferences and per-track audio sync offsets.

import Foundation

/// Audio source used during music video clip playback.
nonisolated enum ClipAudioSource: String, Codable, CaseIterable, Sendable {
    case videoFile
    case originalTrack
}

/// High-level subtitle source category remembered across clips.
nonisolated enum ClipSubtitleKind: String, Codable, Equatable, Sendable {
    case trackLRC
    case videoSidecar
    case embedded
}

/// Concrete subtitle selection available for the currently loaded video clip.
nonisolated enum ClipSubtitleSelection: Equatable, Hashable, Sendable {
    case off
    case trackLRC
    case videoSidecar
    case embedded(index: Int, title: String)

    var kind: ClipSubtitleKind? {
        switch self {
        case .off: return nil
        case .trackLRC: return .trackLRC
        case .videoSidecar: return .videoSidecar
        case .embedded: return .embedded
        }
    }
}

/// Per-track synchronization overrides for video clip playback.
nonisolated struct TrackClipOverrides: Codable, Equatable, Sendable {
    /// Positive values advance audio relative to video (`audioTime = videoTime + audioOffset`).
    var audioOffset: TimeInterval = 0
}

/// Persisted global clip preferences and per-track offset overrides.
nonisolated struct ClipSettingsStore: Codable, Sendable {
    var audioSource: ClipAudioSource = .videoFile
    var subtitlesEnabled: Bool = true
    var preferredSubtitleKind: ClipSubtitleKind = .trackLRC
    var repeatOne: Bool = false
    var trackOverrides: [String: TrackClipOverrides] = [:]
}
