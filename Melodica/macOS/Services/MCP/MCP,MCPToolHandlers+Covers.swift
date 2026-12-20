// MCP,MCPToolHandlers+Covers.swift
// Implementations for cover artwork read/write, cover preset groups, batch application, and cover auditing MCP tools.

#if os(macOS)
import Foundation
import ImageIO
import CryptoKit
import UniformTypeIdentifiers
import AppKit

@MainActor
enum MCPToolHandlersCovers {

    // MARK: - Image Inspection & Processing Helpers

    private struct InspectedImage {
        let format: String
        let mimeType: String
        let width: Int
        let height: Int
        let sizeBytes: Int
        let sha256: String
        let isCorrupt: Bool
    }

    private struct GroupCoverRef {
        let groupID: String
        let groupName: String
        let coverID: String
        let coverName: String
        let path: String
    }

    private struct ResolvedTarget {
        let targetType: String
        let targetID: String
        let resolvedName: String
        let artworkType: UserArtworkManager.ArtworkType
        let track: Track?
        let tracksInTarget: [Track]
        let confirmPaths: [String]
        let confirmPlaylists: [String]
    }

    private static let validTargetTypes: Set<String> = [
        "track", "album", "artist", "genre", "playlist", "smart_playlist"
    ]

    private static func inspectImage(data: Data) -> InspectedImage {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0,
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return InspectedImage(
                format: "unknown",
                mimeType: "application/octet-stream",
                width: 0,
                height: 0,
                sizeBytes: data.count,
                sha256: hash,
                isCorrupt: true
            )
        }

        let utiString = (CGImageSourceGetType(src) as String?) ?? ""
        let (fmt, mime): (String, String) = {
            let lower = utiString.lowercased()
            if lower.contains("png") { return ("png", "image/png") }
            if lower.contains("webp") { return ("webp", "image/webp") }
            if lower.contains("heic") { return ("heic", "image/heic") }
            if lower.contains("tiff") { return ("tiff", "image/tiff") }
            if lower.contains("gif") { return ("gif", "image/gif") }
            return ("jpeg", "image/jpeg")
        }()

        return InspectedImage(
            format: fmt,
            mimeType: mime,
            width: cg.width,
            height: cg.height,
            sizeBytes: data.count,
            sha256: hash,
            isCorrupt: cg.width <= 0 || cg.height <= 0
        )
    }

    private static func encodeImageForDelivery(data: Data, maxDimension: Int) -> (data: Data, mimeType: String)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0 else {
            return nil
        }

        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let origWidth = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let origHeight = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let origMax = max(origWidth, origHeight)

        let cgImage: CGImage?
        if origMax > maxDimension || origMax == 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }

        guard let cg = cgImage else { return nil }
        let uti = (CGImageSourceGetType(src) as String?)?.lowercased() ?? ""
        let isPNG = uti.contains("png") && origMax <= maxDimension && data.count <= 1_500_000
        let targetUTType: String = isPNG ? UTType.png.identifier : UTType.jpeg.identifier
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, targetUTType as CFString, 1, nil) else {
            return nil
        }
        let destProps: [CFString: Any] = isPNG ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(dest, cg, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (outData as Data, isPNG ? "image/png" : "image/jpeg")
    }

    private static func groupCoverHashIndex() -> [String: GroupCoverRef] {
        var map: [String: GroupCoverRef] = [:]
        let pm = ArtworkPresetManager.shared
        for group in pm.groups {
            for storedPath in group.artworkPaths {
                let resolved = pm.resolvedURL(for: storedPath)
                guard let data = try? Data(contentsOf: resolved) else { continue }
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let coverID = resolved.deletingPathExtension().lastPathComponent
                map[hash] = GroupCoverRef(
                    groupID: group.id.uuidString,
                    groupName: group.name,
                    coverID: coverID,
                    coverName: group.label(for: storedPath),
                    path: resolved.path
                )
            }
        }
        return map
    }

    // MARK: - Target Resolution

    private static func resolveTarget(
        targetType: String,
        targetID: String,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> ResolvedTarget {
        guard validTargetTypes.contains(targetType) else {
            throw MCPError.invalidParams("Invalid target_type '\(targetType)'. Allowed: track, album, artist, genre, playlist, smart_playlist.")
        }
        let trimmed = targetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.invalidParams("'target_id' cannot be empty.")
        }

        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)

        switch targetType {
        case "track":
            let track = try MCPToolRegistry.resolveVisibleTrack(ref: trimmed, libraryVM: libraryVM, policy: policy)
            return ResolvedTarget(
                targetType: "track",
                targetID: track.id.uuidString,
                resolvedName: track.title,
                artworkType: .track(UserArtworkManager.trackArtworkKey(for: track)),
                track: track,
                tracksInTarget: [track],
                confirmPaths: [track.url.path],
                confirmPlaylists: []
            )

        case "album":
            let matching = visibleTracks.filter { $0.album.caseInsensitiveCompare(trimmed) == .orderedSame }
            guard let first = matching.first else {
                throw MCPError.invalidParams("Album '\(trimmed)' not found in visible library.")
            }
            return ResolvedTarget(
                targetType: "album",
                targetID: first.album,
                resolvedName: first.album,
                artworkType: .album(first.album),
                track: nil,
                tracksInTarget: matching,
                confirmPaths: matching.map { $0.url.path },
                confirmPlaylists: []
            )

        case "artist":
            let artists = MCPToolHandlersLibrary.canonicalArtists(from: visibleTracks)
            guard let matchedArtist = artists.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })?.name else {
                throw MCPError.invalidParams("Artist '\(trimmed)' not found in visible library.")
            }
            let matchingTracks = visibleTracks.filter {
                $0.artist.lowercased().contains(matchedArtist.lowercased()) ||
                ($0.albumArtist?.lowercased().contains(matchedArtist.lowercased()) ?? false)
            }
            return ResolvedTarget(
                targetType: "artist",
                targetID: matchedArtist,
                resolvedName: matchedArtist,
                artworkType: .artist(matchedArtist),
                track: nil,
                tracksInTarget: matchingTracks,
                confirmPaths: [],
                confirmPlaylists: []
            )

        case "genre":
            let genres = MCPToolHandlersLibrary.canonicalGenres(from: visibleTracks)
            guard let matchedGenre = genres.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })?.name else {
                throw MCPError.invalidParams("Genre '\(trimmed)' not found in visible library.")
            }
            let matchingTracks = visibleTracks.filter {
                ($0.genre ?? "")
                    .components(separatedBy: CharacterSet(charactersIn: "/,&;"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .contains(matchedGenre.lowercased())
            }
            return ResolvedTarget(
                targetType: "genre",
                targetID: matchedGenre,
                resolvedName: matchedGenre,
                artworkType: .genre(matchedGenre),
                track: nil,
                tracksInTarget: matchingTracks,
                confirmPaths: [],
                confirmPlaylists: []
            )

        case "playlist":
            guard policy.isPlaylistVisible(name: trimmed) else {
                throw MCPError.permissionDenied("Playlist '\(trimmed)' is blocked by privacy rules.")
            }
            guard let pl = libraryVM.playlists.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
                throw MCPError.invalidParams("Playlist '\(trimmed)' not found.")
            }
            let tracks = pl.tracks.filter { policy.isTrackVisible($0) }
            return ResolvedTarget(
                targetType: "playlist",
                targetID: pl.name,
                resolvedName: pl.name,
                artworkType: .playlist(pl.name),
                track: nil,
                tracksInTarget: tracks,
                confirmPaths: [],
                confirmPlaylists: [pl.name]
            )

        case "smart_playlist":
            let vm = SmartPlaylistViewModel.shared
            guard let sp = vm.playlists.first(where: {
                $0.id.uuidString == trimmed || $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
            }) else {
                throw MCPError.invalidParams("Smart playlist '\(trimmed)' not found.")
            }
            guard policy.isPlaylistVisible(name: sp.name) else {
                throw MCPError.permissionDenied("Smart playlist '\(sp.name)' is blocked by privacy rules.")
            }
            let favPaths = Set(playerVM.favorites.map { $0.url.path })
            let tracks = vm.tracks(for: sp, library: visibleTracks, favoriteURLs: favPaths, useCache: false)
            return ResolvedTarget(
                targetType: "smart_playlist",
                targetID: sp.id.uuidString,
                resolvedName: sp.name,
                artworkType: .smartPlaylist(sp.id),
                track: nil,
                tracksInTarget: tracks,
                confirmPaths: [],
                confirmPlaylists: [sp.name]
            )

        default:
            throw MCPError.invalidParams("Unsupported target_type '\(targetType)'.")
        }
    }

    private static func readEmbeddedDataForTrack(
        _ track: Track,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        allowDiskTagRead: Bool
    ) async -> Data? {
        guard !policy.isTrackMetadataOnly(track) else { return nil }
        if track.cueStartTime == nil, allowDiskTagRead {
            let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
            let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
            let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
            let tags = try? await MetadataWriter.readTags(from: track.url)
            if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
            if let coverData = tags?.coverData {
                return coverData
            }
        }
        if let cachedURL = MetadataReader.cachedArtworkURL(for: track.url),
           let data = try? Data(contentsOf: cachedURL) {
            return data
        }
        return nil
    }

    private static func resolveCoverPayload(
        for target: ResolvedTarget,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        groupIndex: [String: GroupCoverRef],
        readEmbeddedFromFile: Bool
    ) async -> (source: String, data: Data?, inspected: InspectedImage?, matchedGroup: GroupCoverRef?, hasFallbackCover: Bool) {
        if let customURL = UserArtworkManager.imageURL(for: target.artworkType),
           let data = try? Data(contentsOf: customURL) {
            let inspected = inspectImage(data: data)
            let groupMatch = groupIndex[inspected.sha256]
            let src = groupMatch != nil ? "group" : "custom"
            return (src, data, inspected, groupMatch, false)
        }

        if target.targetType == "track", let track = target.track {
            if let data = await readEmbeddedDataForTrack(track, policy: policy, libraryVM: libraryVM, allowDiskTagRead: readEmbeddedFromFile) {
                let inspected = inspectImage(data: data)
                return ("embedded", data, inspected, nil, false)
            }
            if let albumURL = UserArtworkManager.imageURL(for: .album(track.album)),
               let data = try? Data(contentsOf: albumURL) {
                let inspected = inspectImage(data: data)
                let groupMatch = groupIndex[inspected.sha256]
                return ("album_fallback", data, inspected, groupMatch, true)
            }
            return ("none", nil, nil, nil, false)
        }

        if target.targetType == "album" {
            for t in target.tracksInTarget {
                if let customTrack = UserArtworkManager.imageURL(for: .track(UserArtworkManager.trackArtworkKey(for: t))),
                   let data = try? Data(contentsOf: customTrack) {
                    let inspected = inspectImage(data: data)
                    let groupMatch = groupIndex[inspected.sha256]
                    return ("embedded", data, inspected, groupMatch, true)
                }
                if let embedded = await readEmbeddedDataForTrack(t, policy: policy, libraryVM: libraryVM, allowDiskTagRead: readEmbeddedFromFile) {
                    let inspected = inspectImage(data: embedded)
                    return ("embedded", embedded, inspected, nil, false)
                }
            }
            return ("none", nil, nil, nil, false)
        }

        // For artist / genre / playlist / smart_playlist, report `none` if no custom cover is set,
        // and indicate whether a fallback cover exists on any member track.
        let hasFallback = target.tracksInTarget.contains { t in
            t.albumArtURL != nil ||
            MetadataReader.cachedArtworkURL(for: t.url) != nil ||
            UserArtworkManager.imageURL(for: .track(UserArtworkManager.trackArtworkKey(for: t))) != nil ||
            UserArtworkManager.imageURL(for: .album(t.album)) != nil
        }
        return ("none", nil, nil, nil, hasFallback)
    }

    private static func buildCoverInfoJSON(
        for target: ResolvedTarget,
        source: String,
        inspected: InspectedImage?,
        matchedGroup: GroupCoverRef?,
        hasFallbackCover: Bool
    ) -> MCPJSONValue {
        var obj: [String: MCPJSONValue] = [
            "target_type": .string(target.targetType),
            "target_id": .string(target.targetID),
            "resolved_name": .string(target.resolvedName),
            "has_cover": .bool(inspected != nil),
            "source": .string(source),
            "has_fallback_cover": .bool(hasFallbackCover)
        ]
        if let inspected {
            obj["format"] = .string(inspected.format)
            obj["mime_type"] = .string(inspected.mimeType)
            obj["width"] = .int(inspected.width)
            obj["height"] = .int(inspected.height)
            obj["size_bytes"] = .int(inspected.sizeBytes)
            obj["sha256"] = .string(inspected.sha256)
            obj["is_corrupt"] = .bool(inspected.isCorrupt)
        } else {
            obj["is_corrupt"] = .bool(false)
        }
        if let matchedGroup {
            obj["matched_group_id"] = .string(matchedGroup.groupID)
            obj["matched_group_name"] = .string(matchedGroup.groupName)
            obj["matched_cover_id"] = .string(matchedGroup.coverID)
            obj["matched_cover_name"] = .string(matchedGroup.coverName)
        }
        return .object(obj)
    }

    // MARK: - Consolidated v2 Entry Points

    static func getCovers(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPToolCallOutcome {
        guard let mode = args["mode"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: mode ('info', 'image', or 'groups').")
        }
        switch mode {
        case "info":
            if args["targets"] != nil {
                return .json(try await getCoversInfo(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
            } else {
                return .json(try await getCoverInfo(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
            }
        case "image":
            return try await getCover(args: args, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "groups":
            return .json(try listCoverGroups(args: args))
        default:
            throw MCPError.invalidParams("Invalid mode '\(mode)'. Allowed: info, image, groups.")
        }
    }

    static func manageCovers(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action ('set' or 'clear').")
        }
        switch action {
        case "set":
            if args["items"] != nil {
                return try await setCovers(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
            } else {
                return try await setCover(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
            }
        case "clear":
            if let targetsArr = args["targets"]?.arrayValue, !targetsArr.isEmpty {
                return try await clearCoversBatch(rawTargets: targetsArr, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
            } else {
                return try await clearCover(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
            }
        default:
            throw MCPError.invalidParams("Invalid action '\(action)'. Allowed: set, clear.")
        }
    }

    static func manageCoverGroups(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let action = args["action"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: action.")
        }
        switch action {
        case "create":
            return try createCoverGroup(args: args, config: config)
        case "rename":
            return try renameCoverGroup(args: args, config: config)
        case "delete":
            return try await deleteCoverGroup(args: args, def: def, policy: policy, config: config)
        case "add_covers":
            return try addGroupCovers(args: args, config: config, policy: policy, libraryVM: libraryVM)
        case "remove_cover":
            return try removeGroupCover(args: args, config: config)
        case "assign_cover":
            return try await assignGroupCover(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        case "apply_group":
            return try await applyCoverGroup(args: args, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM)
        default:
            throw MCPError.invalidParams("Invalid action '\(action)'. Allowed: create, rename, delete, add_covers, remove_cover, assign_cover, apply_group.")
        }
    }

    private static func clearCoversBatch(
        rawTargets: [MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard rawTargets.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 targets can be cleared in a single call.")
        }

        struct PreparedClear {
            let targetType: String
            let targetID: String
            let storage: String
            var target: ResolvedTarget?
            var validationError: String?
        }

        var prepared: [PreparedClear] = []
        var needsDiskPerm = false
        var allConfirmPaths: [String] = []
        var allConfirmPlaylists: [String] = []

        for raw in rawTargets {
            guard let obj = raw.objectValue,
                  let tType = obj["target_type"]?.stringValue,
                  let tID = obj["target_id"]?.stringValue else {
                throw MCPError.invalidParams("Each entry in 'targets' requires 'target_type' and 'target_id'.")
            }
            var item = PreparedClear(targetType: tType, targetID: tID, storage: "app", target: nil, validationError: nil)
            do {
                let storage = try parseCoverStorage(obj["storage"]?.stringValue, targetType: tType)
                let resolved = try resolveTarget(targetType: tType, targetID: tID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
                if storage == "file" {
                    guard config.allowTagDiskWrites else {
                        throw MCPError.permissionDenied("Removing embedded cover artwork from audio files on disk is disabled in MCP Bridge Permissions.")
                    }
                    for t in resolved.tracksInTarget {
                        guard t.cueStartTime == nil else {
                            throw MCPError.invalidParams("Cannot modify embedded cover for virtual CUE track '\(t.title)'.")
                        }
                        guard policy.canWriteToPath(t.url.path) else {
                            throw MCPError.permissionDenied("File '\(t.url.path)' is not writable under current Privacy & Path Scope rules.")
                        }
                    }
                    needsDiskPerm = true
                    allConfirmPaths.append(contentsOf: resolved.tracksInTarget.map(\.url.path))
                } else {
                    allConfirmPaths.append(contentsOf: resolved.confirmPaths)
                    allConfirmPlaylists.append(contentsOf: resolved.confirmPlaylists)
                }
                item = PreparedClear(targetType: tType, targetID: tID, storage: storage, target: resolved, validationError: nil)
            } catch let err as MCPError {
                item.validationError = err.message
            }
            prepared.append(item)
        }

        let validItems = prepared.filter { $0.validationError == nil && $0.target != nil }
        if !validItems.isEmpty {
            var reasons = policy.confirmationReasons(for: def, targetPaths: allConfirmPaths, targetPlaylists: allConfirmPlaylists)
            if needsDiskPerm && policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: needsDiskPerm ? "Batch Clear Cover Artworks (Includes Disk Writes)" : "Batch Clear Custom Cover Artworks",
                    summary: "Clear cover artwork for \(validItems.count) target(s).",
                    details: validItems.prefix(8).compactMap { $0.target.map { "\($0.targetType): \($0.resolvedName)" } },
                    reasons: uniqueReasons
                )
            }

            if config.autoCaptureRecoverySnapshots {
                var entries: [MCPCoverSnapshotEntry] = []
                for item in validItems {
                    guard let target = item.target else { continue }
                    if item.storage == "file" {
                        for t in target.tracksInTarget {
                            entries.append(await captureSnapshotEntryForTarget(target, storage: "file", track: t, policy: policy, libraryVM: libraryVM))
                        }
                    } else {
                        entries.append(await captureSnapshotEntryForTarget(target, storage: "app", track: target.track, policy: policy, libraryVM: libraryVM))
                    }
                }
                MCPRecoveryStore.shared.captureSnapshot(
                    toolName: def.name,
                    kind: .covers,
                    summary: "Before batch clearing covers for \(validItems.count) target(s)",
                    targetCount: entries.count,
                    payload: .covers(entries)
                )
            }
        }

        var results: [MCPJSONValue] = []
        var clearedCount = 0
        for item in prepared {
            if let errMsg = item.validationError {
                results.append(.object([
                    "target_type": .string(item.targetType),
                    "target_id": .string(item.targetID),
                    "status": .string("error"),
                    "error": .string(errMsg)
                ]))
                continue
            }
            guard let target = item.target else { continue }
            do {
                if item.storage == "file" {
                    for t in target.tracksInTarget {
                        let folderURL = libraryVM.watchedFolders.first(where: { t.url.path.hasPrefix($0.url.path) })?.url
                        let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                        let startedFile = SecurityScopeManager.shared.startAccessing(t.url)
                        let currentTags = try await MetadataWriter.readTags(from: t.url)
                        let payload = TagEditPayload(
                            title: currentTags.title,
                            artist: currentTags.artist,
                            album: currentTags.album,
                            albumArtist: currentTags.albumArtist,
                            year: currentTags.year,
                            genre: currentTags.genre,
                            trackNumber: currentTags.trackNumber,
                            coverChange: .remove,
                            targetID3Version: currentTags.id3Version
                        )
                        let writeResult = await MetadataWriter.writeTagsAsync(payload, to: t.url)
                        if startedFile { SecurityScopeManager.shared.stopAccessing(t.url) }
                        if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
                        if case .failure(let err) = writeResult {
                            throw MCPError.executionFailed("Failed to remove embedded cover from '\(t.fileName)': \(err.localizedDescription)")
                        }
                        MetadataReader.invalidateCachedArtwork(for: t.url)
                        let fallbackArt = await MetadataReader.enrichArtwork(for: t)
                        libraryVM.applyTrackAlbumArtURL(fallbackArt, for: t, playerVM: playerVM)
                    }
                } else {
                    UserArtworkManager.delete(for: target.artworkType)
                    if target.targetType == "track", let track = target.track {
                        MetadataReader.invalidateCachedArtwork(for: track.url)
                        let fallbackArt = await MetadataReader.enrichArtwork(for: track)
                        libraryVM.applyTrackAlbumArtURL(fallbackArt, for: track, playerVM: playerVM)
                    } else if target.targetType == "album" {
                        for t in target.tracksInTarget {
                            MetadataReader.invalidateCachedArtwork(for: t.url)
                            let fallbackArt = await MetadataReader.enrichArtwork(for: t)
                            libraryVM.applyTrackAlbumArtURL(fallbackArt, for: t, playerVM: playerVM)
                        }
                    }
                }
                clearedCount += 1
                results.append(.object([
                    "target_type": .string(target.targetType),
                    "target_id": .string(target.targetID),
                    "storage": .string(item.storage),
                    "status": .string("cleared")
                ]))
            } catch let err as MCPError {
                results.append(.object([
                    "target_type": .string(target.targetType),
                    "target_id": .string(target.targetID),
                    "status": .string("error"),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(prepared.count),
            "cleared_count": .int(clearedCount),
            "error_count": .int(prepared.count - clearedCount),
            "results": .array(results)
        ])
    }

    private static func renameCoverGroup(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let newName = args["new_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty else {
            throw MCPError.invalidParams("Action 'rename' requires non-empty 'id_or_name' and 'new_name'.")
        }
        let group = try resolveGroup(key: key)
        let pm = ArtworkPresetManager.shared
        guard !pm.groups.contains(where: { $0.id != group.id && $0.name.caseInsensitiveCompare(newName) == .orderedSame }) else {
            throw MCPError.invalidParams("A cover group named '\(newName)' already exists.")
        }
        if config.autoCaptureRecoverySnapshots, let groupsJSON = try? JSONEncoder().encode(pm.groups) {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "manage_cover_groups",
                kind: .coverGroups,
                summary: "Before renaming cover group '\(group.name)' -> '\(newName)'",
                targetCount: 1,
                payload: .coverGroups(MCPCoverGroupSnapshot(groupsJSON: groupsJSON, blobFolderName: nil))
            )
        }
        let oldName = group.name
        pm.renameGroup(group, to: newName)
        return .object([
            "renamed": .bool(true),
            "id": .string(group.id.uuidString),
            "old_name": .string(oldName),
            "new_name": .string(newName)
        ])
    }

    private static func removeGroupCover(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let groupKey = args["group_id_or_name"]?.stringValue,
              let coverRef = args["cover_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !coverRef.isEmpty else {
            throw MCPError.invalidParams("Action 'remove_cover' requires 'group_id_or_name' and 'cover_id'.")
        }
        let group = try resolveGroup(key: groupKey)
        let pm = ArtworkPresetManager.shared

        var matchedStored: String? = nil
        if let idx = Int(coverRef), idx >= 0 && idx < group.artworkPaths.count {
            matchedStored = group.artworkPaths[idx]
        }
        if matchedStored == nil {
            matchedStored = group.artworkPaths.first { stored in
                pm.resolvedURL(for: stored).deletingPathExtension().lastPathComponent.caseInsensitiveCompare(coverRef) == .orderedSame
            }
        }
        if matchedStored == nil {
            matchedStored = group.artworkPaths.first { stored in
                group.label(for: stored).caseInsensitiveCompare(coverRef) == .orderedSame
            }
        }
        guard let stored = matchedStored else {
            throw MCPError.invalidParams("Cover '\(coverRef)' not found in group '\(group.name)'.")
        }

        let resolvedURL = pm.resolvedURL(for: stored)
        let coverID = resolvedURL.deletingPathExtension().lastPathComponent
        let coverLabel = group.label(for: stored)

        if config.autoCaptureRecoverySnapshots, let groupsJSON = try? JSONEncoder().encode(pm.groups) {
            let blobFolder = MCPRecoveryStore.shared.archiveCoverGroupFiles(for: [group])
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "manage_cover_groups",
                kind: .coverGroups,
                summary: "Before removing cover '\(coverLabel)' from group '\(group.name)'",
                targetCount: 1,
                payload: .coverGroups(MCPCoverGroupSnapshot(groupsJSON: groupsJSON, blobFolderName: blobFolder))
            )
        }

        pm.removeArtwork(stored, from: group)
        let remaining = pm.groups.first(where: { $0.id == group.id })?.artworkPaths.count ?? 0
        return .object([
            "removed": .bool(true),
            "group_id": .string(group.id.uuidString),
            "group_name": .string(group.name),
            "removed_cover_id": .string(coverID),
            "removed_cover_name": .string(coverLabel),
            "remaining_count": .int(remaining)
        ])
    }

    // MARK: - 1-3: Cover Reading

    static func getCoverInfo(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let targetType = args["target_type"]?.stringValue,
              let targetID = args["target_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: target_type, target_id")
        }
        let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        let groupIndex = groupCoverHashIndex()
        let resolved = await resolveCoverPayload(
            for: target,
            policy: policy,
            libraryVM: libraryVM,
            groupIndex: groupIndex,
            readEmbeddedFromFile: true
        )
        return buildCoverInfoJSON(
            for: target,
            source: resolved.source,
            inspected: resolved.inspected,
            matchedGroup: resolved.matchedGroup,
            hasFallbackCover: resolved.hasFallbackCover
        )
    }

    static func getCover(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPToolCallOutcome {
        guard let targetType = args["target_type"]?.stringValue,
              let targetID = args["target_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: target_type, target_id")
        }
        let maxDimension = try MCPToolHandlersLibrary.validateIntParam(
            args["max_dimension"],
            name: "max_dimension",
            defaultValue: 512,
            min: 64,
            max: 2048
        )
        let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        let groupIndex = groupCoverHashIndex()
        let resolved = await resolveCoverPayload(
            for: target,
            policy: policy,
            libraryVM: libraryVM,
            groupIndex: groupIndex,
            readEmbeddedFromFile: true
        )
        let meta = buildCoverInfoJSON(
            for: target,
            source: resolved.source,
            inspected: resolved.inspected,
            matchedGroup: resolved.matchedGroup,
            hasFallbackCover: resolved.hasFallbackCover
        )
        guard let rawData = resolved.data,
              let delivered = encodeImageForDelivery(data: rawData, maxDimension: maxDimension) else {
            return .json(meta)
        }
        return .jsonWithImage(meta, imageData: delivered.data, mimeType: delivered.mimeType)
    }

    static func getCoversInfo(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let targetsArr = args["targets"]?.arrayValue, !targetsArr.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty array argument: targets")
        }
        guard targetsArr.count <= 50 else {
            throw MCPError.invalidParams("Maximum 50 targets can be inspected in a single get_covers_info call (got \(targetsArr.count)).")
        }

        let groupIndex = groupCoverHashIndex()
        var items: [MCPJSONValue] = []
        var errors: [MCPJSONValue] = []

        for (idx, item) in targetsArr.enumerated() {
            guard let obj = item.objectValue,
                  let targetType = obj["target_type"]?.stringValue,
                  let targetID = obj["target_id"]?.stringValue else {
                errors.append(.object([
                    "index": .int(idx),
                    "error": .string("Each entry in 'targets' requires 'target_type' and 'target_id'.")
                ]))
                continue
            }
            do {
                let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
                let resolved = await resolveCoverPayload(
                    for: target,
                    policy: policy,
                    libraryVM: libraryVM,
                    groupIndex: groupIndex,
                    readEmbeddedFromFile: true
                )
                items.append(buildCoverInfoJSON(
                    for: target,
                    source: resolved.source,
                    inspected: resolved.inspected,
                    matchedGroup: resolved.matchedGroup,
                    hasFallbackCover: resolved.hasFallbackCover
                ))
            } catch let err as MCPError {
                errors.append(.object([
                    "index": .int(idx),
                    "target_type": .string(targetType),
                    "target_id": .string(targetID),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(targetsArr.count),
            "found_count": .int(items.count),
            "error_count": .int(errors.count),
            "items": .array(items),
            "errors": .array(errors)
        ])
    }

    // MARK: - 4-6: Cover Writing & Clearing

    private static func readAndValidateExternalImage(
        rawPath: String,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> (url: URL, data: Data, inspected: InspectedImage) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.invalidParams("'image_path' cannot be empty.")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard policy.isPathReadableForExternalFile(url.path) else {
            throw MCPError.permissionDenied("Image path '\(url.path)' is outside authorized readable folders or blocked by privacy rules.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPError.invalidParams("Image file not found at '\(url.path)'.")
        }

        let watchedFolder = libraryVM.watchedFolders.first(where: { url.path.hasPrefix($0.url.path) })?.url
        let startedFolder = watchedFolder.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedFile = SecurityScopeManager.shared.startAccessing(url)
        let data = try? Data(contentsOf: url)
        if startedFile { SecurityScopeManager.shared.stopAccessing(url) }
        if let watchedFolder, startedFolder { SecurityScopeManager.shared.stopAccessing(watchedFolder) }

        guard let data, !data.isEmpty else {
            throw MCPError.invalidParams("Unable to read image file '\(url.lastPathComponent)'.")
        }
        let inspected = inspectImage(data: data)
        guard !inspected.isCorrupt else {
            throw MCPError.invalidParams("File '\(url.lastPathComponent)' is not a valid image.")
        }
        return (url, data, inspected)
    }

    private static func parseCoverStorage(_ raw: String?, targetType: String) throws -> String {
        let storage = raw ?? "app"
        guard storage == "app" || storage == "file" else {
            throw MCPError.invalidParams("Invalid storage '\(storage)'. Allowed: 'app', 'file'.")
        }
        if storage == "file" && targetType != "track" && targetType != "album" {
            throw MCPError.invalidParams("storage='file' is only supported for target_type 'track' or 'album'.")
        }
        return storage
    }

    private static func parseCoverFormat(_ raw: String?) throws -> CoverFormat {
        guard let raw else { return .jpeg }
        switch raw.lowercased() {
        case "jpeg", "jpg": return .jpeg
        case "png": return .png
        default:
            throw MCPError.invalidParams("Invalid format '\(raw)'. Allowed: 'jpeg', 'png'.")
        }
    }

    private static func captureSnapshotEntryForTarget(
        _ target: ResolvedTarget,
        storage: String,
        track: Track?,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async -> MCPCoverSnapshotEntry {
        if storage == "file", let track {
            let prevData = await readEmbeddedDataForTrack(track, policy: policy, libraryVM: libraryVM, allowDiskTagRead: true)
            let prevMime = prevData.map { inspectImage(data: $0).mimeType }
            return MCPCoverSnapshotEntry(
                targetType: "track",
                targetID: track.id.uuidString,
                storage: "file",
                trackFilePath: track.url.path,
                existedBefore: prevData != nil,
                previousImageData: prevData,
                previousMimeType: prevMime
            )
        } else {
            let prevURL = UserArtworkManager.imageURL(for: target.artworkType)
            let prevData = prevURL.flatMap { try? Data(contentsOf: $0) }
            let prevMime = prevData.map { inspectImage(data: $0).mimeType }
            return MCPCoverSnapshotEntry(
                targetType: target.targetType,
                targetID: target.targetID,
                storage: "app",
                trackFilePath: target.track?.url.path,
                existedBefore: prevData != nil,
                previousImageData: prevData,
                previousMimeType: prevMime
            )
        }
    }

    private static func applyCoverToResolvedTarget(
        _ target: ResolvedTarget,
        storage: String,
        processedData: Data,
        format: CoverFormat,
        maxDimension: Int?,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws {
        if storage == "file" {
            let diskTracks = target.tracksInTarget
            for track in diskTracks {
                let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
                let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
                let currentTags = try await MetadataWriter.readTags(from: track.url)
                let payload = TagEditPayload(
                    title: currentTags.title,
                    artist: currentTags.artist,
                    album: currentTags.album,
                    albumArtist: currentTags.albumArtist,
                    year: currentTags.year,
                    genre: currentTags.genre,
                    trackNumber: currentTags.trackNumber,
                    coverChange: .replace(data: processedData, format: format, maxDimension: maxDimension),
                    targetID3Version: currentTags.id3Version
                )
                let writeResult = await MetadataWriter.writeTagsAsync(payload, to: track.url)
                if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }

                if case .failure(let err) = writeResult {
                    throw MCPError.executionFailed("Failed to embed cover into '\(track.fileName)': \(err.localizedDescription)")
                }
                MetadataReader.invalidateCachedArtwork(for: track.url)
                let newArtURL = await MetadataReader.enrichArtwork(for: track)
                libraryVM.applyTrackAlbumArtURL(newArtURL, for: track, playerVM: playerVM)
            }
        } else {
            guard let finalData = MetadataWriter.processCoverImage(data: processedData, format: format, maxDimension: maxDimension) ?? Optional(processedData) else {
                throw MCPError.executionFailed("Failed to process cover image.")
            }
            guard let savedURL = UserArtworkManager.saveData(finalData, for: target.artworkType) else {
                throw MCPError.executionFailed("Failed to save custom cover artwork.")
            }
            if target.targetType == "track", let track = target.track {
                libraryVM.applyTrackAlbumArtURL(savedURL, for: track, playerVM: playerVM)
            } else if target.targetType == "album" {
                for t in target.tracksInTarget {
                    if UserArtworkManager.imageURL(for: .track(UserArtworkManager.trackArtworkKey(for: t))) == nil {
                        libraryVM.applyTrackAlbumArtURL(savedURL, for: t, playerVM: playerVM)
                    }
                }
            }
        }
    }

    static func setCover(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let targetType = args["target_type"]?.stringValue,
              let targetID = args["target_id"]?.stringValue,
              let imagePath = args["image_path"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: target_type, target_id, image_path")
        }
        let storage = try parseCoverStorage(args["storage"]?.stringValue, targetType: targetType)
        let format = try parseCoverFormat(args["format"]?.stringValue)
        let maxDimension: Int? = args["max_dimension"] == nil
            ? nil
            : try MCPToolHandlersLibrary.validateIntParam(args["max_dimension"], name: "max_dimension", defaultValue: 1024, min: 64, max: 4096)

        let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        let sourceImg = try readAndValidateExternalImage(rawPath: imagePath, policy: policy, libraryVM: libraryVM)

        if storage == "file" {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Writing cover artwork to audio files on disk is disabled in MCP Bridge Permissions.")
            }
            for t in target.tracksInTarget {
                guard t.cueStartTime == nil else {
                    throw MCPError.invalidParams("Cannot embed cover into virtual CUE track '\(t.title)'.")
                }
                guard policy.canWriteToPath(t.url.path) else {
                    throw MCPError.permissionDenied("File '\(t.url.path)' is not writable under current Privacy & Path Scope rules.")
                }
            }
            var reasons: [String] = []
            if policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            reasons.append(contentsOf: policy.confirmationReasons(for: def, targetPaths: target.tracksInTarget.map(\.url.path)))
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Embed Cover Art into Audio File(s)",
                    summary: "Write cover '\(sourceImg.url.lastPathComponent)' into \(target.tracksInTarget.count) file(s) for '\(target.resolvedName)'.",
                    details: target.tracksInTarget.prefix(8).map(\.url.path),
                    reasons: uniqueReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Set Custom Cover Artwork",
                summary: "Set cover '\(sourceImg.url.lastPathComponent)' for \(target.targetType) '\(target.resolvedName)'.",
                details: [sourceImg.url.path],
                targetPaths: target.confirmPaths + [sourceImg.url.path],
                targetPlaylists: target.confirmPlaylists
            )
        }

        if config.autoCaptureRecoverySnapshots {
            var entries: [MCPCoverSnapshotEntry] = []
            if storage == "file" {
                for t in target.tracksInTarget {
                    entries.append(await captureSnapshotEntryForTarget(target, storage: "file", track: t, policy: policy, libraryVM: libraryVM))
                }
            } else {
                entries.append(await captureSnapshotEntryForTarget(target, storage: "app", track: target.track, policy: policy, libraryVM: libraryVM))
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .covers,
                summary: "Before setting cover (\(storage)) for \(target.targetType) '\(target.resolvedName)'",
                targetCount: entries.count,
                payload: .covers(entries)
            )
        }

        try await applyCoverToResolvedTarget(
            target,
            storage: storage,
            processedData: sourceImg.data,
            format: format,
            maxDimension: maxDimension,
            libraryVM: libraryVM,
            playerVM: playerVM
        )

        let updatedInfo = await resolveCoverPayload(
            for: target,
            policy: policy,
            libraryVM: libraryVM,
            groupIndex: groupCoverHashIndex(),
            readEmbeddedFromFile: storage == "file"
        )
        return .object([
            "updated": .bool(true),
            "storage": .string(storage),
            "cover": buildCoverInfoJSON(
                for: target,
                source: updatedInfo.source,
                inspected: updatedInfo.inspected,
                matchedGroup: updatedInfo.matchedGroup,
                hasFallbackCover: updatedInfo.hasFallbackCover
            )
        ])
    }

    static func setCovers(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let itemsArr = args["items"]?.arrayValue, !itemsArr.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty array argument: items")
        }
        guard itemsArr.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 covers can be updated in a single set_covers call (got \(itemsArr.count)).")
        }

        struct PreparedCoverItem {
            let index: Int
            let targetType: String
            let targetID: String
            let target: ResolvedTarget?
            let storage: String
            let imageData: Data?
            let format: CoverFormat
            let maxDimension: Int?
            let validationError: String?
        }

        var prepared: [PreparedCoverItem] = []
        var needsDiskPerm = false
        var allConfirmPaths: [String] = []
        var allConfirmPlaylists: [String] = []

        for (idx, rawItem) in itemsArr.enumerated() {
            guard let obj = rawItem.objectValue,
                  let targetType = obj["target_type"]?.stringValue,
                  let targetID = obj["target_id"]?.stringValue,
                  let imagePath = obj["image_path"]?.stringValue else {
                prepared.append(PreparedCoverItem(
                    index: idx,
                    targetType: rawItem.objectValue?["target_type"]?.stringValue ?? "",
                    targetID: rawItem.objectValue?["target_id"]?.stringValue ?? "",
                    target: nil,
                    storage: "app",
                    imageData: nil,
                    format: .jpeg,
                    maxDimension: nil,
                    validationError: "Each entry requires 'target_type', 'target_id', and 'image_path'."
                ))
                continue
            }

            do {
                let storage = try parseCoverStorage(obj["storage"]?.stringValue, targetType: targetType)
                let format = try parseCoverFormat(obj["format"]?.stringValue)
                let maxDim: Int? = obj["max_dimension"] == nil
                    ? nil
                    : try MCPToolHandlersLibrary.validateIntParam(obj["max_dimension"], name: "max_dimension", defaultValue: 1024, min: 64, max: 4096)
                let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
                let sourceImg = try readAndValidateExternalImage(rawPath: imagePath, policy: policy, libraryVM: libraryVM)

                if storage == "file" {
                    needsDiskPerm = true
                    guard config.allowTagDiskWrites else {
                        throw MCPError.permissionDenied("Writing cover artwork to audio files on disk is disabled in MCP Bridge Permissions.")
                    }
                    for t in target.tracksInTarget {
                        guard t.cueStartTime == nil else {
                            throw MCPError.invalidParams("Cannot embed cover into virtual CUE track '\(t.title)'.")
                        }
                        guard policy.canWriteToPath(t.url.path) else {
                            throw MCPError.permissionDenied("File '\(t.url.path)' is not writable under current Privacy & Path Scope rules.")
                        }
                    }
                    allConfirmPaths.append(contentsOf: target.tracksInTarget.map(\.url.path))
                } else {
                    allConfirmPaths.append(contentsOf: target.confirmPaths)
                }
                allConfirmPaths.append(sourceImg.url.path)
                allConfirmPlaylists.append(contentsOf: target.confirmPlaylists)

                prepared.append(PreparedCoverItem(
                    index: idx,
                    targetType: target.targetType,
                    targetID: target.targetID,
                    target: target,
                    storage: storage,
                    imageData: sourceImg.data,
                    format: format,
                    maxDimension: maxDim,
                    validationError: nil
                ))
            } catch let err as MCPError {
                prepared.append(PreparedCoverItem(
                    index: idx,
                    targetType: targetType,
                    targetID: targetID,
                    target: nil,
                    storage: obj["storage"]?.stringValue ?? "app",
                    imageData: nil,
                    format: .jpeg,
                    maxDimension: nil,
                    validationError: err.message
                ))
            }
        }

        let validItems = prepared.filter { $0.validationError == nil && $0.target != nil && $0.imageData != nil }
        if !validItems.isEmpty {
            var reasons = policy.confirmationReasons(for: def, targetPaths: allConfirmPaths, targetPlaylists: allConfirmPlaylists)
            if needsDiskPerm && policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: needsDiskPerm ? "Batch Set Cover Artworks (Includes Disk Writes)" : "Batch Set Custom Cover Artworks",
                    summary: "Update cover artwork for \(validItems.count) target(s).",
                    details: validItems.prefix(8).compactMap { $0.target.map { "\($0.targetType): \($0.resolvedName)" } },
                    reasons: uniqueReasons
                )
            }

            if config.autoCaptureRecoverySnapshots {
                var entries: [MCPCoverSnapshotEntry] = []
                for item in validItems {
                    guard let target = item.target else { continue }
                    if item.storage == "file" {
                        for t in target.tracksInTarget {
                            entries.append(await captureSnapshotEntryForTarget(target, storage: "file", track: t, policy: policy, libraryVM: libraryVM))
                        }
                    } else {
                        entries.append(await captureSnapshotEntryForTarget(target, storage: "app", track: target.track, policy: policy, libraryVM: libraryVM))
                    }
                }
                MCPRecoveryStore.shared.captureSnapshot(
                    toolName: def.name,
                    kind: .covers,
                    summary: "Before batch setting \(validItems.count) cover(s)",
                    targetCount: validItems.count,
                    payload: .covers(entries)
                )
            }
        }

        let groupIndex = groupCoverHashIndex()
        var report: [MCPJSONValue] = []
        var succeeded = 0
        var failed = 0

        for item in prepared {
            if let errMsg = item.validationError {
                failed += 1
                report.append(.object([
                    "index": .int(item.index),
                    "target_type": .string(item.targetType),
                    "target_id": .string(item.targetID),
                    "success": .bool(false),
                    "error": .string(errMsg)
                ]))
                continue
            }
            guard let target = item.target, let imageData = item.imageData else {
                failed += 1
                continue
            }
            do {
                try await applyCoverToResolvedTarget(
                    target,
                    storage: item.storage,
                    processedData: imageData,
                    format: item.format,
                    maxDimension: item.maxDimension,
                    libraryVM: libraryVM,
                    playerVM: playerVM
                )
                let resolved = await resolveCoverPayload(
                    for: target,
                    policy: policy,
                    libraryVM: libraryVM,
                    groupIndex: groupIndex,
                    readEmbeddedFromFile: item.storage == "file"
                )
                succeeded += 1
                report.append(.object([
                    "index": .int(item.index),
                    "target_type": .string(target.targetType),
                    "target_id": .string(target.targetID),
                    "success": .bool(true),
                    "storage": .string(item.storage),
                    "source": .string(resolved.source)
                ]))
            } catch let err as MCPError {
                failed += 1
                report.append(.object([
                    "index": .int(item.index),
                    "target_type": .string(item.targetType),
                    "target_id": .string(item.targetID),
                    "success": .bool(false),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(prepared.count),
            "succeeded_count": .int(succeeded),
            "failed_count": .int(failed),
            "results": .array(report)
        ])
    }

    static func clearCover(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let targetType = args["target_type"]?.stringValue,
              let targetID = args["target_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: target_type, target_id")
        }
        let storage = try parseCoverStorage(args["storage"]?.stringValue, targetType: targetType)
        let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)

        if storage == "file" {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Removing embedded cover artwork from audio files on disk is disabled in MCP Bridge Permissions.")
            }
            for t in target.tracksInTarget {
                guard t.cueStartTime == nil else {
                    throw MCPError.invalidParams("Cannot modify embedded cover for virtual CUE track '\(t.title)'.")
                }
                guard policy.canWriteToPath(t.url.path) else {
                    throw MCPError.permissionDenied("File '\(t.url.path)' is not writable under current Privacy & Path Scope rules.")
                }
            }
            var reasons: [String] = []
            if policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            reasons.append(contentsOf: policy.confirmationReasons(for: def, targetPaths: target.tracksInTarget.map(\.url.path)))
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Remove Embedded Cover Art from File(s)",
                    summary: "Remove embedded cover artwork from \(target.tracksInTarget.count) file(s) for '\(target.resolvedName)'.",
                    details: target.tracksInTarget.prefix(8).map(\.url.path),
                    reasons: uniqueReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Clear Custom Cover Artwork",
                summary: "Clear custom cover for \(target.targetType) '\(target.resolvedName)'.",
                targetPaths: target.confirmPaths,
                targetPlaylists: target.confirmPlaylists
            )
        }

        if config.autoCaptureRecoverySnapshots {
            var entries: [MCPCoverSnapshotEntry] = []
            if storage == "file" {
                for t in target.tracksInTarget {
                    entries.append(await captureSnapshotEntryForTarget(target, storage: "file", track: t, policy: policy, libraryVM: libraryVM))
                }
            } else {
                entries.append(await captureSnapshotEntryForTarget(target, storage: "app", track: target.track, policy: policy, libraryVM: libraryVM))
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .covers,
                summary: "Before clearing cover (\(storage)) for \(target.targetType) '\(target.resolvedName)'",
                targetCount: entries.count,
                payload: .covers(entries)
            )
        }

        if storage == "file" {
            for t in target.tracksInTarget {
                let folderURL = libraryVM.watchedFolders.first(where: { t.url.path.hasPrefix($0.url.path) })?.url
                let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
                let startedFile = SecurityScopeManager.shared.startAccessing(t.url)
                let currentTags = try await MetadataWriter.readTags(from: t.url)
                let payload = TagEditPayload(
                    title: currentTags.title,
                    artist: currentTags.artist,
                    album: currentTags.album,
                    albumArtist: currentTags.albumArtist,
                    year: currentTags.year,
                    genre: currentTags.genre,
                    trackNumber: currentTags.trackNumber,
                    coverChange: .remove,
                    targetID3Version: currentTags.id3Version
                )
                let writeResult = await MetadataWriter.writeTagsAsync(payload, to: t.url)
                if startedFile { SecurityScopeManager.shared.stopAccessing(t.url) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }

                if case .failure(let err) = writeResult {
                    throw MCPError.executionFailed("Failed to remove embedded cover from '\(t.fileName)': \(err.localizedDescription)")
                }
                MetadataReader.invalidateCachedArtwork(for: t.url)
                let fallbackArt = await MetadataReader.enrichArtwork(for: t)
                libraryVM.applyTrackAlbumArtURL(fallbackArt, for: t, playerVM: playerVM)
            }
        } else {
            UserArtworkManager.delete(for: target.artworkType)
            if target.targetType == "track", let track = target.track {
                MetadataReader.invalidateCachedArtwork(for: track.url)
                let fallbackArt = await MetadataReader.enrichArtwork(for: track)
                libraryVM.applyTrackAlbumArtURL(fallbackArt, for: track, playerVM: playerVM)
            } else if target.targetType == "album" {
                for t in target.tracksInTarget {
                    MetadataReader.invalidateCachedArtwork(for: t.url)
                    let fallbackArt = await MetadataReader.enrichArtwork(for: t)
                    libraryVM.applyTrackAlbumArtURL(fallbackArt, for: t, playerVM: playerVM)
                }
            }
        }

        let after = await resolveCoverPayload(
            for: target,
            policy: policy,
            libraryVM: libraryVM,
            groupIndex: groupCoverHashIndex(),
            readEmbeddedFromFile: true
        )
        return .object([
            "cleared": .bool(true),
            "target_type": .string(target.targetType),
            "target_id": .string(target.targetID),
            "storage": .string(storage),
            "new_source": .string(after.source),
            "has_cover": .bool(after.inspected != nil)
        ])
    }

    // MARK: - 7-11: Cover Preset Groups

    private static func resolveGroup(key: String) throws -> ArtworkPresetGroup {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.invalidParams("Cover group identifier cannot be empty.")
        }
        let pm = ArtworkPresetManager.shared
        if let uuid = UUID(uuidString: trimmed),
           let byID = pm.groups.first(where: { $0.id == uuid }) {
            return byID
        }
        if let byName = pm.groups.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byName
        }
        throw MCPError.invalidParams("Cover group '\(trimmed)' not found.")
    }

    private static func groupJSON(_ group: ArtworkPresetGroup) -> MCPJSONValue {
        let pm = ArtworkPresetManager.shared
        let coversJSON = group.artworkPaths.enumerated().map { idx, stored -> MCPJSONValue in
            let url = pm.resolvedURL(for: stored)
            let coverID = url.deletingPathExtension().lastPathComponent
            let name = group.label(for: stored)
            if let data = try? Data(contentsOf: url) {
                let inspected = inspectImage(data: data)
                return .object([
                    "cover_id": .string(coverID),
                    "index": .int(idx),
                    "name": .string(name),
                    "format": .string(inspected.format),
                    "width": .int(inspected.width),
                    "height": .int(inspected.height),
                    "size_bytes": .int(inspected.sizeBytes),
                    "sha256": .string(inspected.sha256),
                    "is_corrupt": .bool(inspected.isCorrupt)
                ])
            } else {
                return .object([
                    "cover_id": .string(coverID),
                    "index": .int(idx),
                    "name": .string(name),
                    "is_corrupt": .bool(true),
                    "error": .string("Missing file on disk")
                ])
            }
        }
        return .object([
            "id": .string(group.id.uuidString),
            "name": .string(group.name),
            "cover_count": .int(group.artworkPaths.count),
            "covers": .array(coversJSON)
        ])
    }

    static func listCoverGroups(args: [String: MCPJSONValue]) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        var groups = ArtworkPresetManager.shared.groups
        if !query.isEmpty {
            groups = groups.filter { $0.name.lowercased().contains(query) }
        }
        let page = Array(groups.dropFirst(offset).prefix(limit))
        return .object([
            "total_groups": .int(groups.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "groups": .array(page.map(groupJSON))
        ])
    }

    static func createCoverGroup(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty argument: name")
        }
        let pm = ArtworkPresetManager.shared
        guard !pm.groups.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPError.invalidParams("A cover group named '\(name)' already exists.")
        }

        if config.autoCaptureRecoverySnapshots,
           let json = try? JSONEncoder().encode(pm.groups) {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "create_cover_group",
                kind: .coverGroups,
                summary: "Before creating cover group '\(name)'",
                targetCount: 1,
                payload: .coverGroups(MCPCoverGroupSnapshot(groupsJSON: json, blobFolderName: nil))
            )
        }

        let created = pm.addGroupReturning(name: name)
        return .object([
            "created": .bool(true),
            "group": groupJSON(created)
        ])
    }

    static func deleteCoverGroup(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig
    ) async throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        let group = try resolveGroup(key: key)
        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Delete Cover Group '\(group.name)'",
            summary: "Delete cover group '\(group.name)' (\(group.artworkPaths.count) covers)."
        )

        let pm = ArtworkPresetManager.shared
        if config.autoCaptureRecoverySnapshots,
           let json = try? JSONEncoder().encode(pm.groups) {
            let blobFolder = MCPRecoveryStore.shared.archiveCoverGroupFiles(for: [group])
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .coverGroups,
                summary: "Before deleting cover group '\(group.name)' (\(group.artworkPaths.count) covers)",
                targetCount: group.artworkPaths.count,
                payload: .coverGroups(MCPCoverGroupSnapshot(groupsJSON: json, blobFolderName: blobFolder))
            )
        }

        pm.removeGroup(group)
        return .object([
            "deleted": .bool(true),
            "id": .string(group.id.uuidString),
            "name": .string(group.name)
        ])
    }

    static func addGroupCovers(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) throws -> MCPJSONValue {
        guard let groupKey = args["group_id_or_name"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: group_id_or_name")
        }
        guard let imagePaths = args["image_paths"]?.stringArrayValue(), !imagePaths.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty array argument: image_paths")
        }
        guard imagePaths.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 images can be added to a group in a single call (got \(imagePaths.count)).")
        }

        let labels: [String]?
        if let rawNames = args["names"] {
            guard let arr = rawNames.stringArrayValue(), arr.count == imagePaths.count else {
                throw MCPError.invalidParams("'names' must be a string array matching 'image_paths' length.")
            }
            labels = arr
        } else {
            labels = nil
        }

        let group = try resolveGroup(key: groupKey)
        let pm = ArtworkPresetManager.shared

        var validatedPaths: [(index: Int, url: URL, label: String?)] = []
        var errors: [MCPJSONValue] = []

        for (idx, rawPath) in imagePaths.enumerated() {
            do {
                let checked = try readAndValidateExternalImage(rawPath: rawPath, policy: policy, libraryVM: libraryVM)
                validatedPaths.append((idx, checked.url, labels?[idx]))
            } catch let err as MCPError {
                errors.append(.object([
                    "index": .int(idx),
                    "image_path": .string(rawPath),
                    "error": .string(err.message)
                ]))
            }
        }

        if !validatedPaths.isEmpty && config.autoCaptureRecoverySnapshots,
           let json = try? JSONEncoder().encode(pm.groups) {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "add_group_covers",
                kind: .coverGroups,
                summary: "Before adding \(validatedPaths.count) cover(s) to group '\(group.name)'",
                targetCount: validatedPaths.count,
                payload: .coverGroups(MCPCoverGroupSnapshot(groupsJSON: json, blobFolderName: nil))
            )
        }

        var added: [MCPJSONValue] = []
        for entry in validatedPaths {
            if let savedPath = pm.addArtwork(entry.url.path, label: entry.label, to: group) {
                let url = pm.resolvedURL(for: savedPath)
                let coverID = url.deletingPathExtension().lastPathComponent
                let updatedGroup = pm.groups.first(where: { $0.id == group.id }) ?? group
                added.append(.object([
                    "index": .int(entry.index),
                    "cover_id": .string(coverID),
                    "name": .string(updatedGroup.label(for: savedPath))
                ]))
            } else {
                errors.append(.object([
                    "index": .int(entry.index),
                    "image_path": .string(entry.url.path),
                    "error": .string("Failed to copy or encode image into group.")
                ]))
            }
        }

        let refreshedGroup = pm.groups.first(where: { $0.id == group.id }) ?? group
        return .object([
            "group_id": .string(refreshedGroup.id.uuidString),
            "group_name": .string(refreshedGroup.name),
            "added_count": .int(added.count),
            "error_count": .int(errors.count),
            "added": .array(added),
            "errors": .array(errors),
            "total_covers_in_group": .int(refreshedGroup.artworkPaths.count)
        ])
    }

    private static func resolveCoverInGroup(
        _ group: ArtworkPresetGroup,
        coverRef: String
    ) throws -> (storedPath: String, resolvedURL: URL, data: Data, coverID: String, coverName: String) {
        let pm = ArtworkPresetManager.shared
        let trimmed = coverRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.invalidParams("'cover_id' cannot be empty.")
        }

        var matchedStored: String? = nil
        if let idx = Int(trimmed), idx >= 0 && idx < group.artworkPaths.count {
            matchedStored = group.artworkPaths[idx]
        }
        if matchedStored == nil {
            matchedStored = group.artworkPaths.first { stored in
                let stem = pm.resolvedURL(for: stored).deletingPathExtension().lastPathComponent
                return stem.caseInsensitiveCompare(trimmed) == .orderedSame
            }
        }
        if matchedStored == nil {
            matchedStored = group.artworkPaths.first { stored in
                group.label(for: stored).caseInsensitiveCompare(trimmed) == .orderedSame
            }
        }

        guard let stored = matchedStored else {
            throw MCPError.invalidParams("Cover '\(trimmed)' not found in group '\(group.name)'.")
        }
        let resolvedURL = pm.resolvedURL(for: stored)
        guard let data = try? Data(contentsOf: resolvedURL) else {
            throw MCPError.executionFailed("Stored cover file '\(resolvedURL.lastPathComponent)' is missing or unreadable.")
        }
        return (
            storedPath: stored,
            resolvedURL: resolvedURL,
            data: data,
            coverID: resolvedURL.deletingPathExtension().lastPathComponent,
            coverName: group.label(for: stored)
        )
    }

    static func assignGroupCover(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let groupKey = args["group_id_or_name"]?.stringValue,
              let targetType = args["target_type"]?.stringValue,
              let targetID = args["target_id"]?.stringValue,
              let coverRef = args["cover_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: group_id_or_name, target_type, target_id, cover_id")
        }
        let storage = try parseCoverStorage(args["storage"]?.stringValue, targetType: targetType)
        let group = try resolveGroup(key: groupKey)
        let cover = try resolveCoverInGroup(group, coverRef: coverRef)
        let target = try resolveTarget(targetType: targetType, targetID: targetID, policy: policy, libraryVM: libraryVM, playerVM: playerVM)

        if storage == "file" {
            guard config.allowTagDiskWrites else {
                throw MCPError.permissionDenied("Writing cover artwork to audio files on disk is disabled in MCP Bridge Permissions.")
            }
            for t in target.tracksInTarget {
                guard t.cueStartTime == nil else {
                    throw MCPError.invalidParams("Cannot embed cover into virtual CUE track '\(t.title)'.")
                }
                guard policy.canWriteToPath(t.url.path) else {
                    throw MCPError.permissionDenied("File '\(t.url.path)' is not writable under current Privacy & Path Scope rules.")
                }
            }
            var reasons: [String] = []
            if policy.config.privacy.confirmCategories.contains(.tagDiskWrites) {
                reasons.append(NSLocalizedString(MCPConfirmCategory.tagDiskWrites.titleKey, comment: ""))
            }
            reasons.append(contentsOf: policy.confirmationReasons(for: def, targetPaths: target.tracksInTarget.map(\.url.path)))
            let uniqueReasons = Array(Set(reasons))
            if !uniqueReasons.isEmpty {
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Embed Group Cover into Audio File(s)",
                    summary: "Embed cover '\(cover.coverName)' from group '\(group.name)' into \(target.tracksInTarget.count) file(s).",
                    details: target.tracksInTarget.prefix(8).map(\.url.path),
                    reasons: uniqueReasons
                )
            }
        } else {
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Assign Group Cover Artwork",
                summary: "Assign cover '\(cover.coverName)' from '\(group.name)' to \(target.targetType) '\(target.resolvedName)'.",
                targetPaths: target.confirmPaths,
                targetPlaylists: target.confirmPlaylists
            )
        }

        if config.autoCaptureRecoverySnapshots {
            var entries: [MCPCoverSnapshotEntry] = []
            if storage == "file" {
                for t in target.tracksInTarget {
                    entries.append(await captureSnapshotEntryForTarget(target, storage: "file", track: t, policy: policy, libraryVM: libraryVM))
                }
            } else {
                entries.append(await captureSnapshotEntryForTarget(target, storage: "app", track: target.track, policy: policy, libraryVM: libraryVM))
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .covers,
                summary: "Before assigning group cover '\(cover.coverName)' to \(target.targetType) '\(target.resolvedName)'",
                targetCount: entries.count,
                payload: .covers(entries)
            )
        }

        try await applyCoverToResolvedTarget(
            target,
            storage: storage,
            processedData: cover.data,
            format: .jpeg,
            maxDimension: nil,
            libraryVM: libraryVM,
            playerVM: playerVM
        )

        return .object([
            "assigned": .bool(true),
            "group_id": .string(group.id.uuidString),
            "group_name": .string(group.name),
            "cover_id": .string(cover.coverID),
            "cover_name": .string(cover.coverName),
            "target_type": .string(target.targetType),
            "target_id": .string(target.targetID),
            "storage": .string(storage)
        ])
    }

    static func applyCoverGroup(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let groupKey = args["group_id_or_name"]?.stringValue,
              let targetType = args["target_type"]?.stringValue else {
            throw MCPError.invalidParams("Missing required arguments: group_id_or_name, target_type")
        }
        let allowedBatchTypes: Set<String> = ["genre", "artist", "playlist", "smart_playlist", "album"]
        guard allowedBatchTypes.contains(targetType) else {
            throw MCPError.invalidParams("Invalid target_type '\(targetType)' for batch apply. Allowed: genre, artist, playlist, smart_playlist, album.")
        }

        let matchRule = args["match"]?.stringValue ?? "name_exact"
        guard ["name_exact", "name_contains", "index", "round_robin"].contains(matchRule) else {
            throw MCPError.invalidParams("Invalid match rule '\(matchRule)'. Allowed: 'name_exact', 'name_contains', 'index', 'round_robin'.")
        }
        let overwrite = args["overwrite"]?.boolValue ?? false
        let dryRun = args["dry_run"]?.boolValue ?? false

        let group = try resolveGroup(key: groupKey)
        guard !group.artworkPaths.isEmpty else {
            throw MCPError.invalidParams("Cover group '\(group.name)' has no covers.")
        }

        let pm = ArtworkPresetManager.shared
        struct GroupCoverEntry {
            let coverID: String
            let name: String
            let normalizedName: String
            let data: Data
        }
        var covers: [GroupCoverEntry] = []
        for stored in group.artworkPaths {
            let url = pm.resolvedURL(for: stored)
            guard let data = try? Data(contentsOf: url) else { continue }
            let label = group.label(for: stored)
            covers.append(GroupCoverEntry(
                coverID: url.deletingPathExtension().lastPathComponent,
                name: label,
                normalizedName: normalizeMatchToken(label),
                data: data
            ))
        }
        guard !covers.isEmpty else {
            throw MCPError.executionFailed("None of the cover files in group '\(group.name)' could be read from disk.")
        }

        let targets = enumerateTargets(for: targetType, policy: policy, libraryVM: libraryVM, playerVM: playerVM)

        var planned: [(target: ResolvedTarget, cover: GroupCoverEntry)] = []
        var skippedExisting: [MCPJSONValue] = []
        var unmatchedTargets: [MCPJSONValue] = []

        var assignIndex = 0
        for target in targets {
            if !overwrite && UserArtworkManager.imageURL(for: target.artworkType) != nil {
                skippedExisting.append(.object([
                    "target_type": .string(target.targetType),
                    "target_id": .string(target.targetID),
                    "resolved_name": .string(target.resolvedName)
                ]))
                continue
            }

            let targetNorm = normalizeMatchToken(target.resolvedName)
            let chosen: GroupCoverEntry?
            switch matchRule {
            case "name_exact":
                chosen = covers.first {
                    $0.name.caseInsensitiveCompare(target.resolvedName) == .orderedSame ||
                    (!targetNorm.isEmpty && $0.normalizedName == targetNorm)
                }
            case "name_contains":
                chosen = covers.first { c in
                    let lowerCover = c.name.lowercased()
                    let lowerTarget = target.resolvedName.lowercased()
                    if lowerCover == lowerTarget { return true }
                    if lowerTarget.contains(lowerCover) || lowerCover.contains(lowerTarget) { return true }
                    return !targetNorm.isEmpty && !c.normalizedName.isEmpty &&
                        (targetNorm.contains(c.normalizedName) || c.normalizedName.contains(targetNorm))
                }
            case "index":
                chosen = assignIndex < covers.count ? covers[assignIndex] : nil
                assignIndex += 1
            case "round_robin":
                chosen = covers[assignIndex % covers.count]
                assignIndex += 1
            default:
                chosen = nil
            }

            if let chosen {
                planned.append((target, chosen))
            } else {
                unmatchedTargets.append(.object([
                    "target_type": .string(target.targetType),
                    "target_id": .string(target.targetID),
                    "resolved_name": .string(target.resolvedName)
                ]))
            }
        }

        if !dryRun && !planned.isEmpty {
            let confirmPlaylists = planned.flatMap { $0.target.confirmPlaylists }
            let confirmPaths = planned.flatMap { $0.target.confirmPaths }
            try await MCPToolRegistry.requireConfirmationIfNeeded(
                def: def,
                policy: policy,
                actionTitle: "Apply Cover Group '\(group.name)'",
                summary: "Assign covers from '\(group.name)' to \(planned.count) \(targetType) target(s) using '\(matchRule)'.",
                targetPaths: confirmPaths,
                targetPlaylists: confirmPlaylists
            )

            if config.autoCaptureRecoverySnapshots {
                var entries: [MCPCoverSnapshotEntry] = []
                for pair in planned {
                    entries.append(await captureSnapshotEntryForTarget(
                        pair.target,
                        storage: "app",
                        track: pair.target.track,
                        policy: policy,
                        libraryVM: libraryVM
                    ))
                }
                MCPRecoveryStore.shared.captureSnapshot(
                    toolName: def.name,
                    kind: .covers,
                    summary: "Before applying cover group '\(group.name)' to \(planned.count) \(targetType)(s)",
                    targetCount: entries.count,
                    payload: .covers(entries)
                )
            }

            for pair in planned {
                try await applyCoverToResolvedTarget(
                    pair.target,
                    storage: "app",
                    processedData: pair.cover.data,
                    format: .jpeg,
                    maxDimension: nil,
                    libraryVM: libraryVM,
                    playerVM: playerVM
                )
            }
        }

        return .object([
            "applied": .bool(!dryRun),
            "dry_run": .bool(dryRun),
            "group_id": .string(group.id.uuidString),
            "group_name": .string(group.name),
            "target_type": .string(targetType),
            "match": .string(matchRule),
            "assigned_count": .int(planned.count),
            "skipped_existing_count": .int(skippedExisting.count),
            "unmatched_count": .int(unmatchedTargets.count),
            "assignments": .array(planned.map { pair in
                .object([
                    "target_type": .string(pair.target.targetType),
                    "target_id": .string(pair.target.targetID),
                    "resolved_name": .string(pair.target.resolvedName),
                    "cover_id": .string(pair.cover.coverID),
                    "cover_name": .string(pair.cover.name)
                ])
            }),
            "skipped_existing": .array(skippedExisting),
            "unmatched_targets": .array(unmatchedTargets)
        ])
    }

    private static func normalizeMatchToken(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
    }

    private static func enumerateTargets(
        for targetType: String,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) -> [ResolvedTarget] {
        let visibleTracks = MCPToolRegistry.visibleTracks(in: libraryVM, policy: policy)

        switch targetType {
        case "track":
            return visibleTracks.map { track in
                ResolvedTarget(
                    targetType: "track",
                    targetID: track.id.uuidString,
                    resolvedName: track.title,
                    artworkType: .track(UserArtworkManager.trackArtworkKey(for: track)),
                    track: track,
                    tracksInTarget: [track],
                    confirmPaths: [track.url.path],
                    confirmPlaylists: []
                )
            }

        case "album":
            var byKey: [String: (name: String, tracks: [Track])] = [:]
            for t in visibleTracks {
                let key = t.album.lowercased()
                if var existing = byKey[key] {
                    existing.tracks.append(t)
                    byKey[key] = existing
                } else {
                    byKey[key] = (t.album, [t])
                }
            }
            return byKey.values
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                .map { item in
                    ResolvedTarget(
                        targetType: "album",
                        targetID: item.name,
                        resolvedName: item.name,
                        artworkType: .album(item.name),
                        track: nil,
                        tracksInTarget: item.tracks,
                        confirmPaths: item.tracks.map(\.url.path),
                        confirmPlaylists: []
                    )
                }

        case "artist":
            let artists = MCPToolHandlersLibrary.canonicalArtists(from: visibleTracks)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return artists.map { item in
                let lower = item.name.lowercased()
                let matching = visibleTracks.filter {
                    $0.artist.lowercased().contains(lower) ||
                    ($0.albumArtist?.lowercased().contains(lower) ?? false)
                }
                return ResolvedTarget(
                    targetType: "artist",
                    targetID: item.name,
                    resolvedName: item.name,
                    artworkType: .artist(item.name),
                    track: nil,
                    tracksInTarget: matching,
                    confirmPaths: [],
                    confirmPlaylists: []
                )
            }

        case "genre":
            let genres = MCPToolHandlersLibrary.canonicalGenres(from: visibleTracks)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return genres.map { item in
                let lower = item.name.lowercased()
                let matching = visibleTracks.filter {
                    ($0.genre ?? "")
                        .components(separatedBy: CharacterSet(charactersIn: "/,&;"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                        .contains(lower)
                }
                return ResolvedTarget(
                    targetType: "genre",
                    targetID: item.name,
                    resolvedName: item.name,
                    artworkType: .genre(item.name),
                    track: nil,
                    tracksInTarget: matching,
                    confirmPaths: [],
                    confirmPlaylists: []
                )
            }

        case "playlist":
            return libraryVM.playlists
                .filter { policy.isPlaylistVisible(name: $0.name) }
                .map { pl in
                    let tracks = pl.tracks.filter { policy.isTrackVisible($0) }
                    return ResolvedTarget(
                        targetType: "playlist",
                        targetID: pl.name,
                        resolvedName: pl.name,
                        artworkType: .playlist(pl.name),
                        track: nil,
                        tracksInTarget: tracks,
                        confirmPaths: [],
                        confirmPlaylists: [pl.name]
                    )
                }

        case "smart_playlist":
            let vm = SmartPlaylistViewModel.shared
            let favPaths = Set(playerVM.favorites.map { $0.url.path })
            return vm.playlists
                .filter { policy.isPlaylistVisible(name: $0.name) }
                .map { sp in
                    let tracks = vm.tracks(for: sp, library: visibleTracks, favoriteURLs: favPaths, useCache: false)
                    return ResolvedTarget(
                        targetType: "smart_playlist",
                        targetID: sp.id.uuidString,
                        resolvedName: sp.name,
                        artworkType: .smartPlaylist(sp.id),
                        track: nil,
                        tracksInTarget: tracks,
                        confirmPaths: [],
                        confirmPlaylists: [sp.name]
                    )
                }

        default:
            return []
        }
    }

    // MARK: - 12: Audit Covers

    static func auditCovers(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        let targetTypeArg = args["target_type"]?.stringValue ?? "all"
        let typesToAudit: [String]
        if targetTypeArg == "all" {
            typesToAudit = ["track", "album", "artist", "genre", "playlist", "smart_playlist"]
        } else if validTargetTypes.contains(targetTypeArg) {
            typesToAudit = [targetTypeArg]
        } else {
            throw MCPError.invalidParams("Invalid target_type '\(targetTypeArg)'. Allowed: all, track, album, artist, genre, playlist, smart_playlist.")
        }

        let missingOnly = args["missing_only"]?.boolValue ?? false
        let duplicatesOnly = args["duplicates_only"]?.boolValue ?? false
        let corruptOnly = args["corrupt_only"]?.boolValue ?? false
        let maxResolution: Int? = args["max_resolution"] == nil
            ? nil
            : try MCPToolHandlersLibrary.validateIntParam(args["max_resolution"], name: "max_resolution", defaultValue: 500, min: 1, max: 10000)

        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        let groupIndex = groupCoverHashIndex()

        struct AuditedRow {
            let target: ResolvedTarget
            let source: String
            let inspected: InspectedImage?
            let matchedGroup: GroupCoverRef?
            let hasFallback: Bool
        }

        var allRows: [AuditedRow] = []
        var hashCounts: [String: Int] = [:]

        for kind in typesToAudit {
            let targets = enumerateTargets(for: kind, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
            for target in targets {
                // Fast inspection: check UserArtworkManager + MetadataReader cache (avoid heavy per-track disk parsing only when needed)
                let resolved = await resolveCoverPayload(
                    for: target,
                    policy: policy,
                    libraryVM: libraryVM,
                    groupIndex: groupIndex,
                    readEmbeddedFromFile: target.targetType == "track" && !policy.isTrackMetadataOnly(target.track!)
                )
                if let sha = resolved.inspected?.sha256, !(resolved.inspected?.isCorrupt ?? true) {
                    hashCounts[sha, default: 0] += 1
                }
                allRows.append(AuditedRow(
                    target: target,
                    source: resolved.source,
                    inspected: resolved.inspected,
                    matchedGroup: resolved.matchedGroup,
                    hasFallback: resolved.hasFallbackCover
                ))
            }
        }

        let duplicateHashes = Set(hashCounts.filter { $0.value > 1 }.keys)

        let missingCount = allRows.filter { $0.inspected == nil }.count
        let corruptCount = allRows.filter { $0.inspected?.isCorrupt == true }.count
        let lowResCount: Int = {
            guard let maxRes = maxResolution else { return 0 }
            return allRows.filter { row in
                guard let info = row.inspected, !info.isCorrupt else { return false }
                return info.width < maxRes || info.height < maxRes
            }.count
        }()

        let filtered = allRows.filter { row in
            if missingOnly && row.inspected != nil { return false }
            if corruptOnly && row.inspected?.isCorrupt != true { return false }
            if duplicatesOnly {
                guard let sha = row.inspected?.sha256, duplicateHashes.contains(sha) else { return false }
            }
            if let maxRes = maxResolution {
                guard let info = row.inspected, !info.isCorrupt, (info.width < maxRes || info.height < maxRes) else {
                    return false
                }
            }
            return true
        }

        let page = Array(filtered.dropFirst(offset).prefix(limit))

        var dupGroupsJSON: [MCPJSONValue] = []
        for sha in duplicateHashes.sorted() {
            let matching = allRows.filter { $0.inspected?.sha256 == sha }
            dupGroupsJSON.append(.object([
                "sha256": .string(sha),
                "count": .int(matching.count),
                "targets": .array(matching.prefix(15).map { row in
                    .object([
                        "target_type": .string(row.target.targetType),
                        "target_id": .string(row.target.targetID),
                        "resolved_name": .string(row.target.resolvedName),
                        "source": .string(row.source)
                    ])
                })
            ]))
        }

        return .object([
            "target_type": .string(targetTypeArg),
            "summary": .object([
                "total_audited": .int(allRows.count),
                "matched_count": .int(filtered.count),
                "missing_count": .int(missingCount),
                "corrupt_count": .int(corruptCount),
                "low_resolution_count": .int(lowResCount),
                "duplicate_hash_groups": .int(duplicateHashes.count)
            ]),
            "offset": .int(offset),
            "limit": .int(limit),
            "count": .int(page.count),
            "items": .array(page.map { row in
                buildCoverInfoJSON(
                    for: row.target,
                    source: row.source,
                    inspected: row.inspected,
                    matchedGroup: row.matchedGroup,
                    hasFallbackCover: row.hasFallback
                )
            }),
            "duplicate_groups": .array(dupGroupsJSON)
        ])
    }
}
#endif
