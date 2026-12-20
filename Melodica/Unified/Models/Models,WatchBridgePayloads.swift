// Models,WatchBridgePayloads.swift
// Shared Codable DTO payloads and WatchConnectivity message keys used by iOS, watchOS companion app, and watchOS widgets.

import Foundation

/// Keys and shared App Group identifiers used across the iPhone-to-Watch bridge.
nonisolated enum WatchBridgeKeys {
    static let stateData = "stateData"
    static let artworkData = "artworkData"
    static let artworkTrackID = "artworkTrackID"
    static let catalogData = "catalogData"
    static let commandData = "commandData"
    static let collectionTracksData = "collectionTracksData"
    static let libraryIndexCompressed = "libraryIndexCompressed"
    static let libraryFileKind = "libraryIndex"
    static let thumbnailData = "thumbnailData"
    static let thumbnailTrackID = "thumbnailTrackID"
    static let statusError = "statusError"
    static let watchAppGroup = "group.-23.Melodica.watch"
    static let widgetStateDefaultsKey = "watch_widget_state_data"
    static let widgetArtworkFileName = "watch_now_playing_art.jpg"
}

/// Lightweight track representation synced to Apple Watch.
nonisolated struct WatchTrackDTO: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let isFavorite: Bool
}

/// Lightweight playlist or smart playlist summary synced to Apple Watch.
nonisolated struct WatchCollectionDTO: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let trackCount: Int
    let icon: String
    let isSmart: Bool
}

/// Equalizer preset descriptor synced to Apple Watch.
nonisolated struct WatchEQPresetDTO: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
}

/// Compact library track metadata synced in compressed LZFSE index to Apple Watch.
nonisolated struct WatchLibraryTrackDTO: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let genre: String
    let duration: TimeInterval
    let trackNumber: Int?
    let isFavorite: Bool

    enum CodingKeys: String, CodingKey {
        case id = "i"
        case title = "t"
        case artist = "a"
        case album = "al"
        case genre = "g"
        case duration = "d"
        case trackNumber = "n"
        case isFavorite = "f"
    }
}

/// Full library tag index payload compressed with LZFSE for local Apple Watch caching.
nonisolated struct WatchLibraryIndexPayload: Codable, Sendable, Equatable {
    let revision: String
    let updatedAt: TimeInterval
    let tracks: [WatchLibraryTrackDTO]

    static let empty = WatchLibraryIndexPayload(
        revision: "",
        updatedAt: 0,
        tracks: []
    )
}

/// Complete remote playback and DSP state snapshot sent from iPhone to Apple Watch.
nonisolated struct WatchPlayerStatePayload: Codable, Sendable, Equatable {
    var trackID: String?
    var title: String
    var artist: String
    var album: String
    var audioFormat: String
    var isPlaying: Bool
    var playbackStartTimestamp: TimeInterval
    var elapsedTime: TimeInterval
    var duration: TimeInterval
    var volume: Double
    var isFavorite: Bool
    var shuffleMode: Bool
    var repeatMode: String
    var eqEnabled: Bool
    var activeEQPresetID: String?
    var activeEQPresetName: String
    var eqPresets: [WatchEQPresetDTO]
    var spatialEnabled: Bool
    var transitionMode: String
    var rgMode: String
    var autoVolumeLevelingEnabled: Bool
    var accentHex: String
    var appLanguage: String
    var updatedAt: TimeInterval
    var artworkVersion: String?

    init(
        trackID: String?,
        title: String,
        artist: String,
        album: String,
        audioFormat: String,
        isPlaying: Bool,
        playbackStartTimestamp: TimeInterval,
        elapsedTime: TimeInterval,
        duration: TimeInterval,
        volume: Double,
        isFavorite: Bool,
        shuffleMode: Bool,
        repeatMode: String,
        eqEnabled: Bool,
        activeEQPresetID: String?,
        activeEQPresetName: String,
        eqPresets: [WatchEQPresetDTO],
        spatialEnabled: Bool,
        transitionMode: String,
        rgMode: String,
        autoVolumeLevelingEnabled: Bool = true,
        accentHex: String,
        appLanguage: String = "",
        updatedAt: TimeInterval,
        artworkVersion: String?
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.audioFormat = audioFormat
        self.isPlaying = isPlaying
        self.playbackStartTimestamp = playbackStartTimestamp
        self.elapsedTime = elapsedTime
        self.duration = duration
        self.volume = volume
        self.isFavorite = isFavorite
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
        self.eqEnabled = eqEnabled
        self.activeEQPresetID = activeEQPresetID
        self.activeEQPresetName = activeEQPresetName
        self.eqPresets = eqPresets
        self.spatialEnabled = spatialEnabled
        self.transitionMode = transitionMode
        self.rgMode = rgMode
        self.autoVolumeLevelingEnabled = autoVolumeLevelingEnabled
        self.accentHex = accentHex
        self.appLanguage = appLanguage
        self.updatedAt = updatedAt
        self.artworkVersion = artworkVersion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try c.decodeIfPresent(String.self, forKey: .trackID)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        audioFormat = try c.decode(String.self, forKey: .audioFormat)
        isPlaying = try c.decode(Bool.self, forKey: .isPlaying)
        playbackStartTimestamp = try c.decode(TimeInterval.self, forKey: .playbackStartTimestamp)
        elapsedTime = try c.decode(TimeInterval.self, forKey: .elapsedTime)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        volume = try c.decode(Double.self, forKey: .volume)
        isFavorite = try c.decode(Bool.self, forKey: .isFavorite)
        shuffleMode = try c.decode(Bool.self, forKey: .shuffleMode)
        repeatMode = try c.decode(String.self, forKey: .repeatMode)
        eqEnabled = try c.decode(Bool.self, forKey: .eqEnabled)
        activeEQPresetID = try c.decodeIfPresent(String.self, forKey: .activeEQPresetID)
        activeEQPresetName = try c.decode(String.self, forKey: .activeEQPresetName)
        eqPresets = try c.decode([WatchEQPresetDTO].self, forKey: .eqPresets)
        spatialEnabled = try c.decode(Bool.self, forKey: .spatialEnabled)
        transitionMode = try c.decode(String.self, forKey: .transitionMode)
        rgMode = try c.decode(String.self, forKey: .rgMode)
        autoVolumeLevelingEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoVolumeLevelingEnabled) ?? true
        accentHex = try c.decode(String.self, forKey: .accentHex)
        appLanguage = try c.decodeIfPresent(String.self, forKey: .appLanguage) ?? ""
        updatedAt = try c.decode(TimeInterval.self, forKey: .updatedAt)
        artworkVersion = try c.decodeIfPresent(String.self, forKey: .artworkVersion)
    }

    var hasTrack: Bool {
        trackID != nil && !title.isEmpty
    }

    /// Computes live elapsed time at `date` without requiring 1-Hz Bluetooth updates.
    func liveElapsedTime(at date: Date = Date()) -> TimeInterval {
        guard duration > 0 else { return 0 }
        if isPlaying, playbackStartTimestamp > 0 {
            let computed = date.timeIntervalSince1970 - playbackStartTimestamp
            return min(max(computed, 0), duration)
        }
        return min(max(elapsedTime, 0), duration)
    }

    static let empty = WatchPlayerStatePayload(
        trackID: nil,
        title: "",
        artist: "",
        album: "",
        audioFormat: "",
        isPlaying: false,
        playbackStartTimestamp: 0,
        elapsedTime: 0,
        duration: 0,
        volume: 0.5,
        isFavorite: false,
        shuffleMode: false,
        repeatMode: "off",
        eqEnabled: false,
        activeEQPresetID: nil,
        activeEQPresetName: "Flat",
        eqPresets: [],
        spatialEnabled: false,
        transitionMode: "off",
        rgMode: "off",
        autoVolumeLevelingEnabled: true,
        accentHex: "#FA2D48",
        appLanguage: "",
        updatedAt: 0,
        artworkVersion: nil
    )
}

/// Compact library browser lists transferred to Apple Watch.
nonisolated struct WatchCatalogPayload: Codable, Sendable, Equatable {
    var queue: [WatchTrackDTO]
    var favorites: [WatchTrackDTO]
    var playlists: [WatchCollectionDTO]
    var smartPlaylists: [WatchCollectionDTO]
    var recommendations: [WatchTrackDTO]

    static let empty = WatchCatalogPayload(
        queue: [],
        favorites: [],
        playlists: [],
        smartPlaylists: [],
        recommendations: []
    )
}

/// Detailed track list for a single playlist or smart playlist requested by Apple Watch.
nonisolated struct WatchCollectionTracksPayload: Codable, Sendable, Equatable {
    let collectionID: String
    let isSmart: Bool
    let tracks: [WatchTrackDTO]
}

/// Remote command message sent from Apple Watch to the companion iPhone app.
nonisolated struct WatchCommandPayload: Codable, Sendable, Equatable {
    let action: String
    var stringArg: String? = nil
    var doubleArg: Double? = nil
    var boolArg: Bool? = nil
    var extraArg: String? = nil

    enum Action: String, Sendable {
        case togglePlayPause
        case skipNext
        case skipPrevious
        case seek
        case setVolume
        case toggleFavorite
        case toggleShuffle
        case cycleRepeatMode
        case setEqualizerEnabled
        case selectEQPreset
        case toggleSpatialAudio
        case setTransitionMode
        case setReplayGainMode
        case setAutoVolumeLeveling
        case playQueueTrack
        case playFavorite
        case playPlaylist
        case playSmartPlaylist
        case playRecommendation
        case playLibraryTrack
        case playLibraryGroup
        case requestArtworkThumbnail
        case requestLibraryIndex
        case requestState
        case requestCatalog
        case requestCollectionTracks
    }
}
