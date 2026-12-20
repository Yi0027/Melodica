// MCP,MCPRecoveryStore.swift
// SQLite-backed pre-mutation snapshots (AI Recovery) and audit activity log for Melodica MCP Bridge.

#if os(macOS)
import Foundation

/// Coordinates SQLite persistence, snapshot creation, and one-click rollback for AI mutations.
@MainActor
final class MCPRecoveryStore {
    static let shared = MCPRecoveryStore()

    private let maxSnapshots = 100
    private let maxActivities = 500
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {}

    // MARK: - Activity Log

    func recordActivity(
        toolName: String,
        argsSummary: String,
        status: MCPActivityStatus,
        message: String,
        durationMs: Int
    ) {
        let row = MelodicaDatabase.MCPActivityDBRow(
            id: UUID().uuidString,
            timestamp: Date().timeIntervalSince1970,
            toolName: toolName,
            argsSummary: argsSummary,
            status: status.rawValue,
            message: message,
            durationMs: max(0, durationMs)
        )
        MelodicaDatabase.shared.insertMCPActivity(row)
        MelodicaDatabase.shared.pruneMCPActivity(keepLast: maxActivities)
    }

    func loadActivities() -> [MCPActivityItem] {
        MelodicaDatabase.shared.loadMCPActivity(limit: maxActivities).map { row in
            MCPActivityItem(
                id: row.id,
                timestamp: Date(timeIntervalSince1970: row.timestamp),
                toolName: row.toolName,
                argsSummary: row.argsSummary,
                status: MCPActivityStatus(rawValue: row.status) ?? .error,
                message: row.message,
                durationMs: row.durationMs
            )
        }
    }

    func clearActivities() {
        MelodicaDatabase.shared.clearMCPActivity()
    }

    // MARK: - Snapshots

    func captureSnapshot(
        toolName: String,
        kind: MCPSnapshotKind,
        summary: String,
        targetCount: Int,
        payload: MCPSnapshotPayload
    ) {
        guard let data = try? encoder.encode(payload) else { return }
        let row = MelodicaDatabase.MCPSnapshotDBRow(
            id: UUID().uuidString,
            createdAt: Date().timeIntervalSince1970,
            toolName: toolName,
            kind: kind.rawValue,
            summary: summary,
            targetCount: targetCount,
            payloadJSON: data,
            restoredAt: nil
        )
        MelodicaDatabase.shared.insertMCPSnapshot(row)
        MelodicaDatabase.shared.pruneMCPSnapshots(keepLast: maxSnapshots)
        pruneOrphanBlobFolders()
    }

    private var recoveryBlobsBaseURL: URL {
        let dir = AppStoragePaths.applicationSupportURL.appendingPathComponent("mcp_recovery_blobs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Archives all existing image files of `groups` so group deletion/overwrite can be rolled back.
    func archiveCoverGroupFiles(for groups: [ArtworkPresetGroup]) -> String? {
        let paths = groups.flatMap(\.artworkPaths)
        guard !paths.isEmpty else { return nil }
        let folderName = UUID().uuidString
        let destFolder = recoveryBlobsBaseURL.appendingPathComponent(folderName)
        try? FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
        let manager = ArtworkPresetManager.shared
        var copiedAny = false
        for stored in paths {
            let resolved = manager.resolvedURL(for: stored)
            guard FileManager.default.fileExists(atPath: resolved.path) else { continue }
            let dest = destFolder.appendingPathComponent(resolved.lastPathComponent)
            if !FileManager.default.fileExists(atPath: dest.path),
               (try? FileManager.default.copyItem(at: resolved, to: dest)) != nil {
                copiedAny = true
            }
        }
        if !copiedAny {
            try? FileManager.default.removeItem(at: destFolder)
            return nil
        }
        return folderName
    }

    private func pruneOrphanBlobFolders() {
        let liveFolders: Set<String> = Set(loadSnapshots().compactMap { snap in
            if case .coverGroups(let g) = snap.payload {
                return g.blobFolderName
            }
            return nil
        })
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: recoveryBlobsBaseURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in entries where !liveFolders.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func loadSnapshots() -> [MCPSnapshotItem] {
        MelodicaDatabase.shared.loadMCPSnapshots(limit: maxSnapshots).compactMap { row in
            guard let kind = MCPSnapshotKind(rawValue: row.kind),
                  let payload = try? decoder.decode(MCPSnapshotPayload.self, from: row.payloadJSON) else {
                return nil
            }
            return MCPSnapshotItem(
                id: row.id,
                createdAt: Date(timeIntervalSince1970: row.createdAt),
                toolName: row.toolName,
                kind: kind,
                summary: row.summary,
                targetCount: row.targetCount,
                payload: payload,
                restoredAt: row.restoredAt.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    func clearSnapshots() {
        MelodicaDatabase.shared.clearMCPSnapshots()
        try? FileManager.default.removeItem(at: recoveryBlobsBaseURL)
    }

    // MARK: - Pre-Mutation Helpers

    func makePlaylistSnapshotEntries(from libraryVM: LibraryViewModel) -> [MCPPlaylistSnapshotEntry] {
        libraryVM.playlists.map { playlist in
            MCPPlaylistSnapshotEntry(
                name: playlist.name,
                trackKeys: playlist.tracks.map { Self.trackLookupKey($0) }
            )
        }
    }

    func makeSmartPlaylistsJSON() -> Data? {
        try? encoder.encode(SmartPlaylistViewModel.shared.playlists)
    }

    func makeFavoritesSnapshotEntries(from playerVM: PlayerViewModel) -> [MCPFavoriteSnapshotEntry] {
        playerVM.favorites.map { MCPFavoriteSnapshotEntry(trackKey: Self.trackLookupKey($0)) }
    }

    func makeAudioDSPSnapshot() -> MCPAudioDSPSnapshot {
        let eq = EqualizerManager.shared
        let fx = AudioEffectsManager.shared
        let pm = EQPresetManager.shared
        let s = SettingsManager.shared
        return MCPAudioDSPSnapshot(
            eqEnabled: eq.isEnabled,
            eqGains: eq.bands.map(\.gain),
            reverbPreset: fx.reverbPreset,
            reverbWetDry: fx.reverbWetDry,
            delayEnabled: fx.delayEnabled,
            delayTime: fx.delayTime,
            delayFeedback: fx.delayFeedback,
            delayLowPassCutoff: fx.delayLowPassCutoff,
            delayWetDry: fx.delayWetDry,
            activePresetID: pm.activePresetID?.uuidString,
            eqPresetsJSON: try? encoder.encode(pm.presets),
            autoApplyEQByGenre: pm.autoApplyByGenre,
            spatialEnabled: s.spatialAudioEnabled,
            spatialAlgorithm: s.spatialAlgorithm,
            spatialStereoSpeakers: s.spatialStereoSpeakers,
            spatialSpeakerSpread: s.spatialSpeakerSpread,
            spatialPan: s.spatialPan,
            spatialDistance: s.spatialDistance,
            spatialElevation: s.spatialElevation,
            spatialRoomPreset: s.spatialRoomPreset,
            spatialReverbBlend: s.spatialReverbBlend,
            spatialObstruction: s.spatialObstruction,
            spatialOcclusion: s.spatialOcclusion,
            spatialRolloff: s.spatialRolloff,
            gaplessEnabled: s.gaplessEnabled,
            gaplessThreshold: s.gaplessThreshold,
            crossfadeEnabled: s.crossfadeEnabled,
            crossfadeDuration: s.crossfadeDuration,
            silenceSkipEnabled: s.silenceSkipEnabled,
            silenceSkipThreshold: s.silenceSkipThreshold,
            rgMode: s.rgMode,
            autoVolumeLevelingEnabled: s.autoVolumeLevelingEnabled,
            selectedAudioDeviceUID: s.selectedAudioDeviceUID,
            hasSelectedAudioDeviceUID: true,
            autoSampleRateEnabled: s.autoSampleRateEnabled,
            hogModeEnabled: s.hogModeEnabled,
            directModeEnabled: s.directModeEnabled
        )
    }

    func makeUISnapshot(from libraryVM: LibraryViewModel) -> MCPUISnapshot {
        let settings = SettingsManager.shared
        return MCPUISnapshot(
            activeTheme: settings.activeTheme,
            colorTheme: settings.liquidGlassStyles.sidebar.rawValue,
            animationStyle: settings.animationStyle.rawValue,
            sortField: libraryVM.sortField.rawValue,
            searchText: libraryVM.searchText,
            liquidGlassStylesJSON: try? encoder.encode(settings.liquidGlassStyles),
            visualizationMode: settings.visualizationMode
        )
    }

    // MARK: - Restore

    func restore(
        snapshot: MCPSnapshotItem,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws {
        switch snapshot.payload {
        case .playlists(let entries):
            let resolvedPlaylists: [(name: String, tracks: [Track])] = entries.map { entry in
                let tracks = entry.trackKeys.compactMap { Self.resolveTrack(key: $0, in: libraryVM.tracks) }
                return (name: entry.name, tracks: tracks)
            }
            libraryVM.playlists = resolvedPlaylists
            libraryVM.savePlaylistsToCache()

        case .smartPlaylistsJSON(let jsonData):
            let decoded = try decoder.decode([SmartPlaylist].self, from: jsonData)
            SmartPlaylistViewModel.shared.replaceAll(decoded)
            let favPaths = Set(playerVM.favorites.map { $0.url.path })
            SmartPlaylistViewModel.shared.refreshAllCaches(library: libraryVM.tracks, favoriteURLs: favPaths)

        case .favorites(let entries):
            let restoredFavs = entries.compactMap { Self.resolveTrack(key: $0.trackKey, in: libraryVM.tracks) }
            playerVM.favorites = restoredFavs
            playerVM.saveState()

        case .ratings(let entries):
            for entry in entries {
                if let track = Self.resolveTrack(id: entry.trackID, smartHash: entry.smartHash, path: entry.filePath, in: libraryVM.tracks) {
                    let stars = Self.starsFromByteRating(entry.previousRating)
                    libraryVM.setRating(stars, for: track)
                }
            }

        case .trackTags(let entries):
            for entry in entries {
                guard let track = Self.resolveTrack(id: entry.trackID, smartHash: nil, path: entry.filePath, in: libraryVM.tracks) else {
                    continue
                }
                let folderAccess = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
                let startedFolder = folderAccess.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
                defer {
                    if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
                    if let folderAccess, startedFolder { SecurityScopeManager.shared.stopAccessing(folderAccess) }
                }

                let targetID3: ID3TargetVersion? = entry.isMP3 ? ID3TargetVersion(rawValue: entry.id3VersionRaw ?? "") : nil
                let payload = TagEditPayload(
                    title: entry.title,
                    artist: entry.artist,
                    album: entry.album,
                    albumArtist: entry.albumArtist,
                    year: entry.year,
                    genre: entry.genre,
                    trackNumber: entry.trackNumber,
                    coverChange: .keep,
                    targetID3Version: targetID3
                )
                let result = await MetadataWriter.writeTagsAsync(payload, to: track.url)
                if case .failure(let err) = result {
                    throw err
                }
                let newHash = SmartTrackIDService.makeHash(for: track.url)
                libraryVM.applyWrittenTags(for: track, payload: payload, newSmartHash: newHash, playerVM: playerVM)
            }

        case .audioDSP(let dsp):
            let eq = EqualizerManager.shared
            for i in 0..<min(eq.bands.count, dsp.eqGains.count) {
                eq.bands[i].gain = dsp.eqGains[i]
            }
            eq.isEnabled = dsp.eqEnabled
            eq.save()
            NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)

            let targetPresetID = dsp.activePresetID.flatMap(UUID.init(uuidString:))
            if let presetsData = dsp.eqPresetsJSON,
               let decodedPresets = try? decoder.decode([EQPreset].self, from: presetsData) {
                EQPresetManager.shared.replaceAll(decodedPresets, activePresetID: targetPresetID)
            } else {
                EQPresetManager.shared.activePresetID = targetPresetID
                EQPresetManager.shared.syncActivePresetState()
            }

            if let autoApply = dsp.autoApplyEQByGenre {
                EQPresetManager.shared.autoApplyByGenre = autoApply
                EQPresetManager.shared.save()
            }

            let fx = AudioEffectsManager.shared
            fx.reverbPreset = dsp.reverbPreset
            fx.reverbWetDry = dsp.reverbWetDry
            fx.delayEnabled = dsp.delayEnabled
            fx.delayTime = dsp.delayTime
            fx.delayFeedback = dsp.delayFeedback
            fx.delayLowPassCutoff = dsp.delayLowPassCutoff
            fx.delayWetDry = dsp.delayWetDry
            fx.save()

            let s = SettingsManager.shared
            if let v = dsp.spatialEnabled { s.setSpatialAudioEnabled(v) }
            if let v = dsp.spatialAlgorithm { s.setSpatialAlgorithm(v) }
            if let v = dsp.spatialStereoSpeakers { s.setSpatialStereoSpeakers(v) }
            if let v = dsp.spatialSpeakerSpread { s.setSpatialSpeakerSpread(v) }
            if let v = dsp.spatialPan { s.setSpatialPan(v) }
            if let v = dsp.spatialDistance { s.setSpatialDistance(v) }
            if let v = dsp.spatialElevation { s.setSpatialElevation(v) }
            if let v = dsp.spatialRoomPreset { s.setSpatialRoomPreset(v) }
            if let v = dsp.spatialReverbBlend { s.setSpatialReverbBlend(v) }
            if let v = dsp.spatialObstruction { s.setSpatialObstruction(v) }
            if let v = dsp.spatialOcclusion { s.setSpatialOcclusion(v) }
            if let v = dsp.spatialRolloff { s.setSpatialRolloff(v) }

            if let v = dsp.gaplessEnabled { s.setGapless(enabled: v) }
            if let v = dsp.gaplessThreshold { s.setGaplessThreshold(v) }
            if let v = dsp.crossfadeEnabled { s.setCrossfade(enabled: v) }
            if let v = dsp.crossfadeDuration { s.setCrossfadeDuration(v) }
            if let v = dsp.silenceSkipEnabled { s.setSilenceSkip(enabled: v) }
            if let v = dsp.silenceSkipThreshold { s.setSilenceSkipThreshold(v) }
            if let v = dsp.rgMode { s.setRGMode(v) }
            if let v = dsp.autoVolumeLevelingEnabled { s.setAutoVolumeLevelingEnabled(v) }

            if dsp.hasSelectedAudioDeviceUID == true {
                s.setSelectedAudioDeviceUID(dsp.selectedAudioDeviceUID)
            }
            if let v = dsp.autoSampleRateEnabled { s.setAutoSampleRateEnabled(v) }
            if let v = dsp.hogModeEnabled { s.setHogModeEnabled(v) }
            if let v = dsp.directModeEnabled { s.setDirectModeEnabled(v) }

        case .uiState(let ui):
            let settings = SettingsManager.shared
            if !ui.activeTheme.isEmpty {
                settings.setTheme(ui.activeTheme)
            }
            if let anim = AnimationStyleMode(rawValue: ui.animationStyle) {
                settings.setAnimationStyle(anim)
            }
            if let lgData = ui.liquidGlassStylesJSON,
               let decoded = try? decoder.decode(LiquidGlassSurfaceStyles.self, from: lgData) {
                for element in LiquidGlassElement.allCases {
                    settings.setLiquidGlassStyle(decoded[element], for: element)
                }
            }
            if let visRaw = ui.visualizationMode,
               let mode = VisualizationEngine.VisualizationMode.allCases.first(where: {
                   $0.rawValue.caseInsensitiveCompare(visRaw) == .orderedSame
               }) {
                VisualizationEngine.shared.setMode(mode)
            }
            if let sort = Track.SortField(rawValue: ui.sortField) {
                libraryVM.sortField = sort
            }
            libraryVM.searchText = ui.searchText

        case .lyrics(let entries):
            for entry in entries {
                let lrcURL = URL(fileURLWithPath: entry.lrcPath)
                let folderAccess = libraryVM.watchedFolders.first(where: { entry.lrcPath.hasPrefix($0.url.path) })?.url
                let startedFolder = folderAccess.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                let startedFile = SecurityScopeManager.shared.startAccessing(lrcURL)
                defer {
                    if startedFile { SecurityScopeManager.shared.stopAccessing(lrcURL) }
                    if let folderAccess, startedFolder { SecurityScopeManager.shared.stopAccessing(folderAccess) }
                }

                if entry.existedBefore {
                    if let rawData = entry.previousRawData {
                        try rawData.write(to: lrcURL, options: .atomic)
                    } else if let prev = entry.previousContent {
                        try prev.write(to: lrcURL, atomically: true, encoding: .utf8)
                    }
                } else {
                    if FileManager.default.fileExists(atPath: lrcURL.path) {
                        try FileManager.default.removeItem(at: lrcURL)
                    }
                }

                if let track = Self.resolveTrack(id: entry.trackID, smartHash: nil, path: entry.filePath, in: libraryVM.tracks) {
                    libraryVM.applyTrackLyricsURL(entry.existedBefore ? lrcURL : nil, for: track, playerVM: playerVM)
                }
            }

        case .replayGain(let entries):
            for entry in entries {
                if let track = Self.resolveTrack(id: entry.trackID, smartHash: entry.smartHash, path: entry.filePath, in: libraryVM.tracks) {
                    libraryVM.applyTrackReplayGain(
                        gain: entry.previousGain,
                        peak: entry.previousPeak,
                        albumGain: entry.previousAlbumGain,
                        albumPeak: entry.previousAlbumPeak,
                        for: track,
                        playerVM: playerVM
                    )
                }
            }

        case .covers(let entries):
            for entry in entries {
                if entry.storage == "file", let filePath = entry.trackFilePath {
                    guard let track = Self.resolveTrack(id: entry.targetID, smartHash: nil, path: filePath, in: libraryVM.tracks) else {
                        continue
                    }
                    let folderAccess = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
                    let startedFolder = folderAccess.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                    let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
                    let currentTags = try? await MetadataWriter.readTags(from: track.url)
                    let coverChange: CoverModification
                    if entry.existedBefore, let data = entry.previousImageData {
                        let format: CoverFormat = (entry.previousMimeType?.lowercased().contains("png") == true) ? .png : .jpeg
                        coverChange = .replace(data: data, format: format, maxDimension: nil)
                    } else {
                        coverChange = .remove
                    }
                    let payload = TagEditPayload(
                        title: currentTags?.title ?? track.title,
                        artist: currentTags?.artist ?? track.artist,
                        album: currentTags?.album ?? track.album,
                        albumArtist: currentTags?.albumArtist ?? (track.albumArtist ?? ""),
                        year: currentTags?.year ?? (track.year.map(String.init) ?? ""),
                        genre: currentTags?.genre ?? (track.genre ?? ""),
                        trackNumber: currentTags?.trackNumber ?? (track.trackNumber.map(String.init) ?? ""),
                        coverChange: coverChange,
                        targetID3Version: currentTags?.id3Version
                    )
                    let writeRes = await MetadataWriter.writeTagsAsync(payload, to: track.url)
                    if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
                    if let folderAccess, startedFolder { SecurityScopeManager.shared.stopAccessing(folderAccess) }
                    if case .failure(let err) = writeRes {
                        throw err
                    }
                    MetadataReader.invalidateCachedArtwork(for: track.url)
                    let newArtURL = await MetadataReader.enrichArtwork(for: track)
                    libraryVM.applyTrackAlbumArtURL(newArtURL, for: track, playerVM: playerVM)
                } else {
                    guard let artworkType = Self.resolveArtworkType(targetType: entry.targetType, targetID: entry.targetID, in: libraryVM) else {
                        continue
                    }
                    if entry.existedBefore, let data = entry.previousImageData {
                        _ = UserArtworkManager.saveData(data, for: artworkType)
                    } else {
                        UserArtworkManager.delete(for: artworkType)
                    }
                    if entry.targetType == "track", let path = entry.trackFilePath,
                       let track = Self.resolveTrack(id: entry.targetID, smartHash: nil, path: path, in: libraryVM.tracks) {
                        MetadataReader.invalidateCachedArtwork(for: track.url)
                        let freshArt = await MetadataReader.enrichArtwork(for: track)
                        libraryVM.applyTrackAlbumArtURL(freshArt, for: track, playerVM: playerVM)
                    } else if entry.targetType == "album" {
                        let matching = libraryVM.tracks.filter { $0.album.caseInsensitiveCompare(entry.targetID) == .orderedSame }
                        for t in matching {
                            let freshArt = await MetadataReader.enrichArtwork(for: t)
                            libraryVM.applyTrackAlbumArtURL(freshArt, for: t, playerVM: playerVM)
                        }
                    }
                }
            }

        case .coverGroups(let snap):
            if let folderName = snap.blobFolderName {
                let archiveDir = recoveryBlobsBaseURL.appendingPathComponent(folderName)
                let destDir = ArtworkPresetManager.shared.presetsFolderURL()
                if let files = try? FileManager.default.contentsOfDirectory(
                    at: archiveDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    for file in files {
                        let dest = destDir.appendingPathComponent(file.lastPathComponent)
                        if !FileManager.default.fileExists(atPath: dest.path) {
                            try? FileManager.default.copyItem(at: file, to: dest)
                        }
                    }
                }
            }
            let decoded = try decoder.decode([ArtworkPresetGroup].self, from: snap.groupsJSON)
            ArtworkPresetManager.shared.replaceAll(decoded)

        case .clipSettings(let entries):
            for entry in entries {
                if let track = Self.resolveTrack(id: entry.trackID, smartHash: entry.smartHash, path: entry.filePath, in: libraryVM.tracks) {
                    ClipManager.shared.setAudioOffset(entry.previousOffset, for: track)
                }
            }

        case .trackStats(let entries):
            var restored: [String: TrackStatistics?] = [:]
            for entry in entries {
                if let data = entry.previousStatsJSON,
                   let decoded = try? decoder.decode(TrackStatistics.self, from: data) {
                    restored[entry.trackHash] = decoded
                } else {
                    restored[entry.trackHash] = nil
                }
            }
            await TrackStatisticsService.shared.restoreStatistics(entries: restored)
        }

        MelodicaDatabase.shared.markMCPSnapshotRestored(id: snapshot.id, at: Date())
    }

    // MARK: - Lookup Helpers

    static func trackLookupKey(_ track: Track) -> String {
        if let hash = track.smartHash, !hash.isEmpty {
            return "hash:\(hash)"
        }
        return "path:\(track.url.absoluteString)"
    }

    static func resolveTrack(key: String, in library: [Track]) -> Track? {
        if key.hasPrefix("hash:") {
            let hash = String(key.dropFirst(5))
            if let found = library.first(where: { $0.smartHash == hash }) {
                return found
            }
        } else if key.hasPrefix("path:") {
            let path = String(key.dropFirst(5))
            if let found = library.first(where: { $0.url.absoluteString == path || $0.url.path == path }) {
                return found
            }
        }
        return library.first(where: {
            $0.smartHash == key || $0.url.absoluteString == key || $0.url.path == key || $0.id.uuidString == key
        })
    }

    private static func resolveTrack(id: String, smartHash: String?, path: String, in library: [Track]) -> Track? {
        if let uuid = UUID(uuidString: id), let found = library.first(where: { $0.id == uuid }) {
            return found
        }
        if let smartHash, !smartHash.isEmpty, let found = library.first(where: { $0.smartHash == smartHash }) {
            return found
        }
        return library.first(where: { $0.url.path == path })
    }

    private static func resolveArtworkType(
        targetType: String,
        targetID: String,
        in libraryVM: LibraryViewModel
    ) -> UserArtworkManager.ArtworkType? {
        switch targetType {
        case "artist":
            return .artist(targetID)
        case "genre":
            return .genre(targetID)
        case "playlist":
            return .playlist(targetID)
        case "smart_playlist":
            if let uuid = UUID(uuidString: targetID) {
                return .smartPlaylist(uuid)
            }
            return SmartPlaylistViewModel.shared.playlists.first(where: {
                $0.name.caseInsensitiveCompare(targetID) == .orderedSame
            }).map { .smartPlaylist($0.id) }
        case "album":
            return .album(targetID)
        case "track":
            if let track = resolveTrack(key: targetID, in: libraryVM.tracks) {
                return .track(UserArtworkManager.trackArtworkKey(for: track))
            }
            return .track(targetID)
        default:
            return nil
        }
    }

    private static func starsFromByteRating(_ byteRating: Int?) -> Int? {
        guard let r = byteRating, r > 0 else { return nil }
        if r <= 51 { return 1 }
        if r <= 102 { return 2 }
        if r <= 153 { return 3 }
        if r <= 204 { return 4 }
        return 5
    }
}
#endif
