// MCP,MCPToolHandlers+Playback.swift
// Implementations for Group 3 (Playback, Queue, Favorites, and Ratings) MCP tools.

#if os(macOS)
import Foundation

@MainActor
enum MCPToolHandlersPlayback {

    // MARK: - Playback State & Controls

    static func getPlaybackState(
        args: [String: MCPJSONValue] = [:],
        policy: MCPSecurityPolicy,
        playerVM: PlayerViewModel
    ) -> MCPJSONValue {
        let includeQueue = args["include_queue"]?.boolValue ?? false
        let includeContextUpcoming = args["include_context_upcoming"]?.boolValue ?? false

        let favIDs = Set(playerVM.favorites.map(\.id))
        let upcomingContext = upcomingContextTracks(playerVM: playerVM, policy: policy)
        let queueCount = playerVM.queue.count

        var obj: [String: MCPJSONValue] = [
            "is_playing": .bool(playerVM.isPlaying),
            "position_sec": .double((playerVM.currentTime * 100).rounded() / 100),
            "duration_sec": .double((playerVM.duration * 100).rounded() / 100),
            "volume": .double((Double(playerVM.volume) * 1000).rounded() / 1000),
            "shuffle": .bool(playerVM.shuffleMode),
            "repeat_mode": .string(playerVM.repeatMode.rawValue),
            "queue_count": .int(queueCount),
            "context_upcoming_count": .int(upcomingContext.count),
            "total_upcoming_count": .int(queueCount + upcomingContext.count)
        ]

        if let current = playerVM.currentTrack {
            if policy.isTrackVisible(current) {
                obj["current_track"] = MCPToolRegistry.trackSummaryJSON(current, favoriteIDs: favIDs)
            } else {
                obj["current_track"] = .object(["hidden_by_privacy": .bool(true)])
            }
        }

        if includeQueue {
            let queueItems = playerVM.queue.enumerated().map { idx, item -> MCPJSONValue in
                if policy.isTrackVisible(item.track) {
                    return .object([
                        "index": .int(idx),
                        "queue_item_id": .string(item.id.uuidString),
                        "track": MCPToolRegistry.trackSummaryJSON(item.track)
                    ])
                } else {
                    return .object([
                        "index": .int(idx),
                        "hidden_by_privacy": .bool(true)
                    ])
                }
            }
            obj["queue_items"] = .array(queueItems)
        }

        if includeContextUpcoming {
            let contextItems = upcomingContext.enumerated().map { idx, track -> MCPJSONValue in
                .object([
                    "index": .int(idx),
                    "track": MCPToolRegistry.trackSummaryJSON(track)
                ])
            }
            obj["upcoming_from_context"] = .array(contextItems)
        }

        return .object(obj)
    }

    static func controlPlayback(
        args: [String: MCPJSONValue],
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action")
        }

        var reportedPosition: TimeInterval? = nil
        var previousVolume: Float? = nil
        var reachedEnd = false

        switch action {
        case "play":
            if !playerVM.isPlaying {
                playerVM.togglePlayPause()
            }
        case "pause":
            if playerVM.isPlaying {
                playerVM.togglePlayPause()
            }
        case "toggle":
            playerVM.togglePlayPause()
        case "next":
            let advanced = advanceNext(playerVM: playerVM, preservePaused: !playerVM.isPlaying)
            reachedEnd = !advanced
            reportedPosition = playerVM.currentTrack == nil ? 0 : playerVM.progress.currentTime
        case "previous":
            if playerVM.isPlaying {
                playerVM.playPreviousTrack()
            } else {
                stepPreviousPaused(playerVM: playerVM)
            }
            reportedPosition = playerVM.currentTrack == nil ? 0 : playerVM.progress.currentTime
        case "stop":
            playerVM.stop()
            reportedPosition = 0
        case "seek":
            guard let secondsVal = args["seconds"]?.doubleValue, secondsVal.isFinite, secondsVal >= 0 else {
                throw MCPError.invalidParams("Action 'seek' requires non-negative finite 'seconds'.")
            }
            guard playerVM.currentTrack != nil, playerVM.duration > 0 else {
                throw MCPError.invalidParams("No active track with known duration to seek.")
            }
            // Clamp slightly before EOF so seeking while paused never triggers playback completion / track skip.
            let maxSeek = max(0.0, playerVM.duration - 0.05)
            let clampedSec = min(secondsVal, maxSeek)
            let fraction = clampedSec / playerVM.duration
            playerVM.seek(to: fraction)
            playerVM.progress.currentTime = clampedSec
            reportedPosition = clampedSec
        case "set_volume":
            guard let vol = args["volume"]?.doubleValue, vol.isFinite, vol >= 0.0, vol <= 1.0 else {
                throw MCPError.invalidParams("Action 'set_volume' requires 'volume' between 0.0 and 1.0.")
            }
            playerVM.volume = Float(vol)
        case "volume_up", "volume_down":
            let deltaVal: Double
            if let d = try MCPToolHandlersLibrary.validateDoubleParam(args["delta"], name: "delta", min: 0.001, max: 1.0) {
                deltaVal = d
            } else {
                deltaVal = 0.05
            }
            let prev = playerVM.volume
            previousVolume = prev
            let signedDelta = action == "volume_up" ? Float(deltaVal) : -Float(deltaVal)
            playerVM.volume = max(0.0, min(1.0, prev + signedDelta))
        case "set_shuffle":
            guard let shuffle = args["shuffle"]?.boolValue else {
                throw MCPError.invalidParams("Action 'set_shuffle' requires boolean 'shuffle'.")
            }
            playerVM.shuffleMode = shuffle
            playerVM.service.clearPreload()
            playerVM.saveState()
        case "set_repeat":
            guard let raw = args["repeat"]?.stringValue,
                  let mode = PlayerViewModel.RepeatMode(rawValue: raw) else {
                throw MCPError.invalidParams("Action 'set_repeat' requires 'repeat' in [off, one, all].")
            }
            playerVM.repeatMode = mode
            playerVM.saveState()
        default:
            throw MCPError.invalidParams("Unsupported playback action '\(action)'.")
        }

        let finalPos = reportedPosition ?? playerVM.currentTime
        var response: [String: MCPJSONValue] = [
            "action": .string(action),
            "is_playing": .bool(playerVM.isPlaying),
            "current_track_id": playerVM.currentTrack.map { .string($0.id.uuidString) } ?? .null,
            "position_sec": .double((finalPos * 100).rounded() / 100),
            "volume": .double((Double(playerVM.volume) * 1000).rounded() / 1000),
            "shuffle": .bool(playerVM.shuffleMode),
            "repeat_mode": .string(playerVM.repeatMode.rawValue)
        ]
        if let previousVolume {
            response["previous_volume"] = .double((Double(previousVolume) * 1000).rounded() / 1000)
        }
        if reachedEnd {
            response["reached_end"] = .bool(true)
        }
        return .object(response)
    }

    private static func advanceNext(playerVM: PlayerViewModel, preservePaused: Bool) -> Bool {
        if !playerVM.queue.isEmpty, let queued = playerVM.playNextInQueue() {
            playerVM.activeContextID = "queue"
            if preservePaused {
                playerVM.playPaused(queued, at: 0)
                playerVM.isPlaying = false
            } else {
                playerVM.play(queued) { [weak playerVM] in
                    playerVM?.playNextTrack()
                }
            }
            return true
        }
        if let current = playerVM.currentTrack, !playerVM.playerTracks.isEmpty {
            if playerVM.shuffleMode {
                let other = playerVM.playerTracks.filter { $0.id != current.id }
                if let random = other.randomElement() {
                    playerVM.activeContextID = playerVM.activeQueueContextID
                    if preservePaused {
                        playerVM.playPaused(random, at: 0)
                        playerVM.isPlaying = false
                    } else {
                        playerVM.play(random) { [weak playerVM] in
                            playerVM?.playNextTrack()
                        }
                    }
                    return true
                }
            } else if let idx = playerVM.playerTracks.firstIndex(where: { $0.id == current.id || $0.url == current.url }) {
                if idx + 1 < playerVM.playerTracks.count {
                    let next = playerVM.playerTracks[idx + 1]
                    playerVM.activeContextID = playerVM.activeQueueContextID
                    if preservePaused {
                        playerVM.playPaused(next, at: 0)
                        playerVM.isPlaying = false
                    } else {
                        playerVM.play(next) { [weak playerVM] in
                            playerVM?.playNextTrack()
                        }
                    }
                    return true
                } else if playerVM.repeatMode == .all, let first = playerVM.playerTracks.first {
                    playerVM.activeContextID = playerVM.activeQueueContextID
                    if preservePaused {
                        playerVM.playPaused(first, at: 0)
                        playerVM.isPlaying = false
                    } else {
                        playerVM.play(first) { [weak playerVM] in
                            playerVM?.playNextTrack()
                        }
                    }
                    return true
                }
            }
        }
        if playerVM.repeatMode == .one, let current = playerVM.currentTrack {
            if preservePaused {
                playerVM.seek(to: 0)
                playerVM.progress.currentTime = 0
            } else {
                playerVM.play(current) { [weak playerVM] in
                    playerVM?.playNextTrack()
                }
            }
            return true
        }
        if playerVM.currentTrack != nil && playerVM.isPlaying {
            playerVM.togglePlayPause()
        }
        return false
    }

    private static func stepPreviousPaused(playerVM: PlayerViewModel) {
        guard let current = playerVM.currentTrack else { return }
        if playerVM.currentTime > 10 {
            playerVM.seek(to: 0)
            playerVM.progress.currentTime = 0
            return
        }
        if !playerVM.queue.isEmpty,
           let idx = playerVM.queue.firstIndex(where: { $0.track.id == current.id }), idx > 0 {
            playerVM.activeContextID = "queue"
            playerVM.playPaused(playerVM.queue[idx - 1].track, at: 0)
            playerVM.isPlaying = false
            return
        }
        if !playerVM.playerTracks.isEmpty {
            if playerVM.shuffleMode {
                let other = playerVM.playerTracks.filter { $0.id != current.id }
                if let random = other.randomElement() {
                    playerVM.activeContextID = playerVM.activeQueueContextID
                    playerVM.playPaused(random, at: 0)
                    playerVM.isPlaying = false
                    return
                }
            } else if let idx = playerVM.playerTracks.firstIndex(where: { $0.id == current.id || $0.url == current.url }), idx > 0 {
                playerVM.activeContextID = playerVM.activeQueueContextID
                playerVM.playPaused(playerVM.playerTracks[idx - 1], at: 0)
                playerVM.isPlaying = false
                return
            }
        }
        playerVM.seek(to: 0)
        playerVM.progress.currentTime = 0
    }

    static func playItems(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        guard let source = args["source"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: source")
        }
        let startIndex = args["start_index"]?.intValue ?? 0
        guard startIndex >= 0 else {
            throw MCPError.invalidParams("'start_index' must be a non-negative integer.")
        }

        var resolvedTracks: [Track] = []
        var contextID = "mcp_\(source)"

        switch source {
        case "tracks":
            guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty else {
                throw MCPError.invalidParams("source='tracks' requires non-empty 'track_ids'.")
            }
            resolvedTracks = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            contextID = "mcp_tracks"

        case "playlist":
            guard let name = args["name"]?.stringValue, !name.isEmpty else {
                throw MCPError.invalidParams("source='playlist' requires 'name'.")
            }
            guard policy.isPlaylistVisible(name: name) else {
                throw MCPError.permissionDenied("Playlist '\(name)' is blocked by privacy rules.")
            }
            guard let pl = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw MCPError.invalidParams("Playlist '\(name)' not found.")
            }
            resolvedTracks = pl.tracks.filter { policy.isTrackVisible($0) }
            contextID = "playlist_\(pl.name)"

        case "smart_playlist":
            guard let name = args["name"]?.stringValue, !name.isEmpty else {
                throw MCPError.invalidParams("source='smart_playlist' requires 'name'.")
            }
            guard policy.isPlaylistVisible(name: name) else {
                throw MCPError.permissionDenied("Smart playlist '\(name)' is blocked by privacy rules.")
            }
            let vm = SmartPlaylistViewModel.shared
            guard let sp = vm.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString == name }) else {
                throw MCPError.invalidParams("Smart playlist '\(name)' not found.")
            }
            let visible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
            let favPaths = Set(playerVM.favorites.map { $0.url.path })
            resolvedTracks = vm.tracks(for: sp, library: visible, favoriteURLs: favPaths, useCache: false)
            contextID = "smart_\(sp.id.uuidString)"

        case "album":
            guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                throw MCPError.invalidParams("source='album' requires 'name'.")
            }
            resolvedTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
                .filter { $0.album.caseInsensitiveCompare(name) == .orderedSame }
                .sorted { ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max) }
            contextID = "album_\(name)"

        case "artist":
            guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                throw MCPError.invalidParams("source='artist' requires 'name'.")
            }
            let lower = name.lowercased()
            resolvedTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
                .filter {
                    $0.artist.lowercased().contains(lower) ||
                    ($0.albumArtist?.lowercased().contains(lower) ?? false)
                }
            contextID = "artist_\(name)"

        case "cue_album":
            guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                throw MCPError.invalidParams("source='cue_album' requires 'name'.")
            }
            guard let album = libraryVM.cueAlbums.first(where: {
                policy.isPathVisible($0.file.path) &&
                $0.title.caseInsensitiveCompare(name) == .orderedSame
            }) else {
                throw MCPError.invalidParams("CUE album '\(name)' not found or hidden by privacy rules.")
            }
            resolvedTracks = album.makeTracks()
            contextID = "cue_\(album.title)"

        default:
            throw MCPError.invalidParams("Unsupported source '\(source)'.")
        }

        guard !resolvedTracks.isEmpty else {
            throw MCPError.invalidParams("No visible playable tracks matched for source='\(source)'.")
        }

        guard startIndex < resolvedTracks.count else {
            throw MCPError.invalidParams("'start_index' (\(startIndex)) is out of bounds for \(resolvedTracks.count) tracks.")
        }
        let firstTrack = resolvedTracks[startIndex]

        if source == "tracks" {
            playerVM.clearQueue()
            let remaining = Array(resolvedTracks.dropFirst(startIndex + 1))
            if !remaining.isEmpty {
                playerVM.addToQueue(remaining)
            }
            playerVM.activeContextID = "queue"
            playerVM.activeQueueContextID = "queue"
            playerVM.playerTracks = []
            playerVM.playbackMode = .queue
        } else {
            playerVM.activeContextID = contextID
            playerVM.activeQueueContextID = contextID
            playerVM.playerTracks = resolvedTracks
            if source == "playlist", let name = args["name"]?.stringValue {
                playerVM.playbackMode = .playlist(resolvedTracks, name: name)
            } else {
                playerVM.playbackMode = .album(resolvedTracks)
            }
        }
        playerVM.play(firstTrack) { [weak playerVM] in
            playerVM?.playNextTrack()
        }

        return .object([
            "started": .bool(true),
            "track_count": .int(resolvedTracks.count),
            "queue_count": .int(playerVM.queue.count),
            "context_upcoming_count": .int(upcomingContextTracks(playerVM: playerVM, policy: policy).count),
            "now_playing": MCPToolRegistry.trackSummaryJSON(firstTrack)
        ])
    }

    // MARK: - Queue

    private static func upcomingContextTracks(
        playerVM: PlayerViewModel,
        policy: MCPSecurityPolicy
    ) -> [Track] {
        guard let current = playerVM.currentTrack, !playerVM.playerTracks.isEmpty else {
            return []
        }
        guard let idx = playerVM.playerTracks.firstIndex(where: { $0.id == current.id || $0.url == current.url }) else {
            return []
        }
        var upcoming = Array(playerVM.playerTracks.dropFirst(idx + 1))
        if playerVM.repeatMode == .all, idx > 0 {
            upcoming.append(contentsOf: playerVM.playerTracks.prefix(idx))
        }
        return upcoming.filter { policy.isTrackVisible($0) }
    }

    static func getQueue(
        policy: MCPSecurityPolicy,
        playerVM: PlayerViewModel
    ) -> MCPJSONValue {
        let items = playerVM.queue.enumerated().map { idx, item -> MCPJSONValue in
            if policy.isTrackVisible(item.track) {
                return .object([
                    "index": .int(idx),
                    "queue_item_id": .string(item.id.uuidString),
                    "track": MCPToolRegistry.trackSummaryJSON(item.track)
                ])
            } else {
                return .object([
                    "index": .int(idx),
                    "hidden_by_privacy": .bool(true)
                ])
            }
        }
        let upcomingContext = upcomingContextTracks(playerVM: playerVM, policy: policy)
        let contextItems = upcomingContext.enumerated().map { idx, track -> MCPJSONValue in
            .object([
                "index": .int(idx),
                "track": MCPToolRegistry.trackSummaryJSON(track)
            ])
        }
        return .object([
            "count": .int(items.count),
            "items": .array(items),
            "context_upcoming_count": .int(contextItems.count),
            "upcoming_from_context": .array(contextItems),
            "total_upcoming_count": .int(items.count + contextItems.count)
        ])
    }

    static func modifyQueue(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action")
        }

        switch action {
        case "play_next":
            guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty else {
                throw MCPError.invalidParams("action='play_next' requires non-empty 'track_ids'.")
            }
            let tracks = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            playerVM.playNext(tracks)
        case "append":
            guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty else {
                throw MCPError.invalidParams("action='append' requires non-empty 'track_ids'.")
            }
            let tracks = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            playerVM.addToQueue(tracks)
        case "remove":
            guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty else {
                throw MCPError.invalidParams("action='remove' requires non-empty 'track_ids'.")
            }
            let tracks = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            playerVM.removeFromQueue(tracks)
        case "move":
            guard let fromIdx = args["from_index"]?.intValue,
                  let toIdx = args["to_index"]?.intValue,
                  fromIdx >= 0, fromIdx < playerVM.queue.count,
                  toIdx >= 0, toIdx < playerVM.queue.count else {
                throw MCPError.invalidParams("Invalid 'from_index' or 'to_index' for queue of length \(playerVM.queue.count) (valid 0..<\(playerVM.queue.count)).")
            }
            if fromIdx != toIdx {
                // SwiftUI Array.move(fromOffsets:toOffset:) inserts *before* toOffset,
                // so moving forward requires +1 to place the item at destination index `toIdx`.
                let adjustedOffset = toIdx > fromIdx ? toIdx + 1 : toIdx
                playerVM.moveQueueItems(from: IndexSet(integer: fromIdx), to: adjustedOffset)
            }
        case "clear":
            playerVM.clearQueue()
        default:
            throw MCPError.invalidParams("Unsupported queue action '\(action)'.")
        }

        return .object([
            "action": .string(action),
            "queue_count": .int(playerVM.queue.count)
        ])
    }

    // MARK: - Favorites & Ratings

    static func manageFavoritesAndRatings(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action ('set_favorite' or 'set_rating').")
        }
        switch action {
        case "set_favorite":
            return try await setFavorite(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        case "set_rating":
            if args["updates"] != nil {
                return try await setTrackRatingsBatch(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
            }
            return try await setTrackRating(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        default:
            throw MCPError.invalidParams("Invalid action '\(action)'. Allowed: set_favorite, set_rating.")
        }
    }

    private static func parseStarsValue(_ value: MCPJSONValue?) throws -> Int? {
        guard let value else { return nil }
        switch value {
        case .null:
            return nil
        case .int(let n):
            if n == 0 {
                return nil
            } else if (1...5).contains(n) {
                return n
            } else {
                throw MCPError.invalidParams("'stars' must be between 1 and 5, or 0/null to clear.")
            }
        default:
            throw MCPError.invalidParams("'stars' must be an integer between 1 and 5, or 0/null to clear.")
        }
    }

    private static func setTrackRatingsBatch(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let rawUpdates = args["updates"]?.arrayValue, !rawUpdates.isEmpty else {
            throw MCPError.invalidParams("Batch 'set_rating' requires non-empty array 'updates' (1-25 items).")
        }
        guard rawUpdates.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 tracks can be rated in a single call.")
        }
        let writeToFile = args["write_to_file"]?.boolValue ?? false

        if writeToFile {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Writing rating tags to audio files on disk is disabled in MCP Bridge Permissions.")
            }
        }

        var prepared: [(track: Track, stars: Int?)] = []
        for item in rawUpdates {
            guard let obj = item.objectValue,
                  let ref = obj["track_id"]?.stringValue else {
                throw MCPError.invalidParams("Each entry in 'updates' requires 'track_id'.")
            }
            let stars = try parseStarsValue(obj["stars"])
            let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy, includeCUE: !writeToFile)
            if writeToFile {
                guard track.cueStartTime == nil else {
                    throw MCPError.invalidParams("Cannot write tags to virtual CUE track '\(track.title)'.")
                }
                guard policy.canWriteToPath(track.url.path) else {
                    throw MCPError.permissionDenied("Track path '\(track.url.path)' is not writable under current Privacy & Path Scope rules.")
                }
            }
            prepared.append((track, stars))
        }

        if writeToFile {
            let folderReason = policy.config.privacy.confirmCategories.contains(.tagDiskWrites)
                ? [NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: "")]
                : []
            let extraReasons = policy.confirmationReasons(for: def, targetPaths: prepared.map { $0.track.url.path })
            let allReasons = Array(Set(folderReason + extraReasons))
            if !allReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Write Track Rating Tags to Disk (\(prepared.count) files)",
                    summary: "Update file rating metadata for \(prepared.count) track(s).",
                    details: prepared.prefix(25).map { "\($0.track.fileName) -> \($0.stars.map { "\($0)★" } ?? "unrated")" },
                    reasons: allReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Update Track Ratings (\(prepared.count) tracks)",
                summary: "Set library ratings for \(prepared.count) track(s).",
                targetPaths: prepared.map { $0.track.url.path }
            )
        }

        if config.autoCaptureRecoverySnapshots {
            let entries = prepared.map { item in
                MCPRatingSnapshotEntry(
                    trackID: item.track.id.uuidString,
                    smartHash: item.track.smartHash,
                    filePath: item.track.url.path,
                    previousRating: item.track.rating
                )
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .ratings,
                summary: "Before setting ratings on \(entries.count) track(s)",
                targetCount: entries.count,
                payload: .ratings(entries)
            )
        }

        var results: [MCPJSONValue] = []
        var updatedCount = 0
        for item in prepared {
            if writeToFile {
                let folderURL = libraryVM.watchedFolders.first(where: { item.track.url.path.hasPrefix($0.url.path) })?.url
                let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                let startedFile = SecurityScopeManager.shared.startAccessing(item.track.url)
                let writeResult = await MetadataWriter.writeRatingAsync(item.stars, to: item.track.url)
                let newHash = SmartTrackIDService.makeHash(for: item.track.url)
                if startedFile { SecurityScopeManager.shared.stopAccessing(item.track.url) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }

                if case .failure(let err) = writeResult {
                    results.append(.object([
                        "track_id": .string(item.track.id.uuidString),
                        "title": .string(item.track.title),
                        "status": .string("error"),
                        "error": .string(err.localizedDescription)
                    ]))
                    continue
                }
                applyDatabaseOnlyRating(item.stars, for: item.track, newSmartHash: newHash, libraryVM: libraryVM, playerVM: playerVM)
            } else {
                applyDatabaseOnlyRating(item.stars, for: item.track, newSmartHash: nil, libraryVM: libraryVM, playerVM: playerVM)
            }
            updatedCount += 1
            results.append(.object([
                "track_id": .string(item.track.id.uuidString),
                "title": .string(item.track.title),
                "rating_stars": item.stars.map { .int($0) } ?? .int(0),
                "status": .string("updated")
            ]))
        }

        return .object([
            "requested_count": .int(prepared.count),
            "updated_count": .int(updatedCount),
            "wrote_to_file": .bool(writeToFile),
            "results": .array(results)
        ])
    }

    static func listFavorites(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        var visible = playerVM.favorites.filter { policy.isTrackVisible($0) }
        if !query.isEmpty {
            visible = visible.filter { track in
                track.title.lowercased().contains(query) ||
                track.artist.lowercased().contains(query) ||
                track.album.lowercased().contains(query)
            }
        }
        let page = Array(visible.dropFirst(offset).prefix(limit))

        return .object([
            "total_favorites": .int(visible.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "tracks": .array(page.map { MCPToolRegistry.trackSummaryJSON($0) })
        ])
    }

    static func setFavorite(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty,
              let targetState = args["is_favorite"]?.boolValue else {
            throw MCPError.invalidParams("Missing required arguments: track_ids, is_favorite")
        }

        let resolved = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: targetState ? "Add to Favorites" : "Remove from Favorites",
            summary: "\(targetState ? "Favorite" : "Unfavorite") \(resolved.count) track(s).",
            details: resolved.prefix(25).map { "\($0.artist) — \($0.title)" },
            targetPaths: resolved.map { $0.url.path }
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makeFavoritesSnapshotEntries(from: playerVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .favorites,
                summary: "Before updating favorites (\(resolved.count) tracks)",
                targetCount: resolved.count,
                payload: .favorites(entries)
            )
        }

        var changed = 0
        for track in resolved {
            let currentlyFav = playerVM.isFavorite(track)
            if currentlyFav != targetState {
                playerVM.toggleFavorite(track)
                changed += 1
            }
        }

        return .object([
            "updated_count": .int(changed),
            "is_favorite": .bool(targetState),
            "total_favorites": .int(playerVM.favorites.count)
        ])
    }

    static func setTrackRating(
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

        let stars: Int?
        if let starsVal = args["stars"] {
            switch starsVal {
            case .null:
                stars = nil
            case .int(let n):
                if n == 0 {
                    stars = nil
                } else if (1...5).contains(n) {
                    stars = n
                } else {
                    throw MCPError.invalidParams("'stars' must be between 1 and 5, or 0/null to clear.")
                }
            default:
                throw MCPError.invalidParams("'stars' must be an integer between 1 and 5, or 0/null to clear.")
            }
        } else {
            stars = nil
        }

        let writeToFile = args["write_to_file"]?.boolValue ?? false
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)

        if writeToFile {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Writing rating tags to audio files on disk is disabled in MCP Bridge Permissions.")
            }
            guard track.cueStartTime == nil else {
                throw MCPError.invalidParams("Cannot write tags to virtual CUE track '\(track.title)'.")
            }
            guard policy.canWriteToPath(track.url.path) else {
                throw MCPError.permissionDenied("Track path '\(track.url.path)' is not writable under current Privacy & Path Scope rules.")
            }
            let folderReason = policy.config.privacy.confirmCategories.contains(.tagDiskWrites)
                ? [NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: "")]
                : []
            let extraReasons = policy.confirmationReasons(for: def, targetPaths: [track.url.path])
            let allReasons = Array(Set(folderReason + extraReasons))
            if !allReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Write Track Rating Tag to Disk",
                    summary: "Set rating for '\(track.title)' to \(stars.map { "\($0)★" } ?? "unrated") in file metadata.",
                    details: [track.url.path],
                    reasons: allReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Update Track Rating",
                summary: "Set library rating for '\(track.title)' to \(stars.map { "\($0)★" } ?? "unrated").",
                targetPaths: [track.url.path]
            )
        }

        if config.autoCaptureRecoverySnapshots {
            let entry = MCPRatingSnapshotEntry(
                trackID: track.id.uuidString,
                smartHash: track.smartHash,
                filePath: track.url.path,
                previousRating: track.rating
            )
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .ratings,
                summary: "Before setting rating on '\(track.title)'",
                targetCount: 1,
                payload: .ratings([entry])
            )
        }

        if writeToFile {
            let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
            let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
            let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
            let writeResult = await MetadataWriter.writeRatingAsync(stars, to: track.url)
            let newHash = SmartTrackIDService.makeHash(for: track.url)
            if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }

            if case .failure(let err) = writeResult {
                throw MCPError.executionFailed("Failed to write rating tag to '\(track.fileName)': \(err.localizedDescription)")
            }
            applyDatabaseOnlyRating(stars, for: track, newSmartHash: newHash, libraryVM: libraryVM, playerVM: playerVM)
        } else {
            applyDatabaseOnlyRating(stars, for: track, newSmartHash: nil, libraryVM: libraryVM, playerVM: playerVM)
        }

        return .object([
            "track_id": .string(track.id.uuidString),
            "title": .string(track.title),
            "rating_stars": stars.map { .int($0) } ?? .int(0),
            "wrote_to_file": .bool(writeToFile)
        ])
    }

    private static func applyDatabaseOnlyRating(
        _ stars: Int?,
        for track: Track,
        newSmartHash: String?,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) {
        let internalRating = stars.map { $0 * 51 }
        for i in libraryVM.tracks.indices {
            let t = libraryVM.tracks[i]
            if t.id == track.id || (track.smartHash != nil && t.smartHash == track.smartHash) {
                libraryVM.tracks[i].rating = internalRating
                if let newSmartHash { libraryVM.tracks[i].smartHash = newSmartHash }
            }
        }
        libraryVM.updateFilteredTracks()
        for pIdx in libraryVM.playlists.indices {
            for tIdx in libraryVM.playlists[pIdx].tracks.indices {
                let t = libraryVM.playlists[pIdx].tracks[tIdx]
                if t.id == track.id || (track.smartHash != nil && t.smartHash == track.smartHash) {
                    libraryVM.playlists[pIdx].tracks[tIdx].rating = internalRating
                    if let newSmartHash { libraryVM.playlists[pIdx].tracks[tIdx].smartHash = newSmartHash }
                }
            }
        }
        if var cur = playerVM.currentTrack, cur.id == track.id {
            cur.rating = internalRating
            if let newSmartHash { cur.smartHash = newSmartHash }
            playerVM.currentTrack = cur
        }
        var updated = track
        updated.rating = internalRating
        if let newSmartHash { updated.smartHash = newSmartHash }
        NotificationCenter.default.post(name: .trackRatingChanged, object: updated)
        NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)
        let targetHash = newSmartHash ?? track.smartHash
        if let targetHash {
            Task {
                await TrackMetadataCacheService.shared.updateRating(for: targetHash, rating: internalRating)
            }
        }
        MelodicaDatabase.shared.updateTrackRatingAsync(
            id: track.id,
            smartHash: targetHash,
            rating: internalRating
        )
    }
}
#endif
