// MCP,MCPToolHandlers+Playlists.swift
// Implementations for Group 2 (User Playlists, M3U Export, and Smart Playlists) MCP tools.

#if os(macOS)
import Foundation

@MainActor
enum MCPToolHandlersPlaylists {

    // MARK: - Consolidated v2 Entry Points

    static func getPlaylists(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        let kind = args["kind"]?.stringValue ?? "all"
        guard ["all", "playlist", "smart_playlist"].contains(kind) else {
            throw MCPError.invalidParams("Invalid kind '\(kind)'. Allowed: all, playlist, smart_playlist.")
        }

        if let key = (args["id_or_name"]?.stringValue ?? args["name"]?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            if kind == "playlist" {
                return try getPlaylist(args: ["name": .string(key)], policy: policy, libraryVM: libraryVM)
            }
            if kind == "smart_playlist" {
                return try getSmartPlaylistTracks(args: ["id_or_name": .string(key)], policy: policy, libraryVM: libraryVM, playerVM: playerVM)
            }
            if libraryVM.playlists.contains(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
                var obj = try getPlaylist(args: ["name": .string(key)], policy: policy, libraryVM: libraryVM).objectValue ?? [:]
                obj["kind"] = .string("playlist")
                return .object(obj)
            }
            var obj = try getSmartPlaylistTracks(args: ["id_or_name": .string(key)], policy: policy, libraryVM: libraryVM, playerVM: playerVM).objectValue ?? [:]
            obj["kind"] = .string("smart_playlist")
            return .object(obj)
        }

        switch kind {
        case "playlist":
            return try listPlaylists(args: args, policy: policy, libraryVM: libraryVM)
        case "smart_playlist":
            return try listSmartPlaylists(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        default:
            return .object([
                "playlists": try listPlaylists(args: args, policy: policy, libraryVM: libraryVM),
                "smart_playlists": try listSmartPlaylists(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
            ])
        }
    }

    static func managePlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action ('create', 'update_tracks', 'rename', 'import_m3u').")
        }
        switch action {
        case "create":
            return try await createPlaylist(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        case "update_tracks":
            return try await updatePlaylistTracks(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        case "rename":
            return try await renamePlaylist(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        case "import_m3u":
            return try await importPlaylistM3U(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM)
        default:
            throw MCPError.invalidParams("Invalid action '\(action)'. Allowed: create, update_tracks, rename, import_m3u.")
        }
    }

    static func manageSmartPlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action ('create' or 'update').")
        }
        switch action {
        case "create":
            return try await createSmartPlaylist(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        case "update":
            return try await updateSmartPlaylist(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        default:
            throw MCPError.invalidParams("Invalid action '\(action)'. Allowed: create, update.")
        }
    }

    static func deletePlaylistUnified(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let kind = args["kind"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: kind ('playlist' or 'smart_playlist').")
        }
        guard let key = (args["id_or_name"]?.stringValue ?? args["name"]?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        switch kind {
        case "playlist":
            return try await deletePlaylist(args: ["name": .string(key)], def: def, policy: policy, config: config, libraryVM: libraryVM)
        case "smart_playlist":
            return try await deleteSmartPlaylist(args: ["id_or_name": .string(key)], def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        default:
            throw MCPError.invalidParams("Invalid kind '\(kind)'. Allowed: playlist, smart_playlist.")
        }
    }

    // MARK: - Regular User Playlists

    static func listPlaylists(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        var visible = libraryVM.playlists.filter { policy.isPlaylistVisible(name: $0.name) }
        if !query.isEmpty {
            visible = visible.filter { $0.name.lowercased().contains(query) }
        }
        let page = Array(visible.dropFirst(offset).prefix(limit))

        return .object([
            "total_playlists": .int(visible.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "playlists": .array(page.map { pl in
                let tracks = pl.tracks.filter { policy.isTrackVisible($0) }
                let duration = tracks.reduce(0.0) { $0 + $1.duration }
                return .object([
                    "name": .string(pl.name),
                    "track_count": .int(tracks.count),
                    "duration_sec": .double(duration.rounded()),
                    "duration_formatted": .string(LibraryStatistics.formatDuration(duration))
                ])
            })
        ])
    }

    static func getPlaylist(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue, !name.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: name")
        }
        guard policy.isPlaylistVisible(name: name) else {
            throw MCPError.permissionDenied("Playlist '\(name)' is blocked by privacy rules.")
        }
        guard let pl = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPError.invalidParams("Playlist '\(name)' not found.")
        }
        let tracks = pl.tracks.filter { policy.isTrackVisible($0) }
        return .object([
            "name": .string(pl.name),
            "track_count": .int(tracks.count),
            "tracks": .array(tracks.map { MCPToolRegistry.trackSummaryJSON($0) })
        ])
    }

    static func createPlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let rawName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty argument: name")
        }
        guard policy.isPlaylistVisible(name: rawName) else {
            throw MCPError.permissionDenied("Playlist name '\(rawName)' is blocked by privacy rules.")
        }
        guard !libraryVM.playlists.contains(where: { $0.name.caseInsensitiveCompare(rawName) == .orderedSame }) else {
            throw MCPError.invalidParams("A playlist named '\(rawName)' already exists.")
        }
        guard let refs = args["track_ids"]?.stringArrayValue() else {
            throw MCPError.invalidParams("Missing required array argument: track_ids")
        }
        let allowDuplicates = args["allow_duplicates"]?.boolValue ?? false
        let resolved = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)

        let finalTracks: [Track]
        let skippedDuplicates: Int
        if allowDuplicates {
            finalTracks = resolved
            skippedDuplicates = 0
        } else {
            var seen = Set<String>()
            var unique: [Track] = []
            var skipped = 0
            for t in resolved {
                let key = t.smartHash ?? t.url.path
                if seen.insert(key).inserted {
                    unique.append(t)
                } else {
                    skipped += 1
                }
            }
            finalTracks = unique
            skippedDuplicates = skipped
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Create Playlist '\(rawName)'",
            summary: "Add \(finalTracks.count) track(s) to new playlist '\(rawName)'.",
            details: finalTracks.prefix(30).map { "\($0.artist) — \($0.title)" },
            targetPaths: finalTracks.map { $0.url.path },
            targetPlaylists: [rawName]
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makePlaylistSnapshotEntries(from: libraryVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .playlists,
                summary: "Before creating playlist '\(rawName)' (\(finalTracks.count) tracks)",
                targetCount: 1,
                payload: .playlists(entries)
            )
        }

        guard libraryVM.createPlaylist(name: rawName, tracks: finalTracks) else {
            throw MCPError.executionFailed("Failed to create playlist '\(rawName)'.")
        }

        return .object([
            "created": .bool(true),
            "name": .string(rawName),
            "track_count": .int(finalTracks.count),
            "added_count": .int(finalTracks.count),
            "skipped_duplicates": .int(skippedDuplicates)
        ])
    }

    static func updatePlaylistTracks(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty,
              let mode = args["mode"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: name, mode")
        }
        guard policy.isPlaylistVisible(name: name) else {
            throw MCPError.permissionDenied("Playlist '\(name)' is blocked by privacy rules.")
        }
        guard let pl = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPError.invalidParams("Playlist '\(name)' not found.")
        }

        let refs = args["track_ids"]?.stringArrayValue() ?? []
        let allowDuplicates = args["allow_duplicates"]?.boolValue ?? false
        var updatedTracks = pl.tracks
        var addedCount = 0
        var skippedDuplicates = 0

        switch mode {
        case "add":
            let toAdd = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            if allowDuplicates {
                updatedTracks.append(contentsOf: toAdd)
                addedCount = toAdd.count
            } else {
                var existingKeys = Set(updatedTracks.map { $0.smartHash ?? $0.url.path })
                for t in toAdd {
                    let key = t.smartHash ?? t.url.path
                    if existingKeys.insert(key).inserted {
                        updatedTracks.append(t)
                        addedCount += 1
                    } else {
                        skippedDuplicates += 1
                    }
                }
            }
        case "remove":
            let toRemove = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            let removeIDs = Set(toRemove.map(\.id))
            updatedTracks.removeAll { removeIDs.contains($0.id) }
        case "replace":
            let resolved = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
            if allowDuplicates {
                updatedTracks = resolved
            } else {
                var seen = Set<String>()
                var unique: [Track] = []
                for t in resolved {
                    let key = t.smartHash ?? t.url.path
                    if seen.insert(key).inserted {
                        unique.append(t)
                    } else {
                        skippedDuplicates += 1
                    }
                }
                updatedTracks = unique
            }
            addedCount = updatedTracks.count
        case "reorder":
            updatedTracks = try MCPToolRegistry.resolveVisibleTracks(refs: refs, libraryVM: libraryVM, policy: policy)
        case "deduplicate":
            var seen = Set<String>()
            let before = updatedTracks.count
            updatedTracks = updatedTracks.filter { track in
                let key = track.smartHash ?? track.url.path
                return seen.insert(key).inserted
            }
            skippedDuplicates = before - updatedTracks.count
        default:
            throw MCPError.invalidParams("Unsupported mode '\(mode)'.")
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Modify Playlist '\(pl.name)' (\(mode))",
            summary: "Tracks will change from \(pl.tracks.count) to \(updatedTracks.count).",
            details: updatedTracks.prefix(30).map { "\($0.artist) — \($0.title)" },
            targetPaths: updatedTracks.map { $0.url.path },
            targetPlaylists: [pl.name]
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makePlaylistSnapshotEntries(from: libraryVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .playlists,
                summary: "Before \(mode) on playlist '\(pl.name)'",
                targetCount: 1,
                payload: .playlists(entries)
            )
        }

        guard libraryVM.updatePlaylist(named: pl.name, tracks: updatedTracks) else {
            throw MCPError.executionFailed("Failed to update playlist '\(pl.name)'.")
        }

        var response: [String: MCPJSONValue] = [
            "updated": .bool(true),
            "name": .string(pl.name),
            "previous_count": .int(pl.tracks.count),
            "track_count": .int(updatedTracks.count),
            "skipped_duplicates": .int(skippedDuplicates)
        ]
        if mode == "add" || mode == "replace" {
            response["added_count"] = .int(addedCount)
        }
        return .object(response)
    }

    static func renamePlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let oldName = args["name"]?.stringValue, !oldName.isEmpty,
              let newName = args["new_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newName.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty arguments: name, new_name")
        }
        guard policy.isPlaylistVisible(name: oldName), policy.isPlaylistVisible(name: newName) else {
            throw MCPError.permissionDenied("Playlist name is blocked by privacy rules.")
        }
        guard let existing = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(oldName) == .orderedSame }) else {
            throw MCPError.invalidParams("Playlist '\(oldName)' not found.")
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Rename Playlist",
            summary: "Rename '\(existing.name)' to '\(newName)'.",
            targetPlaylists: [existing.name, newName]
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makePlaylistSnapshotEntries(from: libraryVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .playlists,
                summary: "Before renaming playlist '\(existing.name)' -> '\(newName)'",
                targetCount: 1,
                payload: .playlists(entries)
            )
        }

        guard libraryVM.renamePlaylist(from: existing.name, to: newName) else {
            throw MCPError.invalidParams("Could not rename '\(existing.name)' to '\(newName)' (name may already exist).")
        }

        return .object([
            "renamed": .bool(true),
            "old_name": .string(existing.name),
            "new_name": .string(newName)
        ])
    }

    static func deletePlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue, !name.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: name")
        }
        guard policy.isPlaylistVisible(name: name) else {
            throw MCPError.permissionDenied("Playlist '\(name)' is blocked by privacy rules.")
        }
        guard let existing = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPError.invalidParams("Playlist '\(name)' not found.")
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Delete Playlist '\(existing.name)'",
            summary: "This removes '\(existing.name)' (\(existing.tracks.count) tracks) from Melodica. Recoverable via AI Recovery.",
            targetPlaylists: [existing.name]
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makePlaylistSnapshotEntries(from: libraryVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .playlists,
                summary: "Before deleting playlist '\(existing.name)' (\(existing.tracks.count) tracks)",
                targetCount: 1,
                payload: .playlists(entries)
            )
        }

        guard libraryVM.removePlaylist(named: existing.name) else {
            throw MCPError.executionFailed("Failed to delete playlist '\(existing.name)'.")
        }

        return .object([
            "deleted": .bool(true),
            "name": .string(existing.name)
        ])
    }

    static func exportPlaylistM3U(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let rawDir = args["directory"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDir.isEmpty else {
            throw MCPError.invalidParams("Missing required arguments: name, directory")
        }
        let sourceType = args["source_type"]?.stringValue ?? "auto"
        guard ["auto", "playlist", "smart_playlist"].contains(sourceType) else {
            throw MCPError.invalidParams("Invalid source_type '\(sourceType)'. Allowed: 'auto', 'playlist', 'smart_playlist'.")
        }

        let resolvedName: String
        let resolvedSource: String
        let visibleTracks: [Track]

        let regularMatch = (sourceType == "auto" || sourceType == "playlist")
            ? libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
            : nil

        if let pl = regularMatch {
            guard policy.isPlaylistVisible(name: pl.name) else {
                throw MCPError.permissionDenied("Playlist '\(pl.name)' is blocked by privacy rules.")
            }
            resolvedName = pl.name
            resolvedSource = "playlist"
            visibleTracks = pl.tracks.filter { policy.isTrackVisible($0) }
        } else if sourceType == "auto" || sourceType == "smart_playlist" {
            let vm = SmartPlaylistViewModel.shared
            guard let sp = vm.playlists.first(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString == name
            }) else {
                throw MCPError.invalidParams("Playlist or smart playlist '\(name)' not found.")
            }
            guard policy.isPlaylistVisible(name: sp.name) else {
                throw MCPError.permissionDenied("Smart playlist '\(sp.name)' is blocked by privacy rules.")
            }
            let allVisible = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
            let favPaths = Set(playerVM.favorites.map { $0.url.path })
            resolvedName = sp.name
            resolvedSource = "smart_playlist"
            visibleTracks = vm.tracks(for: sp, library: allVisible, favoriteURLs: favPaths, useCache: false)
        } else {
            throw MCPError.invalidParams("Playlist '\(name)' not found.")
        }

        let dirURL = URL(fileURLWithPath: (rawDir as NSString).expandingTildeInPath).standardizedFileURL
        let baseFilename = (args["filename"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? resolvedName)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let destURL = dirURL.appendingPathComponent("\(baseFilename).m3u8")

        guard policy.canWriteToPath(destURL.path) else {
            throw MCPError.permissionDenied("Destination path '\(destURL.path)' is outside authorized writable folders.")
        }

        var lines: [String] = ["#EXTM3U", "#PLAYLIST:\(resolvedName)"]
        for track in visibleTracks {
            let secs = max(0, Int(track.duration.rounded()))
            lines.append("#EXTINF:\(secs),\(track.artist) - \(track.title)")
            lines.append(track.url.path)
        }
        let content = lines.joined(separator: "\n") + "\n"

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Export .m3u8 Playlist File",
            summary: "Write '\(destURL.lastPathComponent)' with \(visibleTracks.count) tracks to '\(dirURL.path)'.",
            details: [destURL.path],
            targetPaths: [destURL.path],
            targetPlaylists: [resolvedName]
        )

        let watchedFolder = libraryVM.watchedFolders.first(where: { dirURL.path.hasPrefix($0.url.path) })?.url
        let startedFolder = watchedFolder.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedDir = SecurityScopeManager.shared.startAccessing(dirURL)
        defer {
            if startedDir { SecurityScopeManager.shared.stopAccessing(dirURL) }
            if let watchedFolder, startedFolder { SecurityScopeManager.shared.stopAccessing(watchedFolder) }
        }

        try content.write(to: destURL, atomically: true, encoding: .utf8)

        return .object([
            "exported": .bool(true),
            "source_type": .string(resolvedSource),
            "name": .string(resolvedName),
            "file_path": .string(destURL.path),
            "track_count": .int(visibleTracks.count)
        ])
    }

    static func importPlaylistM3U(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let rawPath = args["file_path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: file_path")
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let ext = fileURL.pathExtension.lowercased()
        guard ext == "m3u" || ext == "m3u8" else {
            throw MCPError.invalidParams("Only .m3u and .m3u8 playlist files are supported (got '.\(ext)').")
        }
        guard policy.isPathReadableForExternalFile(fileURL.path) else {
            throw MCPError.permissionDenied("File '\(fileURL.path)' is outside authorized readable folders or blocked by privacy rules.")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw MCPError.invalidParams("Playlist file not found at '\(fileURL.path)'.")
        }

        let overwrite = args["overwrite"]?.boolValue ?? false
        let allowDuplicates = args["allow_duplicates"]?.boolValue ?? false

        let watchedFolder = libraryVM.watchedFolders.first(where: { fileURL.path.hasPrefix($0.url.path) })?.url
        let startedFolder = watchedFolder.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedFile = SecurityScopeManager.shared.startAccessing(fileURL)
        let parsed = M3UParser.parse(fileURL)
        if startedFile { SecurityScopeManager.shared.stopAccessing(fileURL) }
        if let watchedFolder, startedFolder { SecurityScopeManager.shared.stopAccessing(watchedFolder) }

        let targetName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? parsed.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else {
            throw MCPError.invalidParams("Playlist name could not be determined from file or arguments.")
        }
        guard policy.isPlaylistVisible(name: targetName) else {
            throw MCPError.permissionDenied("Playlist name '\(targetName)' is blocked by privacy rules.")
        }

        let existing = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(targetName) == .orderedSame })
        if existing != nil && !overwrite {
            throw MCPError.invalidParams("A playlist named '\(targetName)' already exists. Pass overwrite: true to replace it.")
        }

        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let byStdPath = Dictionary(visibleTracks.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        let byFilename = Dictionary(visibleTracks.map { ($0.url.lastPathComponent.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

        var resolvedTracks: [Track] = []
        var unmatchedPaths: [String] = []
        for entryURL in parsed.urls {
            let stdPath = entryURL.standardizedFileURL.path
            if let hit = byStdPath[stdPath] ?? byFilename[entryURL.lastPathComponent.lowercased()] {
                resolvedTracks.append(hit)
            } else {
                unmatchedPaths.append(entryURL.path)
            }
        }

        guard !resolvedTracks.isEmpty else {
            throw MCPError.invalidParams("None of the \(parsed.urls.count) entries in '\(fileURL.lastPathComponent)' matched visible library tracks.")
        }

        let finalTracks: [Track]
        let skippedDuplicates: Int
        if allowDuplicates {
            finalTracks = resolvedTracks
            skippedDuplicates = 0
        } else {
            var seen = Set<String>()
            var unique: [Track] = []
            var skipped = 0
            for t in resolvedTracks {
                let key = t.smartHash ?? t.url.path
                if seen.insert(key).inserted {
                    unique.append(t)
                } else {
                    skipped += 1
                }
            }
            finalTracks = unique
            skippedDuplicates = skipped
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: existing != nil ? "Overwrite Playlist from M3U" : "Import Playlist from M3U",
            summary: "Import '\(targetName)' with \(finalTracks.count) track(s) from '\(fileURL.lastPathComponent)'.",
            details: [fileURL.path],
            targetPaths: [fileURL.path],
            targetPlaylists: [targetName]
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = MCPRecoveryStore.shared.makePlaylistSnapshotEntries(from: libraryVM)
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .playlists,
                summary: "Before importing M3U playlist '\(targetName)'",
                targetCount: finalTracks.count,
                payload: .playlists(entries)
            )
        }

        if let existing {
            guard libraryVM.updatePlaylist(named: existing.name, tracks: finalTracks) else {
                throw MCPError.executionFailed("Failed to update playlist '\(existing.name)'.")
            }
        } else {
            guard libraryVM.createPlaylist(name: targetName, tracks: finalTracks) else {
                throw MCPError.executionFailed("Failed to create playlist '\(targetName)'.")
            }
        }

        return .object([
            "imported": .bool(true),
            "name": .string(existing?.name ?? targetName),
            "overwritten": .bool(existing != nil),
            "track_count": .int(finalTracks.count),
            "skipped_duplicates": .int(skippedDuplicates),
            "unmatched_count": .int(unmatchedPaths.count),
            "unmatched_paths": .array(unmatchedPaths.prefix(25).map { .string($0) })
        ])
    }

    // MARK: - Smart Playlists

    static func listSmartPlaylists(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        let vm = SmartPlaylistViewModel.shared
        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let favPaths = Set(playerVM.favorites.map { $0.url.path })

        var matching = vm.playlists.filter { policy.isPlaylistVisible(name: $0.name) }
        if !query.isEmpty {
            matching = matching.filter { $0.name.lowercased().contains(query) }
        }
        let page = Array(matching.dropFirst(offset).prefix(limit))

        let items = page.map { sp -> MCPJSONValue in
            let matched = vm.tracks(for: sp, library: visibleTracks, favoriteURLs: favPaths, useCache: false)
            return .object([
                "id": .string(sp.id.uuidString),
                "name": .string(sp.name),
                "icon": .string(sp.icon),
                "match_all": .bool(sp.matchAll),
                "track_count": .int(matched.count),
                "rules": .array(sp.rules.map(encodeRule))
            ])
        }

        return .object([
            "total_smart_playlists": .int(matching.count),
            "count": .int(items.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "smart_playlists": .array(items)
        ])
    }

    static func getSmartPlaylistTracks(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue, !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        let sp = try findSmartPlaylist(key: key, policy: policy)
        let vm = SmartPlaylistViewModel.shared
        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)
        let favPaths = Set(playerVM.favorites.map { $0.url.path })
        let matched = vm.tracks(for: sp, library: visibleTracks, favoriteURLs: favPaths, useCache: false)

        return .object([
            "id": .string(sp.id.uuidString),
            "name": .string(sp.name),
            "match_all": .bool(sp.matchAll),
            "track_count": .int(matched.count),
            "tracks": .array(matched.map { MCPToolRegistry.trackSummaryJSON($0) })
        ])
    }

    static func createSmartPlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let rawName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty argument: name")
        }
        guard policy.isPlaylistVisible(name: rawName) else {
            throw MCPError.permissionDenied("Playlist name '\(rawName)' is blocked by privacy rules.")
        }
        guard !SmartPlaylistViewModel.shared.playlists.contains(where: {
            $0.name.caseInsensitiveCompare(rawName) == .orderedSame
        }) else {
            throw MCPError.invalidParams("A smart playlist named '\(rawName)' already exists.")
        }
        guard let rulesArray = args["rules"]?.arrayValue, !rulesArray.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty array argument: rules")
        }
        let rules = try rulesArray.map(parseRule)
        let matchAll = args["match_all"]?.boolValue ?? true
        let icon = args["icon"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "sparkles"

        let sp = SmartPlaylist(name: rawName, icon: icon, rules: rules, matchAll: matchAll)

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Create Smart Playlist '\(rawName)'",
            summary: "Create smart playlist with \(rules.count) rule(s) (match_all=\(matchAll)).",
            targetPlaylists: [rawName]
        )

        if config.autoCaptureRecoverySnapshots, let json = MCPRecoveryStore.shared.makeSmartPlaylistsJSON() {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .smartPlaylists,
                summary: "Before creating smart playlist '\(rawName)'",
                targetCount: 1,
                payload: .smartPlaylistsJSON(json)
            )
        }

        let vm = SmartPlaylistViewModel.shared
        vm.add(sp)
        let favPaths = Set(playerVM.favorites.map { $0.url.path })
        vm.refreshCache(for: sp, library: libraryVM.tracks, favoriteURLs: favPaths)
        let visibleMatched = vm.tracks(for: sp, library: MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy), favoriteURLs: favPaths, useCache: false)

        return .object([
            "created": .bool(true),
            "id": .string(sp.id.uuidString),
            "name": .string(sp.name),
            "matched_count": .int(visibleMatched.count)
        ])
    }

    static func updateSmartPlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue, !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        var sp = try findSmartPlaylist(key: key, policy: policy)

        if let newName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty {
            guard policy.isPlaylistVisible(name: newName) else {
                throw MCPError.permissionDenied("Target name '\(newName)' is blocked by privacy rules.")
            }
            guard !SmartPlaylistViewModel.shared.playlists.contains(where: {
                $0.id != sp.id && $0.name.caseInsensitiveCompare(newName) == .orderedSame
            }) else {
                throw MCPError.invalidParams("A smart playlist named '\(newName)' already exists.")
            }
            sp.name = newName
        }
        if let icon = args["icon"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            sp.icon = icon
        }
        if let matchAll = args["match_all"]?.boolValue {
            sp.matchAll = matchAll
        }
        if let rulesArray = args["rules"]?.arrayValue {
            sp.rules = try rulesArray.map(parseRule)
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Update Smart Playlist '\(sp.name)'",
            summary: "Update smart playlist definition (\(sp.rules.count) rules).",
            targetPlaylists: [sp.name]
        )

        if config.autoCaptureRecoverySnapshots, let json = MCPRecoveryStore.shared.makeSmartPlaylistsJSON() {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .smartPlaylists,
                summary: "Before updating smart playlist '\(sp.name)'",
                targetCount: 1,
                payload: .smartPlaylistsJSON(json)
            )
        }

        let vm = SmartPlaylistViewModel.shared
        vm.update(sp)
        let favPaths = Set(playerVM.favorites.map { $0.url.path })
        vm.refreshCache(for: sp, library: libraryVM.tracks, favoriteURLs: favPaths)
        let visibleMatched = vm.tracks(for: sp, library: MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy), favoriteURLs: favPaths, useCache: false)

        return .object([
            "updated": .bool(true),
            "id": .string(sp.id.uuidString),
            "name": .string(sp.name),
            "matched_count": .int(visibleMatched.count)
        ])
    }

    static func deleteSmartPlaylist(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue, !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        let sp = try findSmartPlaylist(key: key, policy: policy)

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Delete Smart Playlist '\(sp.name)'",
            summary: "Delete smart playlist '\(sp.name)'. Recoverable via AI Recovery.",
            targetPlaylists: [sp.name]
        )

        if config.autoCaptureRecoverySnapshots, let json = MCPRecoveryStore.shared.makeSmartPlaylistsJSON() {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .smartPlaylists,
                summary: "Before deleting smart playlist '\(sp.name)'",
                targetCount: 1,
                payload: .smartPlaylistsJSON(json)
            )
        }

        SmartPlaylistViewModel.shared.delete(sp)
        _ = libraryVM
        _ = playerVM

        return .object([
            "deleted": .bool(true),
            "id": .string(sp.id.uuidString),
            "name": .string(sp.name)
        ])
    }

    // MARK: - SmartPlaylist Helpers

    private static func findSmartPlaylist(key: String, policy: MCPSecurityPolicy) throws -> SmartPlaylist {
        let vm = SmartPlaylistViewModel.shared
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let match: SmartPlaylist?
        if let uuid = UUID(uuidString: trimmed) {
            match = vm.playlists.first { $0.id == uuid }
        } else {
            match = vm.playlists.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        }
        guard let sp = match else {
            throw MCPError.invalidParams("Smart playlist '\(trimmed)' not found.")
        }
        guard policy.isPlaylistVisible(name: sp.name) else {
            throw MCPError.permissionDenied("Smart playlist '\(sp.name)' is blocked by privacy rules.")
        }
        return sp
    }

    private static func encodeRule(_ rule: SmartPlaylistRule) -> MCPJSONValue {
        switch rule {
        case .titleContains(let v):       return .object(["type": .string("titleContains"), "value": .string(v)])
        case .artistContains(let v):      return .object(["type": .string("artistContains"), "value": .string(v)])
        case .artistEquals(let v):        return .object(["type": .string("artistEquals"), "value": .string(v)])
        case .albumContains(let v):       return .object(["type": .string("albumContains"), "value": .string(v)])
        case .albumEquals(let v):         return .object(["type": .string("albumEquals"), "value": .string(v)])
        case .genreContains(let v):       return .object(["type": .string("genreContains"), "value": .string(v)])
        case .genreEquals(let v):         return .object(["type": .string("genreEquals"), "value": .string(v)])
        case .yearGreaterThan(let v):     return .object(["type": .string("yearGreaterThan"), "value": .int(v)])
        case .yearLessThan(let v):        return .object(["type": .string("yearLessThan"), "value": .int(v)])
        case .yearEquals(let v):          return .object(["type": .string("yearEquals"), "value": .int(v)])
        case .durationGreaterThan(let v): return .object(["type": .string("durationGreaterThan"), "value": .double(v)])
        case .durationLessThan(let v):    return .object(["type": .string("durationLessThan"), "value": .double(v)])
        case .ratingGreaterThan(let v):   return .object(["type": .string("ratingGreaterThan"), "value": .int(v)])
        case .ratingLessThan(let v):      return .object(["type": .string("ratingLessThan"), "value": .int(v)])
        case .ratingEquals(let v):        return .object(["type": .string("ratingEquals"), "value": .int(v)])
        case .hasRating(let v):           return .object(["type": .string("hasRating"), "value": .bool(v)])
        case .hasLyrics(let v):           return .object(["type": .string("hasLyrics"), "value": .bool(v)])
        case .hasReplayGain(let v):       return .object(["type": .string("hasReplayGain"), "value": .bool(v)])
        case .isFavorite(let v):          return .object(["type": .string("isFavorite"), "value": .bool(v)])
        }
    }

    private static func parseRule(_ json: MCPJSONValue) throws -> SmartPlaylistRule {
        guard let obj = json.objectValue,
              let type = obj["type"]?.stringValue,
              let val = obj["value"] else {
            throw MCPError.invalidParams("Each rule must be an object with 'type' and 'value'.")
        }

        func requireStr() throws -> String {
            guard let s = val.stringValue else {
                throw MCPError.invalidParams("Rule '\(type)' expects a string value.")
            }
            return s
        }
        func requireInt() throws -> Int {
            guard let i = val.intValue else {
                throw MCPError.invalidParams("Rule '\(type)' expects an integer value.")
            }
            return i
        }
        func requireDouble() throws -> Double {
            guard let d = val.doubleValue else {
                throw MCPError.invalidParams("Rule '\(type)' expects a numeric value.")
            }
            return d
        }
        func requireBool() throws -> Bool {
            guard let b = val.boolValue else {
                throw MCPError.invalidParams("Rule '\(type)' expects a boolean value.")
            }
            return b
        }

        switch type {
        case "titleContains":       return .titleContains(try requireStr())
        case "artistContains":      return .artistContains(try requireStr())
        case "artistEquals":        return .artistEquals(try requireStr())
        case "albumContains":       return .albumContains(try requireStr())
        case "albumEquals":         return .albumEquals(try requireStr())
        case "genreContains":       return .genreContains(try requireStr())
        case "genreEquals":         return .genreEquals(try requireStr())
        case "yearGreaterThan":     return .yearGreaterThan(try requireInt())
        case "yearLessThan":        return .yearLessThan(try requireInt())
        case "yearEquals":          return .yearEquals(try requireInt())
        case "durationGreaterThan": return .durationGreaterThan(try requireDouble())
        case "durationLessThan":    return .durationLessThan(try requireDouble())
        case "ratingGreaterThan":   return .ratingGreaterThan(try requireInt())
        case "ratingLessThan":      return .ratingLessThan(try requireInt())
        case "ratingEquals":        return .ratingEquals(try requireInt())
        case "hasRating":           return .hasRating(try requireBool())
        case "hasLyrics":           return .hasLyrics(try requireBool())
        case "hasReplayGain":       return .hasReplayGain(try requireBool())
        case "isFavorite":          return .isFavorite(try requireBool())
        default:
            throw MCPError.invalidParams("Unknown SmartPlaylistRule type '\(type)'.")
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
#endif
