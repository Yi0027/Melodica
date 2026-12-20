// MCP,MCPModels.swift
// Core models, configuration, JSON-RPC / MCP protocol types, and client configuration formatters for Melodica MCP Bridge.

#if os(macOS)
import Foundation

// MARK: - Permission & Security Models

/// Access policy governing what kinds of operations MCP agents are allowed to execute.
nonisolated enum MCPPermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly = "read_only"
    case safeWrite = "safe_write"
    case fullReadWrite = "full_read_write"

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .readOnly: return "mcp_perm_read_only"
        case .safeWrite: return "mcp_perm_safe_write"
        case .fullReadWrite: return "mcp_perm_full"
        }
    }

    var descriptionKey: String {
        switch self {
        case .readOnly: return "mcp_perm_read_only_desc"
        case .safeWrite: return "mcp_perm_safe_write_desc"
        case .fullReadWrite: return "mcp_perm_full_desc"
        }
    }
}

/// Logical groups of MCP tools that can be independently toggled in Permissions.
nonisolated enum MCPToolGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case librarySearchStats = "library_search_stats"
    case playlists = "playlists"
    case playbackQueueFavorites = "playback_queue_favorites"
    case lyrics = "lyrics"
    case audioTagEditing = "audio_tag_editing"
    case qualityAndAudioDSP = "quality_and_audio_dsp"
    case appUIAndSettings = "app_ui_and_settings"

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .librarySearchStats: return "mcp_group_library"
        case .playlists: return "mcp_group_playlists"
        case .playbackQueueFavorites: return "mcp_group_playback"
        case .lyrics: return "mcp_group_lyrics"
        case .audioTagEditing: return "mcp_group_tags"
        case .qualityAndAudioDSP: return "mcp_group_quality_dsp"
        case .appUIAndSettings: return "mcp_group_ui_settings"
        }
    }

    var descriptionKey: String {
        switch self {
        case .librarySearchStats: return "mcp_group_library_desc"
        case .playlists: return "mcp_group_playlists_desc"
        case .playbackQueueFavorites: return "mcp_group_playback_desc"
        case .lyrics: return "mcp_group_lyrics_desc"
        case .audioTagEditing: return "mcp_group_tags_desc"
        case .qualityAndAudioDSP: return "mcp_group_quality_dsp_desc"
        case .appUIAndSettings: return "mcp_group_ui_settings_desc"
        }
    }

    static let defaultEnabled: Set<MCPToolGroup> = [
        .librarySearchStats,
        .playlists,
        .playbackQueueFavorites,
        .lyrics,
        .qualityAndAudioDSP
    ]
}

/// High-impact action categories that can require explicit user confirmation before execution.
nonisolated enum MCPConfirmCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case tagDiskWrites = "tag_disk_writes"
    case playlistDeletion = "playlist_deletion"
    case m3uExport = "m3u_export"
    case uiSettingsChange = "ui_settings_change"

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .tagDiskWrites: return "mcp_confirm_cat_tags"
        case .playlistDeletion: return "mcp_confirm_cat_playlist_delete"
        case .m3uExport: return "mcp_confirm_cat_m3u"
        case .uiSettingsChange: return "mcp_confirm_cat_ui"
        }
    }
}

/// Privacy & scope configuration restricting which library folders, playlists, and individual files MCP clients can see or modify.
nonisolated struct MCPPrivacyConfig: Codable, Equatable, Sendable {
    var respectHiddenWatchedFolders: Bool = true
    var blockedFolders: [String] = []
    var blockedPlaylists: [String] = []
    var blockedFiles: [String] = []
    var metadataOnlyFolders: [String] = []
    var metadataOnlyFiles: [String] = []
    var allowedWriteFolders: [String] = []
    var allowedWriteFiles: [String] = []
    var confirmCategories: Set<MCPConfirmCategory> = [.tagDiskWrites, .playlistDeletion, .m3uExport]
    var confirmFolders: [String] = []
    var confirmPlaylists: [String] = []
    var confirmFiles: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        respectHiddenWatchedFolders = try c.decodeIfPresent(Bool.self, forKey: .respectHiddenWatchedFolders) ?? true
        blockedFolders = try c.decodeIfPresent([String].self, forKey: .blockedFolders) ?? []
        blockedPlaylists = try c.decodeIfPresent([String].self, forKey: .blockedPlaylists) ?? []
        blockedFiles = try c.decodeIfPresent([String].self, forKey: .blockedFiles) ?? []
        metadataOnlyFolders = try c.decodeIfPresent([String].self, forKey: .metadataOnlyFolders) ?? []
        metadataOnlyFiles = try c.decodeIfPresent([String].self, forKey: .metadataOnlyFiles) ?? []
        allowedWriteFolders = try c.decodeIfPresent([String].self, forKey: .allowedWriteFolders) ?? []
        allowedWriteFiles = try c.decodeIfPresent([String].self, forKey: .allowedWriteFiles) ?? []
        confirmCategories = try c.decodeIfPresent(Set<MCPConfirmCategory>.self, forKey: .confirmCategories)
            ?? [.tagDiskWrites, .playlistDeletion, .m3uExport]
        confirmFolders = try c.decodeIfPresent([String].self, forKey: .confirmFolders) ?? []
        confirmPlaylists = try c.decodeIfPresent([String].self, forKey: .confirmPlaylists) ?? []
        confirmFiles = try c.decodeIfPresent([String].self, forKey: .confirmFiles) ?? []
    }
}

/// Persistent non-secret configuration for Melodica's local MCP Bridge.
nonisolated struct MCPBridgeConfig: Codable, Equatable, Sendable {
    static let defaultPort: UInt16 = 27125

    var autoStartOnLaunch: Bool = false
    var port: UInt16 = MCPBridgeConfig.defaultPort
    var requireBearerToken: Bool = true
    var permissionMode: MCPPermissionMode = .safeWrite
    var allowPlaylistDeletion: Bool = false
    var allowTagDiskWrites: Bool = false
    var allowM3UExport: Bool = false
    var allowUIAndSettingsControl: Bool = false
    var autoCaptureRecoverySnapshots: Bool = true
    var enabledToolGroups: Set<MCPToolGroup> = MCPToolGroup.defaultEnabled
    var privacy: MCPPrivacyConfig = MCPPrivacyConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoStartOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoStartOnLaunch) ?? false
        let decodedPort = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? MCPBridgeConfig.defaultPort
        port = decodedPort >= 1024 ? decodedPort : MCPBridgeConfig.defaultPort
        requireBearerToken = try c.decodeIfPresent(Bool.self, forKey: .requireBearerToken) ?? true
        permissionMode = try c.decodeIfPresent(MCPPermissionMode.self, forKey: .permissionMode) ?? .safeWrite
        allowPlaylistDeletion = try c.decodeIfPresent(Bool.self, forKey: .allowPlaylistDeletion) ?? false
        allowTagDiskWrites = try c.decodeIfPresent(Bool.self, forKey: .allowTagDiskWrites) ?? false
        allowM3UExport = try c.decodeIfPresent(Bool.self, forKey: .allowM3UExport) ?? false
        allowUIAndSettingsControl = try c.decodeIfPresent(Bool.self, forKey: .allowUIAndSettingsControl) ?? false
        autoCaptureRecoverySnapshots = try c.decodeIfPresent(Bool.self, forKey: .autoCaptureRecoverySnapshots) ?? true
        enabledToolGroups = try c.decodeIfPresent(Set<MCPToolGroup>.self, forKey: .enabledToolGroups) ?? MCPToolGroup.defaultEnabled
        privacy = try c.decodeIfPresent(MCPPrivacyConfig.self, forKey: .privacy) ?? MCPPrivacyConfig()
    }
}

// MARK: - AI Recovery & Activity Models

/// Type of state captured by an AI Recovery snapshot.
nonisolated enum MCPSnapshotKind: String, Codable, CaseIterable, Sendable {
    case playlists
    case smartPlaylists
    case favorites
    case ratings
    case trackTags
    case audioDSP
    case uiState
    case lyrics
    case replayGain
    case covers
    case coverGroups
    case clipSettings
    case trackStats
}

/// Captures a pre-mutation snapshot for a user playlist.
nonisolated struct MCPPlaylistSnapshotEntry: Codable, Sendable {
    let name: String
    let trackKeys: [String]
}

/// Captures pre-mutation favorite track identifiers.
nonisolated struct MCPFavoriteSnapshotEntry: Codable, Sendable {
    let trackKey: String
}

/// Captures a pre-mutation track rating value in the library.
nonisolated struct MCPRatingSnapshotEntry: Codable, Sendable {
    let trackID: String
    let smartHash: String?
    let filePath: String
    let previousRating: Int?
}

/// Captures exact pre-mutation audio tags for disk rollback via `MetadataWriter`.
nonisolated struct MCPTrackTagSnapshotEntry: Codable, Sendable {
    let trackID: String
    let filePath: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let year: String
    let genre: String
    let trackNumber: String
    let isMP3: Bool
    let id3VersionRaw: String?
}

/// Captures pre-mutation 10-band EQ, presets, DSP effects, Spatial Audio, playback modes, and output hardware state.
nonisolated struct MCPAudioDSPSnapshot: Codable, Sendable {
    let eqEnabled: Bool
    let eqGains: [Float]
    let reverbPreset: String
    let reverbWetDry: Float
    let delayEnabled: Bool
    let delayTime: Float
    let delayFeedback: Float
    let delayLowPassCutoff: Float
    let delayWetDry: Float
    let activePresetID: String?
    let eqPresetsJSON: Data?
    let autoApplyEQByGenre: Bool?

    let spatialEnabled: Bool?
    let spatialAlgorithm: String?
    let spatialStereoSpeakers: Bool?
    let spatialSpeakerSpread: Float?
    let spatialPan: Float?
    let spatialDistance: Float?
    let spatialElevation: Float?
    let spatialRoomPreset: String?
    let spatialReverbBlend: Float?
    let spatialObstruction: Float?
    let spatialOcclusion: Float?
    let spatialRolloff: Float?

    let gaplessEnabled: Bool?
    let gaplessThreshold: Double?
    let crossfadeEnabled: Bool?
    let crossfadeDuration: Double?
    let silenceSkipEnabled: Bool?
    let silenceSkipThreshold: Double?
    let rgMode: String?
    let autoVolumeLevelingEnabled: Bool?

    let selectedAudioDeviceUID: String?
    let hasSelectedAudioDeviceUID: Bool?
    let autoSampleRateEnabled: Bool?
    let hogModeEnabled: Bool?
    let directModeEnabled: Bool?

    init(
        eqEnabled: Bool,
        eqGains: [Float],
        reverbPreset: String,
        reverbWetDry: Float,
        delayEnabled: Bool,
        delayTime: Float,
        delayFeedback: Float,
        delayLowPassCutoff: Float,
        delayWetDry: Float,
        activePresetID: String? = nil,
        eqPresetsJSON: Data? = nil,
        autoApplyEQByGenre: Bool? = nil,
        spatialEnabled: Bool? = nil,
        spatialAlgorithm: String? = nil,
        spatialStereoSpeakers: Bool? = nil,
        spatialSpeakerSpread: Float? = nil,
        spatialPan: Float? = nil,
        spatialDistance: Float? = nil,
        spatialElevation: Float? = nil,
        spatialRoomPreset: String? = nil,
        spatialReverbBlend: Float? = nil,
        spatialObstruction: Float? = nil,
        spatialOcclusion: Float? = nil,
        spatialRolloff: Float? = nil,
        gaplessEnabled: Bool? = nil,
        gaplessThreshold: Double? = nil,
        crossfadeEnabled: Bool? = nil,
        crossfadeDuration: Double? = nil,
        silenceSkipEnabled: Bool? = nil,
        silenceSkipThreshold: Double? = nil,
        rgMode: String? = nil,
        autoVolumeLevelingEnabled: Bool? = nil,
        selectedAudioDeviceUID: String? = nil,
        hasSelectedAudioDeviceUID: Bool? = nil,
        autoSampleRateEnabled: Bool? = nil,
        hogModeEnabled: Bool? = nil,
        directModeEnabled: Bool? = nil
    ) {
        self.eqEnabled = eqEnabled
        self.eqGains = eqGains
        self.reverbPreset = reverbPreset
        self.reverbWetDry = reverbWetDry
        self.delayEnabled = delayEnabled
        self.delayTime = delayTime
        self.delayFeedback = delayFeedback
        self.delayLowPassCutoff = delayLowPassCutoff
        self.delayWetDry = delayWetDry
        self.activePresetID = activePresetID
        self.eqPresetsJSON = eqPresetsJSON
        self.autoApplyEQByGenre = autoApplyEQByGenre
        self.spatialEnabled = spatialEnabled
        self.spatialAlgorithm = spatialAlgorithm
        self.spatialStereoSpeakers = spatialStereoSpeakers
        self.spatialSpeakerSpread = spatialSpeakerSpread
        self.spatialPan = spatialPan
        self.spatialDistance = spatialDistance
        self.spatialElevation = spatialElevation
        self.spatialRoomPreset = spatialRoomPreset
        self.spatialReverbBlend = spatialReverbBlend
        self.spatialObstruction = spatialObstruction
        self.spatialOcclusion = spatialOcclusion
        self.spatialRolloff = spatialRolloff
        self.gaplessEnabled = gaplessEnabled
        self.gaplessThreshold = gaplessThreshold
        self.crossfadeEnabled = crossfadeEnabled
        self.crossfadeDuration = crossfadeDuration
        self.silenceSkipEnabled = silenceSkipEnabled
        self.silenceSkipThreshold = silenceSkipThreshold
        self.rgMode = rgMode
        self.autoVolumeLevelingEnabled = autoVolumeLevelingEnabled
        self.selectedAudioDeviceUID = selectedAudioDeviceUID
        self.hasSelectedAudioDeviceUID = hasSelectedAudioDeviceUID
        self.autoSampleRateEnabled = autoSampleRateEnabled
        self.hogModeEnabled = hogModeEnabled
        self.directModeEnabled = directModeEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eqEnabled = try c.decode(Bool.self, forKey: .eqEnabled)
        eqGains = try c.decode([Float].self, forKey: .eqGains)
        reverbPreset = try c.decode(String.self, forKey: .reverbPreset)
        reverbWetDry = try c.decode(Float.self, forKey: .reverbWetDry)
        delayEnabled = try c.decode(Bool.self, forKey: .delayEnabled)
        delayTime = try c.decode(Float.self, forKey: .delayTime)
        delayFeedback = try c.decode(Float.self, forKey: .delayFeedback)
        delayLowPassCutoff = try c.decode(Float.self, forKey: .delayLowPassCutoff)
        delayWetDry = try c.decode(Float.self, forKey: .delayWetDry)
        activePresetID = try c.decodeIfPresent(String.self, forKey: .activePresetID)
        eqPresetsJSON = try c.decodeIfPresent(Data.self, forKey: .eqPresetsJSON)
        autoApplyEQByGenre = try c.decodeIfPresent(Bool.self, forKey: .autoApplyEQByGenre)
        spatialEnabled = try c.decodeIfPresent(Bool.self, forKey: .spatialEnabled)
        spatialAlgorithm = try c.decodeIfPresent(String.self, forKey: .spatialAlgorithm)
        spatialStereoSpeakers = try c.decodeIfPresent(Bool.self, forKey: .spatialStereoSpeakers)
        spatialSpeakerSpread = try c.decodeIfPresent(Float.self, forKey: .spatialSpeakerSpread)
        spatialPan = try c.decodeIfPresent(Float.self, forKey: .spatialPan)
        spatialDistance = try c.decodeIfPresent(Float.self, forKey: .spatialDistance)
        spatialElevation = try c.decodeIfPresent(Float.self, forKey: .spatialElevation)
        spatialRoomPreset = try c.decodeIfPresent(String.self, forKey: .spatialRoomPreset)
        spatialReverbBlend = try c.decodeIfPresent(Float.self, forKey: .spatialReverbBlend)
        spatialObstruction = try c.decodeIfPresent(Float.self, forKey: .spatialObstruction)
        spatialOcclusion = try c.decodeIfPresent(Float.self, forKey: .spatialOcclusion)
        spatialRolloff = try c.decodeIfPresent(Float.self, forKey: .spatialRolloff)
        gaplessEnabled = try c.decodeIfPresent(Bool.self, forKey: .gaplessEnabled)
        gaplessThreshold = try c.decodeIfPresent(Double.self, forKey: .gaplessThreshold)
        crossfadeEnabled = try c.decodeIfPresent(Bool.self, forKey: .crossfadeEnabled)
        crossfadeDuration = try c.decodeIfPresent(Double.self, forKey: .crossfadeDuration)
        silenceSkipEnabled = try c.decodeIfPresent(Bool.self, forKey: .silenceSkipEnabled)
        silenceSkipThreshold = try c.decodeIfPresent(Double.self, forKey: .silenceSkipThreshold)
        rgMode = try c.decodeIfPresent(String.self, forKey: .rgMode)
        autoVolumeLevelingEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoVolumeLevelingEnabled)
        selectedAudioDeviceUID = try c.decodeIfPresent(String.self, forKey: .selectedAudioDeviceUID)
        hasSelectedAudioDeviceUID = try c.decodeIfPresent(Bool.self, forKey: .hasSelectedAudioDeviceUID)
        autoSampleRateEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSampleRateEnabled)
        hogModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .hogModeEnabled)
        directModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .directModeEnabled)
    }
}

/// Captures pre-mutation UI navigation & appearance preferences.
nonisolated struct MCPUISnapshot: Codable, Sendable {
    let activeTheme: String
    let colorTheme: String
    let animationStyle: String
    let sortField: String
    let searchText: String
    let liquidGlassStylesJSON: Data?
    let visualizationMode: String?

    init(
        activeTheme: String,
        colorTheme: String,
        animationStyle: String,
        sortField: String,
        searchText: String,
        liquidGlassStylesJSON: Data? = nil,
        visualizationMode: String? = nil
    ) {
        self.activeTheme = activeTheme
        self.colorTheme = colorTheme
        self.animationStyle = animationStyle
        self.sortField = sortField
        self.searchText = searchText
        self.liquidGlassStylesJSON = liquidGlassStylesJSON
        self.visualizationMode = visualizationMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeTheme = try c.decode(String.self, forKey: .activeTheme)
        colorTheme = try c.decode(String.self, forKey: .colorTheme)
        animationStyle = try c.decode(String.self, forKey: .animationStyle)
        sortField = try c.decode(String.self, forKey: .sortField)
        searchText = try c.decode(String.self, forKey: .searchText)
        liquidGlassStylesJSON = try c.decodeIfPresent(Data.self, forKey: .liquidGlassStylesJSON)
        visualizationMode = try c.decodeIfPresent(String.self, forKey: .visualizationMode)
    }
}

/// Captures pre-mutation sidecar `.lrc` lyrics file state for rollback.
nonisolated struct MCPLyricsSnapshotEntry: Codable, Sendable {
    let trackID: String
    let filePath: String
    let lrcPath: String
    let existedBefore: Bool
    let previousContent: String?
    let previousRawData: Data?

    init(
        trackID: String,
        filePath: String,
        lrcPath: String,
        existedBefore: Bool,
        previousContent: String?,
        previousRawData: Data? = nil
    ) {
        self.trackID = trackID
        self.filePath = filePath
        self.lrcPath = lrcPath
        self.existedBefore = existedBefore
        self.previousContent = previousContent
        self.previousRawData = previousRawData
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackID = try c.decode(String.self, forKey: .trackID)
        filePath = try c.decode(String.self, forKey: .filePath)
        lrcPath = try c.decode(String.self, forKey: .lrcPath)
        existedBefore = try c.decode(Bool.self, forKey: .existedBefore)
        previousContent = try c.decodeIfPresent(String.self, forKey: .previousContent)
        previousRawData = try c.decodeIfPresent(Data.self, forKey: .previousRawData)
    }
}

/// Captures pre-mutation ReplayGain tag values in the library database/cache.
nonisolated struct MCPReplayGainSnapshotEntry: Codable, Sendable {
    let trackID: String
    let smartHash: String?
    let filePath: String
    let previousGain: Float?
    let previousPeak: Float?
    let previousAlbumGain: Float?
    let previousAlbumPeak: Float?
}

/// Captures pre-mutation custom/file cover art for a library entity.
nonisolated struct MCPCoverSnapshotEntry: Codable, Sendable {
    let targetType: String
    let targetID: String
    let storage: String
    let trackFilePath: String?
    let existedBefore: Bool
    let previousImageData: Data?
    let previousMimeType: String?
}

/// Captures pre-mutation artwork preset groups and optional archived preset image folder.
nonisolated struct MCPCoverGroupSnapshot: Codable, Sendable {
    let groupsJSON: Data
    let blobFolderName: String?
}

/// Captures pre-mutation video clip audio offset for rollback.
nonisolated struct MCPClipOffsetSnapshotEntry: Codable, Sendable {
    let trackID: String
    let smartHash: String?
    let filePath: String
    let previousOffset: TimeInterval
}

/// Captures pre-mutation per-track listening/block statistics for rollback.
nonisolated struct MCPTrackStatsSnapshotEntry: Codable, Sendable {
    let trackHash: String
    let previousStatsJSON: Data?
}

/// Discriminated union holding typed pre-mutation state for AI Recovery rollbacks.
nonisolated enum MCPSnapshotPayload: Codable, Sendable {
    case playlists([MCPPlaylistSnapshotEntry])
    case smartPlaylistsJSON(Data)
    case favorites([MCPFavoriteSnapshotEntry])
    case ratings([MCPRatingSnapshotEntry])
    case trackTags([MCPTrackTagSnapshotEntry])
    case audioDSP(MCPAudioDSPSnapshot)
    case uiState(MCPUISnapshot)
    case lyrics([MCPLyricsSnapshotEntry])
    case replayGain([MCPReplayGainSnapshotEntry])
    case covers([MCPCoverSnapshotEntry])
    case coverGroups(MCPCoverGroupSnapshot)
    case clipSettings([MCPClipOffsetSnapshotEntry])
    case trackStats([MCPTrackStatsSnapshotEntry])
}

/// UI-facing snapshot record stored in `mcp_snapshots`.
nonisolated struct MCPSnapshotItem: Identifiable, Sendable {
    let id: String
    let createdAt: Date
    let toolName: String
    let kind: MCPSnapshotKind
    let summary: String
    let targetCount: Int
    let payload: MCPSnapshotPayload
    let restoredAt: Date?

    var isRestored: Bool { restoredAt != nil }
}

/// Execution outcome status recorded in `mcp_activity_log`.
nonisolated enum MCPActivityStatus: String, Codable, CaseIterable, Sendable {
    case allowed
    case denied
    case error
    case cancelled
}

/// Filter options shown in the Activity tab.
nonisolated enum MCPActivityFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case allowed
    case denied
    case errors

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .all: return "mcp_activity_filter_all"
        case .allowed: return "mcp_activity_filter_allowed"
        case .denied: return "mcp_activity_filter_denied"
        case .errors: return "mcp_activity_filter_errors"
        }
    }
}

/// UI-facing audit entry for every MCP tool call attempt.
nonisolated struct MCPActivityItem: Identifiable, Sendable {
    let id: String
    let timestamp: Date
    let toolName: String
    let argsSummary: String
    let status: MCPActivityStatus
    let message: String
    let durationMs: Int
}

// MARK: - Dynamic JSON Value

/// Strict-concurrency-safe dynamic JSON value used across MCP JSON-RPC requests and tool payloads.
nonisolated enum MCPJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([MCPJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: MCPJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v.isFinite ? v : 0)
        case .string(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d.isFinite: return Int(d)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let d): return d.isFinite ? d : nil
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var arrayValue: [MCPJSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: MCPJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    func stringArrayValue() -> [String]? {
        guard let arr = arrayValue else { return nil }
        return arr.compactMap(\.stringValue)
    }

    func prettyJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    func compactSummary(maxLength: Int = 140) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        if str.count <= maxLength {
            return str
        }
        return String(str.prefix(maxLength - 1)) + "…"
    }
}

// MARK: - MCP JSON-RPC & Tool Definitions

nonisolated struct MCPError: Error, Sendable {
    let code: Int
    let message: String
    let status: MCPActivityStatus

    init(code: Int = -32602, message: String, status: MCPActivityStatus = .error) {
        self.code = code
        self.message = message
        self.status = status
    }

    static func permissionDenied(_ message: String) -> MCPError {
        MCPError(code: -32001, message: message, status: .denied)
    }

    static func userCancelled(_ message: String = "User denied this action in the Melodica confirmation dialog.") -> MCPError {
        MCPError(code: -32002, message: message, status: .cancelled)
    }

    static func invalidParams(_ message: String) -> MCPError {
        MCPError(code: -32602, message: message, status: .error)
    }

    static func executionFailed(_ message: String) -> MCPError {
        MCPError(code: -32000, message: message, status: .error)
    }
}

/// Multi-block MCP `tools/call` outcome supporting JSON text as well as binary `image` blocks.
nonisolated struct MCPToolCallOutcome: Sendable {
    let content: [MCPJSONValue]
    let isError: Bool

    static func json(_ value: MCPJSONValue, isError: Bool = false) -> MCPToolCallOutcome {
        MCPToolCallOutcome(
            content: [
                .object([
                    "type": .string("text"),
                    "text": .string(value.prettyJSONString())
                ])
            ],
            isError: isError
        )
    }

    static func jsonWithImage(_ metadata: MCPJSONValue, imageData: Data, mimeType: String) -> MCPToolCallOutcome {
        MCPToolCallOutcome(
            content: [
                .object([
                    "type": .string("text"),
                    "text": .string(metadata.prettyJSONString())
                ]),
                .object([
                    "type": .string("image"),
                    "data": .string(imageData.base64EncodedString()),
                    "mimeType": .string(mimeType)
                ])
            ],
            isError: false
        )
    }
}

/// Descriptor for a read-only MCP Resource exposed via `resources/list` and `resources/read`.
nonisolated struct MCPResourceDefinition: Sendable {
    let uri: String
    let name: String
    let description: String
    let mimeType: String

    func toWireObject() -> MCPJSONValue {
        .object([
            "uri": .string(uri),
            "name": .string(name),
            "description": .string(description),
            "mimeType": .string(mimeType)
        ])
    }
}

/// Argument descriptor for a built-in MCP Prompt template.
nonisolated struct MCPPromptArgument: Sendable {
    let name: String
    let description: String
    let required: Bool

    func toWireObject() -> MCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "required": .bool(required)
        ])
    }
}

/// Descriptor for a built-in MCP Prompt exposed via `prompts/list` and `prompts/get`.
nonisolated struct MCPPromptDefinition: Sendable {
    let name: String
    let description: String
    let arguments: [MCPPromptArgument]

    func toWireObject() -> MCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "arguments": .array(arguments.map { $0.toWireObject() })
        ])
    }
}

nonisolated struct MCPToolDefinition: Sendable {
    let name: String
    let description: String
    let group: MCPToolGroup
    let isMutating: Bool
    let isDestructive: Bool
    let writesToDisk: Bool
    let requiresUISettingsControl: Bool
    let confirmCategory: MCPConfirmCategory?
    let inputSchema: MCPJSONValue

    init(
        name: String,
        description: String,
        group: MCPToolGroup,
        isMutating: Bool = false,
        isDestructive: Bool = false,
        writesToDisk: Bool = false,
        requiresUISettingsControl: Bool = false,
        confirmCategory: MCPConfirmCategory? = nil,
        inputSchema: MCPJSONValue
    ) {
        self.name = name
        self.description = description
        self.group = group
        self.isMutating = isMutating
        self.isDestructive = isDestructive
        self.writesToDisk = writesToDisk
        self.requiresUISettingsControl = requiresUISettingsControl
        self.confirmCategory = confirmCategory
        self.inputSchema = inputSchema
    }

    func toWireObject() -> MCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(!isMutating),
                "destructiveHint": .bool(isDestructive),
                "idempotentHint": .bool(!isMutating)
            ])
        ])
    }
}

nonisolated struct MCPJSONRPCRequest: Codable, Sendable {
    let jsonrpc: String?
    let id: MCPJSONValue?
    let method: String
    let params: MCPJSONValue?
}

// MARK: - Client Config Formatters

nonisolated enum MCPClientConfigFormatter {
    static func endpointURLString(port: UInt16) -> String {
        "http://127.0.0.1:\(port)/mcp"
    }

    static func maskedToken(_ token: String) -> String {
        guard token.count > 10 else {
            return String(repeating: "•", count: max(token.count, 8))
        }
        let prefix = token.prefix(6)
        let suffix = token.suffix(4)
        return "\(prefix)\(String(repeating: "•", count: 14))\(suffix)"
    }

    static func makeJSON(port: UInt16, token: String, requireAuth: Bool) -> String {
        let url = endpointURLString(port: port)
        if requireAuth {
            return """
            {
              "mcpServers": {
                "melodica": {
                  "type": "streamable-http",
                  "url": "\(url)",
                  "headers": {
                    "Authorization": "Bearer \(token)"
                  }
                }
              }
            }
            """
        } else {
            return """
            {
              "mcpServers": {
                "melodica": {
                  "type": "streamable-http",
                  "url": "\(url)"
                }
              }
            }
            """
        }
    }

    static func makeTOML(port: UInt16, token: String, requireAuth: Bool) -> String {
        let url = endpointURLString(port: port)
        if requireAuth {
            return """
            [mcp_servers.melodica]
            url = "\(url)"
            http_headers = { Authorization = "Bearer \(token)" }
            """
        } else {
            return """
            [mcp_servers.melodica]
            url = "\(url)"
            """
        }
    }

    static func makeYAML(port: UInt16, token: String, requireAuth: Bool) -> String {
        let url = endpointURLString(port: port)
        if requireAuth {
            return """
            mcpServers:
              melodica:
                type: streamable-http
                url: \(url)
                headers:
                  Authorization: "Bearer \(token)"
            """
        } else {
            return """
            mcpServers:
              melodica:
                type: streamable-http
                url: \(url)
            """
        }
    }
}
#endif
