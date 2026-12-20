// MCP,MCPToolHandlers+Library.swift
// Implementations for Group 1 (Library, Search, Stats, Recommendations) and Group 4 (Lyrics) MCP tools.

#if os(macOS)
import Foundation

@MainActor
enum MCPToolHandlersLibrary {

    // MARK: - Canonical Artist & Genre Aggregation

    private static func splitTokens(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: "/,&;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func canonicalArtists(from tracks: [Track]) -> [(name: String, tracks: Int, duration: Double)] {
        struct Acc {
            var variants: [String: Int] = [:]
            var trackCount = 0
            var duration: Double = 0
        }
        var map: [String: Acc] = [:]
        for track in tracks {
            let parts = splitTokens(track.artist)
            let tokens = parts.isEmpty
                ? (track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [track.artist.trimmingCharacters(in: .whitespacesAndNewlines)])
                : parts
            var seenInTrack = Set<String>()
            for rawName in tokens {
                let key = rawName.lowercased()
                guard seenInTrack.insert(key).inserted else { continue }
                var acc = map[key] ?? Acc()
                acc.variants[rawName, default: 0] += 1
                acc.trackCount += 1
                acc.duration += track.duration
                map[key] = acc
            }
        }
        return map.values.map { acc in
            let display = acc.variants.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key ?? ""
            return (name: display, tracks: acc.trackCount, duration: acc.duration)
        }
    }

    static func canonicalGenres(from tracks: [Track]) -> [(name: String, count: Int, duration: Double)] {
        struct Acc {
            var variants: [String: Int] = [:]
            var trackCount = 0
            var duration: Double = 0
        }
        var map: [String: Acc] = [:]
        for track in tracks {
            let parts = splitTokens(track.genre)
            var seenInTrack = Set<String>()
            for rawGenre in parts {
                let key = rawGenre.lowercased()
                guard seenInTrack.insert(key).inserted else { continue }
                var acc = map[key] ?? Acc()
                acc.variants[rawGenre, default: 0] += 1
                acc.trackCount += 1
                acc.duration += track.duration
                map[key] = acc
            }
        }
        return map.values.map { acc in
            let display = acc.variants.max { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key > rhs.key
            }?.key ?? ""
            return (name: display, count: acc.trackCount, duration: acc.duration)
        }
    }

    // MARK: - Validation Helpers

    static func validateIntParam(
        _ value: MCPJSONValue?,
        name: String,
        defaultValue: Int,
        min minVal: Int,
        max maxVal: Int
    ) throws -> Int {
        guard let value else { return defaultValue }
        guard case .int(let num) = value else {
            throw MCPError.invalidParams("'\(name)' must be an integer between \(minVal) and \(maxVal).")
        }
        guard num >= minVal && num <= maxVal else {
            throw MCPError.invalidParams("'\(name)' must be between \(minVal) and \(maxVal) (got \(num)).")
        }
        return num
    }

    static func validateOffset(_ value: MCPJSONValue?) throws -> Int {
        guard let value else { return 0 }
        guard case .int(let num) = value, num >= 0 else {
            throw MCPError.invalidParams("'offset' must be a non-negative integer.")
        }
        return num
    }

    static func validateDoubleParam(
        _ value: MCPJSONValue?,
        name: String,
        min minVal: Double,
        max maxVal: Double
    ) throws -> Double? {
        guard let value else { return nil }
        guard let d = value.doubleValue, d.isFinite else {
            throw MCPError.invalidParams("'\(name)' must be a finite number between \(minVal) and \(maxVal).")
        }
        guard d >= minVal && d <= maxVal else {
            throw MCPError.invalidParams("'\(name)' = \(d) is out of allowed range [\(minVal), \(maxVal)].")
        }
        return d
    }

    // MARK: - Group 1: Library, Search, Stats & Recommendations

    static func browseLibrary(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        guard let entity = args["entity"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: entity")
        }
        switch entity {
        case "albums":
            return try listAlbums(args: args, policy: policy, libraryVM: libraryVM)
        case "artists":
            return try listArtists(args: args, policy: policy, libraryVM: libraryVM)
        case "genres":
            return try listGenres(args: args, policy: policy, libraryVM: libraryVM)
        case "watched_folders":
            return listWatchedFolders(policy: policy, libraryVM: libraryVM)
        case "cue_albums":
            return try listCUEAlbums(args: args, policy: policy, libraryVM: libraryVM)
        case "clips":
            return try listClips(args: args, policy: policy, libraryVM: libraryVM)
        case "favorites":
            return try MCPToolHandlersPlayback.listFavorites(args: args, policy: policy, playerVM: playerVM)
        case "recovery_snapshots":
            return try listRecoverySnapshots(args: args)
        default:
            throw MCPError.invalidParams("Unsupported entity '\(entity)'. Allowed: albums, artists, genres, watched_folders, cue_albums, clips, favorites, recovery_snapshots.")
        }
    }

    static func listCUEAlbums(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let includeTracks = args["include_tracks"]?.boolValue ?? false
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        var visible = libraryVM.cueAlbums.filter { policy.isPathVisible($0.file.path) }
        if !query.isEmpty {
            visible = visible.filter { album in
                album.title.lowercased().contains(query) ||
                album.performer.lowercased().contains(query) ||
                (album.genre?.lowercased().contains(query) ?? false)
            }
        }
        visible.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let page = Array(visible.dropFirst(offset).prefix(limit))

        return .object([
            "total_cue_albums": .int(visible.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "cue_albums": .array(page.map { album in
                var obj: [String: MCPJSONValue] = [
                    "title": .string(album.title),
                    "performer": .string(album.performer),
                    "file_path": .string(album.file.path),
                    "track_count": .int(album.tracks.count)
                ]
                if let y = album.year { obj["year"] = .int(y) }
                if let g = album.genre, !g.isEmpty { obj["genre"] = .string(g) }
                if includeTracks {
                    obj["tracks"] = .array(album.makeTracks().map { MCPToolRegistry.trackSummaryJSON($0) })
                }
                return .object(obj)
            })
        ])
    }

    static func listClips(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let visibleFolders = visibleWatchedFolders(in: libraryVM, policy: policy)
        let startedFolders = visibleFolders.compactMap { wf -> URL? in
            SecurityScopeManager.shared.startAccessing(wf.url) ? wf.url : nil
        }
        defer {
            for url in startedFolders {
                SecurityScopeManager.shared.stopAccessing(url)
            }
        }

        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let videoIndex = buildVideoIndex(for: visible)

        var matches: [(track: Track, clipURL: URL, subtitleURL: URL?, offsetSec: TimeInterval)] = []
        for track in visible {
            guard !policy.isTrackMetadataOnly(track) else { continue }
            guard let clipURL = ClipManager.findClip(for: track.url, title: track.title, indexedVideosByDir: videoIndex),
                  policy.isPathVisible(clipURL.path) else { continue }
            if !query.isEmpty {
                let hit = track.title.lowercased().contains(query) ||
                    track.artist.lowercased().contains(query) ||
                    track.album.lowercased().contains(query) ||
                    clipURL.lastPathComponent.lowercased().contains(query)
                if !hit { continue }
            }
            let subURL = LyricsParser.findVideoSubtitles(for: clipURL)
            let offsetSec = ClipManager.shared.audioOffset(for: track)
            matches.append((track, clipURL, subURL, offsetSec))
        }

        let page = Array(matches.dropFirst(offset).prefix(limit))
        return .object([
            "total_clips": .int(matches.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "clips": .array(page.map { item in
                var obj: [String: MCPJSONValue] = [
                    "track_id": .string(item.track.id.uuidString),
                    "title": .string(item.track.title),
                    "artist": .string(item.track.artist),
                    "album": .string(item.track.album),
                    "track_path": .string(item.track.url.path),
                    "clip_path": .string(item.clipURL.path),
                    "clip_file_name": .string(item.clipURL.lastPathComponent),
                    "audio_offset_sec": .double((item.offsetSec * 100).rounded() / 100)
                ]
                if let sub = item.subtitleURL {
                    obj["subtitle_path"] = .string(sub.path)
                }
                return .object(obj)
            })
        ])
    }

    private static func buildVideoIndex(for tracks: [Track]) -> [String: [URL]] {
        let subDirs = ["Clips", "clips", "Videos", "videos"]
        var dirs = Set<URL>()
        for track in tracks {
            let real = ClipManager.realFileURL(from: track.url)
            let base = real.deletingLastPathComponent().standardizedFileURL
            dirs.insert(base)
            for sub in subDirs {
                dirs.insert(base.appendingPathComponent(sub, isDirectory: true).standardizedFileURL)
            }
        }
        var foundVideos: [URL] = []
        let fm = FileManager.default
        for dir in dirs where fm.fileExists(atPath: dir.path) {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items where ClipManager.supportedVideoExtensions.contains(url.pathExtension.lowercased()) {
                foundVideos.append(url)
            }
        }
        return ClipManager.indexVideosByDirectory(foundVideos)
    }

    static func getLibraryInsights(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        let section = args["section"]?.stringValue ?? "summary"
        switch section {
        case "summary":
            return getLibrarySummary(policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "listening_stats":
            return try await getListeningStats(args: args, policy: policy, libraryVM: libraryVM)
        case "recommendations":
            return try await getRecommendations(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "capabilities":
            return getBridgeCapabilities(policy: policy, config: config, libraryVM: libraryVM)
        case "all":
            return .object([
                "summary": getLibrarySummary(policy: policy, libraryVM: libraryVM, playerVM: playerVM),
                "capabilities": getBridgeCapabilities(policy: policy, config: config, libraryVM: libraryVM)
            ])
        default:
            throw MCPError.invalidParams("Invalid section '\(section)'. Allowed: summary, listening_stats, recommendations, capabilities, all.")
        }
    }

    static func auditLibrary(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let scope = args["scope"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: scope")
        }
        switch scope {
        case "covers":
            return try await MCPToolHandlersCovers.auditCovers(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "duplicates":
            return try auditDuplicates(args: args, policy: policy, libraryVM: libraryVM)
        case "missing_metadata":
            return try auditMissingMetadata(args: args, policy: policy, libraryVM: libraryVM)
        case "missing_files":
            return try auditMissingFiles(args: args, policy: policy, libraryVM: libraryVM)
        default:
            throw MCPError.invalidParams("Invalid scope '\(scope)'. Allowed: covers, duplicates, missing_metadata, missing_files.")
        }
    }

    private static func auditDuplicates(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let strategy = args["strategy"]?.stringValue ?? "all"
        guard ["all", "exact_hash", "artist_title", "multi_format"].contains(strategy) else {
            throw MCPError.invalidParams("Invalid strategy '\(strategy)'. Allowed: all, exact_hash, artist_title, multi_format.")
        }
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        var groups: [MCPJSONValue] = []
        var seenExactIDSets = Set<Set<UUID>>()

        if strategy == "all" || strategy == "exact_hash" {
            var byHash: [String: [Track]] = [:]
            for t in visible {
                if let h = t.smartHash, !h.isEmpty {
                    byHash[h, default: []].append(t)
                }
            }
            for (hash, list) in byHash.sorted(by: { $0.key < $1.key }) where list.count >= 2 {
                let idSet = Set(list.map(\.id))
                seenExactIDSets.insert(idSet)
                let formats = Array(Set(list.map { $0.url.pathExtension.lowercased() })).sorted()
                groups.append(.object([
                    "match_type": .string("exact_hash"),
                    "key": .string(hash),
                    "multi_format": .bool(formats.count >= 2),
                    "formats": .array(formats.map { .string($0) }),
                    "track_count": .int(list.count),
                    "tracks": .array(list.map { MCPToolRegistry.trackSummaryJSON($0) })
                ]))
            }
        }

        if strategy == "all" || strategy == "artist_title" || strategy == "multi_format" {
            var byMeta: [String: [Track]] = [:]
            for t in visible {
                let artist = t.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let title = t.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !title.isEmpty else { continue }
                byMeta["\(artist) — \(title)", default: []].append(t)
            }
            for (key, list) in byMeta.sorted(by: { $0.key < $1.key }) where list.count >= 2 {
                let formats = Array(Set(list.map { $0.url.pathExtension.lowercased() })).sorted()
                let isMulti = formats.count >= 2
                if strategy == "multi_format" && !isMulti { continue }
                if strategy == "all" && seenExactIDSets.contains(Set(list.map(\.id))) { continue }
                groups.append(.object([
                    "match_type": .string(isMulti ? "multi_format" : "artist_title"),
                    "key": .string(key),
                    "multi_format": .bool(isMulti),
                    "formats": .array(formats.map { .string($0) }),
                    "track_count": .int(list.count),
                    "tracks": .array(list.map { MCPToolRegistry.trackSummaryJSON($0) })
                ]))
            }
        }

        let page = Array(groups.dropFirst(offset).prefix(limit))
        return .object([
            "scope": .string("duplicates"),
            "strategy": .string(strategy),
            "total_groups": .int(groups.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "groups": .array(page)
        ])
    }

    private static func auditMissingMetadata(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let allowedFields: Set<String> = ["album", "genre", "year", "track_number", "album_artist", "lyrics", "replay_gain"]
        let defaultFields = ["album", "genre", "year", "track_number"]
        let fields: [String]
        if let arr = args["fields"]?.stringArrayValue(), !arr.isEmpty {
            for f in arr where !allowedFields.contains(f) {
                throw MCPError.invalidParams("Invalid metadata field '\(f)'. Allowed: \(allowedFields.sorted().joined(separator: ", ")).")
            }
            fields = arr
        } else {
            fields = defaultFields
        }
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        var countsByField: [String: Int] = Dictionary(uniqueKeysWithValues: fields.map { ($0, 0) })
        var issues: [MCPJSONValue] = []

        for track in visible {
            var missing: [String] = []
            for f in fields {
                let isMissing: Bool
                switch f {
                case "album":
                    let a = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                    isMissing = a.isEmpty || a.caseInsensitiveCompare("Unknown Album") == .orderedSame
                case "genre":
                    isMissing = (track.genre?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                case "year":
                    isMissing = (track.year == nil)
                case "track_number":
                    isMissing = (track.trackNumber == nil)
                case "album_artist":
                    isMissing = (track.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                case "lyrics":
                    isMissing = !track.hasLyrics
                case "replay_gain":
                    isMissing = (track.replayGain == nil && track.replayGainAlbum == nil)
                default:
                    isMissing = false
                }
                if isMissing {
                    missing.append(f)
                    countsByField[f, default: 0] += 1
                }
            }
            if !missing.isEmpty {
                issues.append(.object([
                    "track": MCPToolRegistry.trackSummaryJSON(track),
                    "missing_fields": .array(missing.map { .string($0) })
                ]))
            }
        }

        let page = Array(issues.dropFirst(offset).prefix(limit))
        return .object([
            "scope": .string("missing_metadata"),
            "checked_fields": .array(fields.map { .string($0) }),
            "missing_counts_by_field": .object(countsByField.mapValues { .int($0) }),
            "total_tracks_with_issues": .int(issues.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "tracks": .array(page)
        ])
    }

    private static func auditMissingFiles(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let visibleFolders = visibleWatchedFolders(in: libraryVM, policy: policy)
        let startedFolders = visibleFolders.compactMap { wf -> URL? in
            SecurityScopeManager.shared.startAccessing(wf.url) ? wf.url : nil
        }
        defer {
            for url in startedFolders {
                SecurityScopeManager.shared.stopAccessing(url)
            }
        }

        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let fm = FileManager.default
        let missing = visible.filter { track in
            let realURL = ClipManager.realFileURL(from: track.url)
            return !fm.fileExists(atPath: realURL.path)
        }
        let page = Array(missing.dropFirst(offset).prefix(limit))

        return .object([
            "scope": .string("missing_files"),
            "total_missing": .int(missing.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "tracks": .array(page.map { MCPToolRegistry.trackSummaryJSON($0) })
        ])
    }

    static func manageLibrary(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel,
        manager: MCPBridgeManager
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action")
        }
        switch action {
        case "refresh_metadata":
            return try await refreshTrackMetadata(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "rescan":
            return try rescanLibrary(args: args, policy: policy, libraryVM: libraryVM)
        case "restore_snapshot":
            return try await restoreSnapshot(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM, manager: manager)
        case "set_clip_offset":
            return try await setClipOffset(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        case "unblock_tracks":
            return try await unblockTracks(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        default:
            throw MCPError.invalidParams("Unsupported action '\(action)'. Allowed: refresh_metadata, rescan, restore_snapshot, set_clip_offset, unblock_tracks.")
        }
    }

    private static func setClipOffset(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Action 'set_clip_offset' requires 'track_id'.")
        }
        guard let offsetSec = try validateDoubleParam(args["offset_sec"], name: "offset_sec", min: -60.0, max: 60.0) else {
            throw MCPError.invalidParams("Action 'set_clip_offset' requires numeric 'offset_sec' in [-60.0, 60.0].")
        }
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy, includeCUE: true)

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Set Clip Audio Offset",
            summary: "Set clip audio offset for '\(track.title)' to \(offsetSec)s.",
            targetPaths: [track.url.path]
        )

        let previousOffset = ClipManager.shared.audioOffset(for: track)
        if config.autoCaptureRecoverySnapshots {
            let entry = MCPClipOffsetSnapshotEntry(
                trackID: track.id.uuidString,
                smartHash: track.smartHash,
                filePath: track.url.path,
                previousOffset: previousOffset
            )
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .clipSettings,
                summary: "Before setting clip offset on '\(track.title)'",
                targetCount: 1,
                payload: .clipSettings([entry])
            )
        }

        ClipManager.shared.setAudioOffset(offsetSec, for: track)
        let applied = ClipManager.shared.audioOffset(for: track)
        return .object([
            "updated": .bool(true),
            "track_id": .string(track.id.uuidString),
            "previous_offset_sec": .double((previousOffset * 100).rounded() / 100),
            "offset_sec": .double((applied * 100).rounded() / 100)
        ])
    }

    private static func unblockTracks(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        let refs: [String]
        if let arr = args["track_ids"]?.stringArrayValue(), !arr.isEmpty {
            refs = arr
        } else if let single = args["track_id"]?.stringValue, !single.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refs = [single]
        } else {
            throw MCPError.invalidParams("Action 'unblock_tracks' requires 'track_ids' (1-50 items) or 'track_id'.")
        }
        guard refs.count <= 50 else {
            throw MCPError.invalidParams("Maximum 50 tracks can be unblocked in a single call.")
        }

        let resolved = try refs.map { try MCPToolRegistry.resolveVisibleTrack(ref: $0, libraryVM: libraryVM, policy: policy, includeCUE: true) }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Unblock Tracks in Recommendations",
            summary: "Clear temporary block and skip cooldown for \(resolved.count) track(s).",
            details: resolved.prefix(25).map { "\($0.artist) — \($0.title)" },
            targetPaths: resolved.map { $0.url.path }
        )

        if config.autoCaptureRecoverySnapshots {
            let encoder = JSONEncoder()
            var entries: [MCPTrackStatsSnapshotEntry] = []
            let allStats = await TrackStatisticsService.shared.allStatistics()
            for t in resolved {
                let hash = TrackStatisticsService.hash(for: t)
                let json = allStats[hash].flatMap { try? encoder.encode($0) }
                entries.append(MCPTrackStatsSnapshotEntry(trackHash: hash, previousStatsJSON: json))
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .trackStats,
                summary: "Before unblocking \(resolved.count) track(s)",
                targetCount: resolved.count,
                payload: .trackStats(entries)
            )
        }

        for t in resolved {
            await TrackStatisticsService.shared.unblockTrack(track: t)
        }

        return .object([
            "unblocked_count": .int(resolved.count),
            "track_ids": .array(resolved.map { .string($0.id.uuidString) })
        ])
    }

    static func getTracks(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        if let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty {
            guard refs.count <= 50 else {
                throw MCPError.invalidParams("Maximum 50 track_ids can be queried in a single get_tracks call (got \(refs.count)).")
            }
            let favIDs = Set(playerVM.favorites.map(\.id))
            let allStats = await TrackStatisticsService.shared.allStatistics()
            var found: [MCPJSONValue] = []
            var errors: [MCPJSONValue] = []
            for ref in refs {
                do {
                    let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy, includeCUE: true)
                    let stats = allStats[TrackStatisticsService.hash(for: track)]
                    found.append(trackDetailsObject(for: track, favIDs: favIDs, stats: stats, policy: policy))
                } catch let err as MCPError {
                    errors.append(.object([
                        "track_id": .string(ref),
                        "error": .string(err.message)
                    ]))
                }
            }
            return .object([
                "requested_count": .int(refs.count),
                "found_count": .int(found.count),
                "error_count": .int(errors.count),
                "tracks": .array(found),
                "errors": .array(errors)
            ])
        }

        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Provide 'track_id' or 'track_ids' (1-50 items).")
        }
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy, includeCUE: true)
        let favIDs = Set(playerVM.favorites.map(\.id))
        let stats = await TrackStatisticsService.shared.statistics(for: track)
        return trackDetailsObject(for: track, favIDs: favIDs, stats: stats, policy: policy)
    }

    static func getLyrics(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let mode: String
        if let explicit = args["mode"]?.stringValue {
            mode = explicit
        } else if args["track_id"]?.stringValue != nil {
            mode = "track"
        } else if args["query"]?.stringValue != nil {
            mode = "search"
        } else {
            throw MCPError.invalidParams("Provide 'mode' ('track' or 'search'), plus 'track_id' or 'query'.")
        }
        switch mode {
        case "track":
            return try getTrackLyrics(args: args, policy: policy, libraryVM: libraryVM)
        case "search":
            return try searchLyrics(args: args, policy: policy, libraryVM: libraryVM)
        default:
            throw MCPError.invalidParams("Invalid mode '\(mode)'. Allowed: track, search.")
        }
    }

    static func getLibrarySummary(
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) -> MCPJSONValue {
        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let totalDuration = visible.reduce(0.0) { $0 + $1.duration }
        let albumKeys = Set(visible.map { "\($0.album)|\($0.albumArtist ?? $0.artist)" })
        let artists = canonicalArtists(from: visible)
        let genres = canonicalGenres(from: visible)
        let visiblePlaylists = libraryVM.playlists.filter { policy.isPlaylistVisible(name: $0.name) }
        let visibleSmartPlaylists = SmartPlaylistViewModel.shared.playlists.filter { policy.isPlaylistVisible(name: $0.name) }
        let visibleFavs = playerVM.favorites.filter { policy.isTrackVisible($0) }
        let visibleCUECount = libraryVM.cueAlbums.filter { policy.isPathVisible($0.file.path) }.count

        return .object([
            "track_count": .int(visible.count),
            "album_count": .int(albumKeys.count),
            "cue_album_count": .int(visibleCUECount),
            "artist_count": .int(artists.count),
            "genre_count": .int(genres.count),
            "playlist_count": .int(visiblePlaylists.count),
            "smart_playlist_count": .int(visibleSmartPlaylists.count),
            "favorite_count": .int(visibleFavs.count),
            "total_duration_sec": .double(totalDuration.rounded()),
            "total_duration_formatted": .string(LibraryStatistics.formatDuration(totalDuration))
        ])
    }

    static func searchTracks(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artistFilter = args["artist"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let albumFilter = args["album"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let genreFilter = args["genre"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let genreMatch = args["genre_match"]?.stringValue ?? "exact"
        guard genreMatch == "exact" || genreMatch == "contains" else {
            throw MCPError.invalidParams("'genre_match' must be 'exact' or 'contains'.")
        }
        let yearMin = args["year_min"]?.intValue
        let yearMax = args["year_max"]?.intValue
        let minRating = args["min_rating"]?.intValue
        let formatFilter = args["format"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasLyricsFilter = args["has_lyrics"]?.boolValue
        let favoriteOnly = args["favorite_only"]?.boolValue ?? false
        let includeCUE = args["include_cue"]?.boolValue ?? false
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let favoriteIDs = Set(playerVM.favorites.map(\.id))
        var visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let cueTracks: [Track]
        if includeCUE {
            cueTracks = libraryVM.cueAlbums
                .filter { policy.isPathVisible($0.file.path) }
                .flatMap { $0.makeTracks() }
            visible.append(contentsOf: cueTracks)
        } else {
            cueTracks = []
        }

        var candidates: [Track]
        if !query.isEmpty {
            let ftsIDs = MelodicaDatabase.shared.searchTrackIDsFTS(query: query, limit: 400)
            if !ftsIDs.isEmpty {
                let rankMap = Dictionary(uniqueKeysWithValues: ftsIDs.enumerated().map { ($0.element, $0.offset) })
                let ftsMatched = visible
                    .filter { rankMap[$0.id.uuidString] != nil }
                    .sorted { (rankMap[$0.id.uuidString] ?? Int.max) < (rankMap[$1.id.uuidString] ?? Int.max) }
                if !ftsMatched.isEmpty {
                    var combined = ftsMatched
                    if !cueTracks.isEmpty {
                        let existingIDs = Set(combined.map(\.id))
                        let cueHits = substringFilter(cueTracks, query: query).filter { !existingIDs.contains($0.id) }
                        combined.append(contentsOf: cueHits)
                    }
                    candidates = combined
                } else {
                    candidates = substringFilter(visible, query: query)
                }
            } else {
                candidates = substringFilter(visible, query: query)
            }
        } else {
            candidates = visible
        }

        let filtered = candidates.filter { track in
            if let artistFilter, !artistFilter.isEmpty,
               !track.artist.lowercased().contains(artistFilter),
               !(track.albumArtist?.lowercased().contains(artistFilter) ?? false) {
                return false
            }
            if let albumFilter, !albumFilter.isEmpty,
               !track.album.lowercased().contains(albumFilter) {
                return false
            }
            if let genreFilter, !genreFilter.isEmpty {
                if genreMatch == "contains" {
                    if !(track.genre?.lowercased().contains(genreFilter) ?? false) {
                        return false
                    }
                } else {
                    let tokens = splitTokens(track.genre).map { $0.lowercased() }
                    if !tokens.contains(genreFilter) {
                        return false
                    }
                }
            }
            if let yearMin, (track.year ?? Int.min) < yearMin {
                return false
            }
            if let yearMax, (track.year ?? Int.max) > yearMax {
                return false
            }
            if let minRating, track.starRating < minRating {
                return false
            }
            if let formatFilter, !formatFilter.isEmpty,
               track.url.pathExtension.lowercased() != formatFilter {
                return false
            }
            if let hasLyricsFilter, track.hasLyrics != hasLyricsFilter {
                return false
            }
            if favoriteOnly, !favoriteIDs.contains(track.id) {
                return false
            }
            return true
        }

        let slice = Array(filtered.dropFirst(offset).prefix(limit))
        return .object([
            "total_matches": .int(filtered.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "tracks": .array(slice.map { MCPToolRegistry.trackSummaryJSON($0, favoriteIDs: favoriteIDs) })
        ])
    }

    static func listAlbums(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 60, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        struct AlbumAcc {
            let album: String
            let artist: String
            var years: Set<Int>
            var trackCount: Int
            var duration: Double
        }

        var map: [String: AlbumAcc] = [:]
        for track in MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy) {
            let displayArtist = track.albumArtist ?? track.artist
            let key = "\(track.album)|\(displayArtist)"
            if var acc = map[key] {
                acc.trackCount += 1
                acc.duration += track.duration
                if let y = track.year { acc.years.insert(y) }
                map[key] = acc
            } else {
                map[key] = AlbumAcc(
                    album: track.album,
                    artist: displayArtist,
                    years: track.year.map { [$0] } ?? [],
                    trackCount: 1,
                    duration: track.duration
                )
            }
        }

        var albums = Array(map.values).sorted {
            $0.album.localizedCaseInsensitiveCompare($1.album) == .orderedAscending
        }
        if !query.isEmpty {
            albums = albums.filter {
                $0.album.lowercased().contains(query) || $0.artist.lowercased().contains(query)
            }
        }

        let page = Array(albums.dropFirst(offset).prefix(limit))
        return .object([
            "total_albums": .int(albums.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "albums": .array(page.map { item in
                var obj: [String: MCPJSONValue] = [
                    "album": .string(item.album),
                    "artist": .string(item.artist),
                    "track_count": .int(item.trackCount),
                    "duration_sec": .double(item.duration.rounded())
                ]
                if let y = item.years.sorted().first {
                    obj["year"] = .int(y)
                }
                return .object(obj)
            })
        ])
    }

    static func listArtists(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 60, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        var artists = canonicalArtists(from: MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy))
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if !query.isEmpty {
            artists = artists.filter { $0.name.lowercased().contains(query) }
        }

        let page = Array(artists.dropFirst(offset).prefix(limit))
        return .object([
            "total_artists": .int(artists.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "note": .string("Multi-artist tracks (e.g. 'Artist A, Artist B') are counted under each artist token, so the sum of track_count across artists can exceed total_tracks."),
            "artists": .array(page.map {
                .object([
                    "artist": .string($0.name),
                    "track_count": .int($0.tracks),
                    "duration_sec": .double($0.duration.rounded())
                ])
            })
        ])
    }

    static func listGenres(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 80, min: 1, max: 200)
        let offset = try validateOffset(args["offset"])

        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let uniqueTracksWithGenre = visibleTracks.reduce(0) { acc, track in
            splitTokens(track.genre).isEmpty ? acc : acc + 1
        }
        var genres = canonicalGenres(from: visibleTracks)
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if !query.isEmpty {
            genres = genres.filter { $0.name.lowercased().contains(query) }
        }

        let page = Array(genres.dropFirst(offset).prefix(limit))
        return .object([
            "total_genres": .int(genres.count),
            "unique_tracks_with_genre": .int(uniqueTracksWithGenre),
            "offset": .int(offset),
            "limit": .int(limit),
            "note": .string("Multi-genre tracks (e.g. 'Pop/Rock') are counted under each genre token, so the sum of track_count across genres can exceed unique_tracks_with_genre / total_tracks."),
            "genres": .array(page.map {
                .object([
                    "genre": .string($0.name),
                    "track_count": .int($0.count)
                ])
            })
        ])
    }

    static func trackDetailsObject(
        for track: Track,
        favIDs: Set<UUID>,
        stats: TrackStatistics?,
        policy: MCPSecurityPolicy
    ) -> MCPJSONValue {
        var dict: [String: MCPJSONValue] = [
            "id": .string(track.id.uuidString),
            "file_name": .string(track.fileName),
            "file_path": .string(track.url.path),
            "title": .string(track.title),
            "artist": .string(track.artist),
            "album": .string(track.album),
            "duration_sec": .double((track.duration * 100).rounded() / 100),
            "format": .string(track.url.pathExtension.lowercased()),
            "rating_stars": .int(track.starRating),
            "is_favorite": .bool(favIDs.contains(track.id)),
            "has_lyrics": .bool(track.hasLyrics),
            "is_cue": .bool(track.cueStartTime != nil),
            "metadata_only_scope": .bool(policy.isTrackMetadataOnly(track))
        ]
        if let aa = track.albumArtist, !aa.isEmpty { dict["album_artist"] = .string(aa) }
        if let y = track.year { dict["year"] = .int(y) }
        if let tn = track.trackNumber { dict["track_number"] = .int(tn) }
        if let g = track.genre, !g.isEmpty { dict["genre"] = .string(g) }
        if let rg = track.replayGain { dict["replay_gain_db"] = .double(Double(rg)) }
        if let rgPeak = track.replayGainPeak { dict["replay_gain_peak"] = .double(Double(rgPeak)) }
        if let rgAlb = track.replayGainAlbum { dict["replay_gain_album_db"] = .double(Double(rgAlb)) }
        if let rgAlbPeak = track.replayGainAlbumPeak { dict["replay_gain_album_peak"] = .double(Double(rgAlbPeak)) }
        if let hash = track.smartHash { dict["smart_hash"] = .string(hash) }
        if let lrc = track.lyricsURL { dict["lyrics_file_path"] = .string(lrc.path) }

        if let size = (try? FileManager.default.attributesOfItem(atPath: ClipManager.realFileURL(from: track.url).path)[.size] as? UInt64) {
            dict["file_size_bytes"] = .int(Int(size))
        }

        if !policy.isTrackMetadataOnly(track),
           let clipURL = ClipManager.findClip(for: track.url, title: track.title),
           policy.isPathVisible(clipURL.path) {
            dict["clip_path"] = .string(clipURL.path)
            dict["clip_audio_offset_sec"] = .double((ClipManager.shared.audioOffset(for: track) * 100).rounded() / 100)
        } else {
            let savedOffset = ClipManager.shared.audioOffset(for: track)
            if abs(savedOffset) >= 0.001 {
                dict["clip_audio_offset_sec"] = .double((savedOffset * 100).rounded() / 100)
            }
        }

        if let stats {
            var statsObj: [String: MCPJSONValue] = [
                "play_count": .int(stats.playCount),
                "skip_count": .int(stats.skipCount),
                "total_time_listened_sec": .double(stats.totalTimeListened.rounded())
            ]
            if let lastPlayed = stats.lastPlayedDate {
                statsObj["last_played_iso"] = .string(lastPlayed.ISO8601Format())
            }
            if let reason = stats.blockReason {
                statsObj["cooldown_or_block_reason"] = .string(reason)
            }
            if let blockedUntil = stats.blockedUntil {
                statsObj["blocked_until_iso"] = .string(blockedUntil.ISO8601Format())
            }
            dict["statistics"] = .object(statsObj)
        }

        return .object(dict)
    }

    static func getTrackDetails(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: track_id")
        }
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
        let favIDs = Set(playerVM.favorites.map(\.id))
        let stats = await TrackStatisticsService.shared.statistics(for: track)
        return trackDetailsObject(for: track, favIDs: favIDs, stats: stats, policy: policy)
    }

    static func getTracksDetails(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty string array argument: track_ids")
        }
        guard refs.count <= 50 else {
            throw MCPError.invalidParams("Maximum 50 track_ids can be queried in a single get_tracks_details call (got \(refs.count)).")
        }

        let favIDs = Set(playerVM.favorites.map(\.id))
        let allStats = await TrackStatisticsService.shared.allStatistics()
        var found: [MCPJSONValue] = []
        var errors: [MCPJSONValue] = []

        for ref in refs {
            do {
                let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
                let stats = allStats[TrackStatisticsService.hash(for: track)]
                found.append(trackDetailsObject(for: track, favIDs: favIDs, stats: stats, policy: policy))
            } catch let err as MCPError {
                errors.append(.object([
                    "track_id": .string(ref),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(refs.count),
            "found_count": .int(found.count),
            "error_count": .int(errors.count),
            "tracks": .array(found),
            "errors": .array(errors)
        ])
    }

    static func getListeningStats(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        let topLimit = try validateIntParam(args["top_limit"], name: "top_limit", defaultValue: 15, min: 1, max: 50)
        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let libStats = LibraryStatisticsService.shared.calculate(from: visible)
        let allTrackStats = await TrackStatisticsService.shared.allStatistics()

        let artists = canonicalArtists(from: visible)
            .sorted { $0.tracks != $1.tracks ? $0.tracks > $1.tracks : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let genres = canonicalGenres(from: visible)
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var playedTracks: [(track: Track, stats: TrackStatistics)] = []
        var blockedTracks: [MCPJSONValue] = []
        let now = Date()
        for track in visible {
            let key = TrackStatisticsService.hash(for: track)
            if let st = allTrackStats[key] {
                if st.playCount > 0 || st.skipCount > 0 {
                    playedTracks.append((track, st))
                }
                let hasFutureBlock = (st.blockedUntil.map { $0 > now } ?? false)
                if st.blockReason != nil || hasFutureBlock {
                    var bObj: [String: MCPJSONValue] = [
                        "track_id": .string(track.id.uuidString),
                        "title": .string(track.title),
                        "artist": .string(track.artist),
                        "play_count": .int(st.playCount),
                        "skip_count": .int(st.skipCount)
                    ]
                    if let reason = st.blockReason { bObj["reason"] = .string(reason) }
                    if let until = st.blockedUntil { bObj["blocked_until_iso"] = .string(until.ISO8601Format()) }
                    blockedTracks.append(.object(bObj))
                }
            }
        }

        let topPlayed = playedTracks
            .sorted { $0.stats.playCount > $1.stats.playCount }
            .prefix(topLimit)
            .map { pair -> MCPJSONValue in
                .object([
                    "track_id": .string(pair.track.id.uuidString),
                    "title": .string(pair.track.title),
                    "artist": .string(pair.track.artist),
                    "album": .string(pair.track.album),
                    "play_count": .int(pair.stats.playCount),
                    "skip_count": .int(pair.stats.skipCount),
                    "time_listened_sec": .double(pair.stats.totalTimeListened.rounded())
                ])
            }

        let formatCountsObj = Dictionary(uniqueKeysWithValues: libStats.formatCounts.map { ($0.key, MCPJSONValue.int($0.value)) })

        return .object([
            "total_tracks": .int(libStats.totalTracks),
            "counting_semantics": .string("Artists and genres are split on '/,&;' and case-normalized; multi-artist and multi-genre tracks are counted under each token, so token sums may exceed total_tracks."),
            "total_duration_formatted": .string(libStats.formattedTotalDuration),
            "total_file_size_formatted": .string(libStats.formattedFileSize),
            "album_count": .int(libStats.albumCount),
            "artist_count": .int(artists.count),
            "genre_count": .int(genres.count),
            "replay_gain_tracks": .int(libStats.replayGainTracks),
            "lyrics_tracks": .int(libStats.lyricsTracks),
            "formats": .object(formatCountsObj),
            "top_artists": .array(artists.prefix(topLimit).map {
                .object(["name": .string($0.name), "tracks": .int($0.tracks), "duration_sec": .double($0.duration.rounded())])
            }),
            "top_albums": .array(libStats.topAlbums.prefix(topLimit).map {
                .object(["name": .string($0.name), "tracks": .int($0.count), "duration_sec": .double($0.duration.rounded())])
            }),
            "top_genres": .array(genres.prefix(topLimit).map {
                .object(["name": .string($0.name), "tracks": .int($0.count), "duration_sec": .double($0.duration.rounded())])
            }),
            "top_played_tracks": .array(Array(topPlayed)),
            "blocked_tracks": .array(blockedTracks)
        ])
    }

    static func getRecommendations(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        let mixedLimit = try validateIntParam(args["mixed_limit"], name: "mixed_limit", defaultValue: 20, min: 1, max: 60)
        let sectionLimit = try validateIntParam(args["section_limit"], name: "section_limit", defaultValue: 10, min: 1, max: 30)
        let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let favIDs = Set(playerVM.favorites.map(\.id))

        let rec = await RecommendationService.shared.buildAll(
            from: visible,
            favoriteTrackIDs: favIDs,
            sectionLimit: sectionLimit,
            mixedLimit: mixedLimit
        )

        func encodeItem(_ item: RecommendationItem) -> MCPJSONValue {
            .object([
                "track": MCPToolRegistry.trackSummaryJSON(item.track, favoriteIDs: favIDs),
                "category": .string(item.type.rawValue),
                "score": .double((item.score * 100).rounded() / 100),
                "reason": .string(item.reason)
            ])
        }

        return .object([
            "mixed": .array(rec.mixed.map(encodeItem)),
            "sections": .array(rec.sections.map { section in
                .object([
                    "type": .string(section.type.rawValue),
                    "title": .string(section.title),
                    "items": .array(section.items.map(encodeItem))
                ])
            })
        ])
    }

    // MARK: - Group 4: Lyrics

    static func getTrackLyrics(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: track_id")
        }
        let includeTimestamps = args["include_timestamps"]?.boolValue ?? true
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)

        guard !policy.isTrackMetadataOnly(track) else {
            throw MCPError.permissionDenied("Track is in a Metadata-Only folder; reading lyrics is restricted.")
        }

        guard let result = extractLyricsText(for: track, includeTimestamps: includeTimestamps, watchedFolders: libraryVM.watchedFolders) else {
            return .object([
                "track_id": .string(track.id.uuidString),
                "has_lyrics": .bool(false),
                "lyrics": .string("")
            ])
        }

        var response: [String: MCPJSONValue] = [
            "track_id": .string(track.id.uuidString),
            "title": .string(track.title),
            "artist": .string(track.artist),
            "has_lyrics": .bool(true),
            "source": .string(result.source),
            "format": .string(result.format),
            "lyrics": .string(result.text)
        ]
        if let lrcPath = result.lrcPath {
            response["lrc_path"] = .string(lrcPath)
        }
        return .object(response)
    }

    static func searchLyrics(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        guard let rawQuery = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuery.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty argument: query")
        }
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 20, min: 1, max: 50)
        let lowerQuery = rawQuery.lowercased()

        var matches: [MCPJSONValue] = []
        for track in MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy) {
            guard track.hasLyrics, !policy.isTrackMetadataOnly(track) else { continue }
            guard let fullText = extractLyricsText(for: track, includeTimestamps: false, watchedFolders: libraryVM.watchedFolders)?.text else { continue }
            let lines = fullText.components(separatedBy: .newlines)
            let hitLines = lines.filter { $0.lowercased().contains(lowerQuery) }
            if !hitLines.isEmpty {
                matches.append(.object([
                    "track_id": .string(track.id.uuidString),
                    "title": .string(track.title),
                    "artist": .string(track.artist),
                    "album": .string(track.album),
                    "matched_lines": .array(hitLines.prefix(5).map { .string(String($0.prefix(180))) })
                ]))
                if matches.count >= limit { break }
            }
        }

        return .object([
            "query": .string(rawQuery),
            "match_count": .int(matches.count),
            "matches": .array(matches)
        ])
    }

    static func updateTrackLyrics(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: track_id")
        }
        guard let lyricsArg = args["lyrics"] else {
            throw MCPError.invalidParams("Missing required argument: lyrics (LRC/text string, or null to delete sidecar .lrc file).")
        }

        let newContent: String?
        switch lyricsArg {
        case .null:
            newContent = nil
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            newContent = trimmed.isEmpty ? nil : text
        default:
            throw MCPError.invalidParams("'lyrics' must be a string or null.")
        }

        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
        guard track.cueStartTime == nil else {
            throw MCPError.invalidParams("Cannot write sidecar .lrc lyrics for virtual CUE track '\(track.title)'.")
        }

        let lrcURL = track.url.deletingPathExtension().appendingPathExtension("lrc")
        guard policy.canWriteToPath(track.url.path), policy.canWriteToPath(lrcURL.path) else {
            throw MCPError.permissionDenied("Track or sidecar .lrc path '\(lrcURL.path)' is not writable under current Privacy & Path Scope rules.")
        }

        let actionLabel = newContent == nil ? "Delete Sidecar .lrc Lyrics File" : "Write Sidecar .lrc Lyrics File"
        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: actionLabel,
            summary: newContent == nil
                ? "Delete '\(lrcURL.lastPathComponent)' for '\(track.title)'."
                : "Write \(newContent?.count ?? 0) characters to '\(lrcURL.lastPathComponent)' for '\(track.title)'.",
            details: [lrcURL.path],
            targetPaths: [track.url.path, lrcURL.path]
        )

        let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
        let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedTrack = SecurityScopeManager.shared.startAccessing(track.url)
        let startedLRC = SecurityScopeManager.shared.startAccessing(lrcURL)
        defer {
            if startedLRC { SecurityScopeManager.shared.stopAccessing(lrcURL) }
            if startedTrack { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
        }

        let existedBefore = FileManager.default.fileExists(atPath: lrcURL.path)
        let previousRawData = existedBefore ? (try? Data(contentsOf: lrcURL)) : nil
        let previousContent = existedBefore ? (previousRawData.flatMap { String(data: $0, encoding: .utf8) } ?? LyricsParser.readLyricsString(from: lrcURL)) : nil

        if config.autoCaptureRecoverySnapshots {
            let entry = MCPLyricsSnapshotEntry(
                trackID: track.id.uuidString,
                filePath: track.url.path,
                lrcPath: lrcURL.path,
                existedBefore: existedBefore,
                previousContent: previousContent,
                previousRawData: previousRawData
            )
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .lyrics,
                summary: "Before updating lyrics for '\(track.title)'",
                targetCount: 1,
                payload: .lyrics([entry])
            )
        }

        if let textToWrite = newContent {
            try textToWrite.write(to: lrcURL, atomically: true, encoding: .utf8)
            libraryVM.applyTrackLyricsURL(lrcURL, for: track, playerVM: playerVM)
            let lineCount = textToWrite.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
            return .object([
                "updated": .bool(true),
                "cleared": .bool(false),
                "track_id": .string(track.id.uuidString),
                "lrc_path": .string(lrcURL.path),
                "has_lyrics": .bool(true),
                "line_count": .int(lineCount)
            ])
        } else {
            if existedBefore {
                try FileManager.default.removeItem(at: lrcURL)
            }
            libraryVM.applyTrackLyricsURL(nil, for: track, playerVM: playerVM)
            let stillHasEmbedded = !(track.unsyncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            return .object([
                "updated": .bool(true),
                "cleared": .bool(true),
                "track_id": .string(track.id.uuidString),
                "lrc_path": .string(lrcURL.path),
                "has_lyrics": .bool(stillHasEmbedded),
                "line_count": .int(0)
            ])
        }
    }

    // MARK: - Bridge Capabilities, Watched Folders, Refresh & Recovery

    static func getBridgeCapabilities(
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) -> MCPJSONValue {
        let visibleFolders = visibleWatchedFolders(in: libraryVM, policy: policy)
        let folderObjects: [MCPJSONValue] = visibleFolders.map { wf in
            let path = wf.url.path
            let canReadExternal = policy.isPathReadableForExternalFile(path)
            let canWrite = policy.canWriteToPath(path)
            let isMetaOnly = policy.isPathMetadataOnly(path)
            return .object([
                "path": .string(path),
                "name": .string(wf.url.lastPathComponent),
                "can_read_files": .bool(canReadExternal),
                "can_write_files": .bool(canWrite),
                "is_metadata_only": .bool(isMetaOnly)
            ])
        }
        let writablePaths = visibleFolders
            .map { $0.url.path }
            .filter { policy.canWriteToPath($0) }

        let hasWriteAllowlist = !config.privacy.allowedWriteFolders.isEmpty || !config.privacy.allowedWriteFiles.isEmpty

        return .object([
            "permission_mode": .string(config.permissionMode.rawValue),
            "permissions": .object([
                "is_read_only": .bool(config.permissionMode == .readOnly),
                "allow_playlist_deletion": .bool(config.allowPlaylistDeletion),
                "allow_tag_disk_writes": .bool(config.allowTagDiskWrites),
                "allow_m3u_export": .bool(config.allowM3UExport),
                "allow_ui_and_settings_control": .bool(config.allowUIAndSettingsControl),
                "auto_capture_recovery_snapshots": .bool(config.autoCaptureRecoverySnapshots)
            ]),
            "enabled_tool_groups": .array(config.enabledToolGroups.map(\.rawValue).sorted().map { .string($0) }),
            "confirm_categories": .array(config.privacy.confirmCategories.map(\.rawValue).sorted().map { .string($0) }),
            "respect_hidden_watched_folders": .bool(config.privacy.respectHiddenWatchedFolders),
            "has_write_allowlist": .bool(hasWriteAllowlist),
            "authorized_folders": .array(folderObjects),
            "writable_folders": .array(writablePaths.map { .string($0) }),
            "limits": .object([
                "search_max_limit": .int(200),
                "list_max_limit": .int(200),
                "get_tracks_max": .int(50),
                "get_covers_info_max": .int(50),
                "read_file_tags_max": .int(25),
                "update_file_tags_max": .int(25),
                "set_covers_max": .int(25),
                "add_group_covers_max": .int(25),
                "set_rating_max": .int(25),
                "analyze_quality_max": .int(10),
                "scan_replaygain_max": .int(25),
                "set_replaygain_max": .int(25),
                "get_cover_max_dimension": .int(2048),
                "set_cover_max_dimension": .int(4096)
            ]),
            "resources": .array(MCPToolRegistry.allResources.map { .string($0.uri) }),
            "prompts": .array(MCPToolRegistry.allPrompts.map { .string($0.name) })
        ])
    }

    static func listWatchedFolders(
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) -> MCPJSONValue {
        let visible = visibleWatchedFolders(in: libraryVM, policy: policy)
        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)

        let foldersJSON = visible.map { wf -> MCPJSONValue in
            let path = wf.url.path
            let prefix = path.hasSuffix("/") ? path : path + "/"
            let count = visibleTracks.reduce(0) { acc, track in
                (track.url.path == path || track.url.path.hasPrefix(prefix)) ? acc + 1 : acc
            }
            let watchMode = libraryVM.watchModes[path]?.rawValue ?? FolderWatchMode.auto.rawValue
            return .object([
                "path": .string(path),
                "name": .string(wf.url.lastPathComponent),
                "watch_mode": .string(watchMode),
                "track_count": .int(count),
                "can_read_files": .bool(policy.isPathReadableForExternalFile(path)),
                "writable": .bool(policy.canWriteToPath(path)),
                "metadata_only": .bool(policy.isPathMetadataOnly(path))
            ])
        }

        return .object([
            "count": .int(foldersJSON.count),
            "folders": .array(foldersJSON)
        ])
    }

    private static func visibleWatchedFolders(
        in libraryVM: LibraryViewModel,
        policy: MCPSecurityPolicy
    ) -> [(url: URL, isVisible: Bool)] {
        libraryVM.watchedFolders.filter { wf in
            if policy.config.privacy.respectHiddenWatchedFolders && !wf.isVisible {
                return false
            }
            return policy.isPathVisible(wf.url.path)
        }
    }

    static func refreshTrackMetadata(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        let refs: [String]
        if let arr = args["track_ids"]?.stringArrayValue(), !arr.isEmpty {
            refs = arr
        } else if let single = args["track_id"]?.stringValue, !single.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refs = [single]
        } else {
            throw MCPError.invalidParams("Provide 'track_ids' (1-50 items) or 'track_id'.")
        }
        guard refs.count <= 50 else {
            throw MCPError.invalidParams("Maximum 50 tracks can be refreshed in a single call.")
        }

        let favIDs = Set(playerVM.favorites.map(\.id))
        var refreshed: [MCPJSONValue] = []
        var errors: [MCPJSONValue] = []

        for ref in refs {
            do {
                let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
                guard track.cueStartTime == nil else {
                    throw MCPError.invalidParams("Virtual CUE track '\(track.title)' cannot be individually refreshed from audio headers.")
                }
                guard let updated = await libraryVM.refreshTrackMetadata(for: track, playerVM: playerVM) else {
                    throw MCPError.executionFailed("Could not read metadata from '\(track.fileName)'.")
                }
                refreshed.append(MCPToolRegistry.trackSummaryJSON(updated, favoriteIDs: favIDs))
            } catch let err as MCPError {
                errors.append(.object([
                    "track_id": .string(ref),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(refs.count),
            "refreshed_count": .int(refreshed.count),
            "error_count": .int(errors.count),
            "tracks": .array(refreshed),
            "errors": .array(errors)
        ])
    }

    static func rescanLibrary(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let mode = args["mode"]?.stringValue ?? "incremental"
        guard mode == "incremental" || mode == "full" else {
            throw MCPError.invalidParams("Invalid mode '\(mode)'. Allowed: 'incremental', 'full'.")
        }
        let visibleFolders = visibleWatchedFolders(in: libraryVM, policy: policy)
        guard !visibleFolders.isEmpty else {
            throw MCPError.invalidParams("No visible watched folders are configured to scan.")
        }

        if mode == "full" {
            libraryVM.rescanAllFolders()
        } else {
            libraryVM.triggerIncrementalRescan(folderURLs: visibleFolders.map(\.url))
        }

        return .object([
            "started": .bool(true),
            "mode": .string(mode),
            "folder_count": .int(visibleFolders.count),
            "is_scanning": .bool(libraryVM.isScanning || libraryVM.isRestoring || libraryVM.isEnriching)
        ])
    }

    static func listRecoverySnapshots(args: [String: MCPJSONValue]) throws -> MCPJSONValue {
        let limit = try validateIntParam(args["limit"], name: "limit", defaultValue: 20, min: 1, max: 100)
        let offset = try validateOffset(args["offset"])
        let includeRestored = args["include_restored"]?.boolValue ?? true

        var snapshots = MCPRecoveryStore.shared.loadSnapshots()
        if let rawKind = args["kind"]?.stringValue, !rawKind.isEmpty {
            guard let kindFilter = MCPSnapshotKind(rawValue: rawKind) else {
                throw MCPError.invalidParams("Invalid snapshot kind '\(rawKind)'.")
            }
            snapshots = snapshots.filter { $0.kind == kindFilter }
        }
        if !includeRestored {
            snapshots = snapshots.filter { !$0.isRestored }
        }

        let page = Array(snapshots.dropFirst(offset).prefix(limit))
        return .object([
            "total_snapshots": .int(snapshots.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "snapshots": .array(page.map { snap in
                var obj: [String: MCPJSONValue] = [
                    "snapshot_id": .string(snap.id),
                    "created_at_iso": .string(snap.createdAt.ISO8601Format()),
                    "tool_name": .string(snap.toolName),
                    "kind": .string(snap.kind.rawValue),
                    "summary": .string(snap.summary),
                    "target_count": .int(snap.targetCount),
                    "is_restored": .bool(snap.isRestored)
                ]
                if let restoredAt = snap.restoredAt {
                    obj["restored_at_iso"] = .string(restoredAt.ISO8601Format())
                }
                return .object(obj)
            })
        ])
    }

    static func restoreSnapshot(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel,
        manager: MCPBridgeManager
    ) async throws -> MCPJSONValue {
        guard let snapID = args["snapshot_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !snapID.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: snapshot_id")
        }

        guard let snapshot = MCPRecoveryStore.shared.loadSnapshots().first(where: { $0.id == snapID }) else {
            throw MCPError.invalidParams("Recovery snapshot '\(snapID)' not found.")
        }

        var targetPaths: [String] = []
        var targetPlaylists: [String] = []
        var requiresDiskWritePerm = false

        switch snapshot.payload {
        case .playlists(let entries):
            targetPlaylists = entries.map(\.name)
            for name in targetPlaylists where !policy.isPlaylistVisible(name: name) {
                throw MCPError.permissionDenied("Snapshot includes playlist '\(name)' blocked by privacy rules.")
            }
        case .smartPlaylistsJSON(let jsonData):
            if let decoded = try? JSONDecoder().decode([SmartPlaylist].self, from: jsonData) {
                targetPlaylists = decoded.map(\.name)
            }
        case .favorites(let entries):
            targetPaths = entries.compactMap { MCPRecoveryStore.resolveTrack(key: $0.trackKey, in: libraryVM.tracks)?.url.path }
        case .ratings(let entries):
            targetPaths = entries.map(\.filePath)
            for path in targetPaths where !policy.isPathVisible(path) {
                throw MCPError.permissionDenied("Snapshot includes track '\(path)' hidden by privacy rules.")
            }
        case .trackTags(let entries):
            requiresDiskWritePerm = true
            targetPaths = entries.map(\.filePath)
            for path in targetPaths where !policy.canWriteToPath(path) {
                throw MCPError.permissionDenied("Snapshot includes file '\(path)' that is not writable under current Privacy & Path Scope rules.")
            }
        case .lyrics(let entries):
            requiresDiskWritePerm = true
            targetPaths = entries.map(\.lrcPath)
            for entry in entries {
                guard policy.canWriteToPath(entry.filePath), policy.canWriteToPath(entry.lrcPath) else {
                    throw MCPError.permissionDenied("Snapshot includes lyrics path '\(entry.lrcPath)' outside writable scope.")
                }
            }
        case .replayGain(let entries):
            targetPaths = entries.map(\.filePath)
            for path in targetPaths where !policy.isPathVisible(path) {
                throw MCPError.permissionDenied("Snapshot includes track '\(path)' hidden by privacy rules.")
            }
        case .covers(let entries):
            for entry in entries {
                if let p = entry.trackFilePath {
                    targetPaths.append(p)
                }
                if entry.storage == "file" {
                    requiresDiskWritePerm = true
                    guard let p = entry.trackFilePath, policy.canWriteToPath(p) else {
                        throw MCPError.permissionDenied("Snapshot includes file cover outside writable scope.")
                    }
                } else if entry.targetType == "playlist" || entry.targetType == "smart_playlist" {
                    targetPlaylists.append(entry.targetID)
                }
            }
        case .coverGroups:
            break
        case .audioDSP:
            break
        case .uiState:
            guard config.allowUIAndSettingsControl else {
                throw MCPError.permissionDenied("Restoring a UI state snapshot requires enabling 'Allow controlling App UI & Settings' in MCP Bridge Permissions.")
            }
        case .clipSettings(let entries):
            targetPaths = entries.map(\.filePath)
            for path in targetPaths where !policy.isPathVisible(path) {
                throw MCPError.permissionDenied("Snapshot includes clip setting for track '\(path)' hidden by privacy rules.")
            }
        case .trackStats:
            break
        }

        if requiresDiskWritePerm {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Restoring this snapshot modifies files on disk and requires enabling 'Allow Tag Disk Writes' in MCP Bridge Permissions.")
            }
            var reasons: [String] = []
            if policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            reasons.append(contentsOf: policy.confirmationReasons(for: def, targetPaths: targetPaths, targetPlaylists: targetPlaylists))
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Restore AI Recovery Snapshot (Disk Write)",
                    summary: "Restore '\(snapshot.summary)' (\(snapshot.kind.rawValue)).",
                    details: Array(targetPaths.prefix(8)),
                    reasons: uniqueReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Restore AI Recovery Snapshot",
                summary: "Restore '\(snapshot.summary)' (\(snapshot.kind.rawValue)).",
                targetPaths: targetPaths,
                targetPlaylists: targetPlaylists
            )
        }

        try await MCPRecoveryStore.shared.restore(
            snapshot: snapshot,
            libraryVM: libraryVM,
            playerVM: playerVM
        )
        manager.refreshHistory()

        return .object([
            "restored": .bool(true),
            "snapshot_id": .string(snapshot.id),
            "kind": .string(snapshot.kind.rawValue),
            "tool_name": .string(snapshot.toolName),
            "summary": .string(snapshot.summary)
        ])
    }

    // MARK: - Private Helpers

    private static func substringFilter(_ tracks: [Track], query: String) -> [Track] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        return tracks.filter { track in
            let haystack = "\(track.title) \(track.artist) \(track.album) \(track.genre ?? "")".lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    private struct ExtractedLyrics {
        let text: String
        let source: String
        let format: String
        let lrcPath: String?
    }

    private static func extractLyricsText(
        for track: Track,
        includeTimestamps: Bool,
        watchedFolders: [(url: URL, isVisible: Bool)]
    ) -> ExtractedLyrics? {
        if let lrcURL = track.lyricsURL ?? LyricsParser.findLyrics(for: track.url) {
            let folderURL = watchedFolders.first(where: { lrcURL.path.hasPrefix($0.url.path) })?.url
            let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
            let startedFile = SecurityScopeManager.shared.startAccessing(lrcURL)
            defer {
                if startedFile { SecurityScopeManager.shared.stopAccessing(lrcURL) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
            }

            if includeTimestamps {
                if let rawUTF8 = try? String(contentsOf: lrcURL, encoding: .utf8), !rawUTF8.isEmpty {
                    return ExtractedLyrics(text: rawUTF8, source: "lrc_file", format: "raw_lrc", lrcPath: lrcURL.path)
                }
                if let fallback = LyricsParser.readLyricsString(from: lrcURL), !fallback.isEmpty {
                    return ExtractedLyrics(text: fallback, source: "lrc_file", format: "raw_lrc", lrcPath: lrcURL.path)
                }
            } else {
                let parsed = LyricsParser.parseLinesOnly(lrcURL).filter { !$0.text.isEmpty }
                if !parsed.isEmpty {
                    let plain = parsed.map(\.text).joined(separator: "\n")
                    return ExtractedLyrics(text: plain, source: "lrc_file", format: "plain_text", lrcPath: lrcURL.path)
                }
                if let raw = (try? String(contentsOf: lrcURL, encoding: .utf8)) ?? LyricsParser.readLyricsString(from: lrcURL), !raw.isEmpty {
                    return ExtractedLyrics(text: raw, source: "lrc_file", format: "raw_lrc", lrcPath: lrcURL.path)
                }
            }
        }
        if let unsynced = track.unsyncedLyrics, !unsynced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ExtractedLyrics(text: unsynced, source: "embedded_unsynced", format: "embedded_unsynced", lrcPath: nil)
        }
        return nil
    }
}
#endif
