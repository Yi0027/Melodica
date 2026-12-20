// MCP,MCPToolRegistry.swift
// Central MCP v2 schema catalog (29 domain tools, 5 resources, 5 prompts), permission/privacy gating, confirmation flow, and audit dispatch.

#if os(macOS)
import Foundation

/// Registers all MCP v2 tools, resources, and prompts across 7 permission groups and coordinates security checks, snapshots, execution, and logging.
@MainActor
enum MCPToolRegistry {

    static let allDefinitions: [MCPToolDefinition] = (
        libraryDefinitions +
        coverDefinitions +
        lyricsDefinitions +
        playlistDefinitions +
        playbackDefinitions +
        tagDefinitions +
        dspDefinitions +
        uiDefinitions
    )

    // MARK: - Resources (5)

    static let allResources: [MCPResourceDefinition] = [
        MCPResourceDefinition(
            uri: "melodica://now-playing",
            name: "Now Playing State",
            description: "Current playback state, active track (privacy-filtered), position, duration, volume, shuffle, repeat mode, and upcoming queue counts.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "melodica://queue",
            name: "Playback Queue & Context",
            description: "Explicit priority playback queue (`items`) and upcoming tracks from the active playback context (`upcoming_from_context`).",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "melodica://library/summary",
            name: "Library Summary",
            description: "High-level counts of visible tracks, albums, CUE albums, canonical artists, canonical genres, playlists, smart playlists, favorites, and total duration.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "melodica://audio/state",
            name: "Audio & Hardware State",
            description: "Complete audio configuration: 10-band EQ, presets, Reverb/Delay effects, 3D Spatial Audio, Crossfade/Gapless/Silence Skip/ReplayGain modes, and CoreAudio output hardware.",
            mimeType: "application/json"
        ),
        MCPResourceDefinition(
            uri: "melodica://bridge/capabilities",
            name: "Bridge Capabilities & Scope",
            description: "Active MCP permission mode, flags, enabled tool groups, confirmation categories, visible authorized/writable folders, resource URIs, prompt names, and batch limits.",
            mimeType: "application/json"
        )
    ]

    static func visibleResourceWireObjects() -> [MCPJSONValue] {
        allResources.map { $0.toWireObject() }
    }

    static func readResource(uri: String, manager: MCPBridgeManager) -> Result<[MCPJSONValue], MCPError> {
        guard let libraryVM = manager.libraryVM, let playerVM = manager.playerVM else {
            return .failure(.executionFailed("Melodica library and player are still initializing. Try again shortly."))
        }
        let policy = manager.makeSecurityPolicy()
        let payload: MCPJSONValue
        switch uri {
        case "melodica://now-playing":
            payload = MCPToolHandlersPlayback.getPlaybackState(policy: policy, playerVM: playerVM)
        case "melodica://queue":
            payload = MCPToolHandlersPlayback.getQueue(policy: policy, playerVM: playerVM)
        case "melodica://library/summary":
            payload = MCPToolHandlersLibrary.getLibrarySummary(policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "melodica://audio/state":
            do {
                payload = try MCPToolHandlersTagsAndAudio.getAudioState(args: [:])
            } catch let err as MCPError {
                return .failure(err)
            } catch {
                return .failure(.executionFailed(error.localizedDescription))
            }
        case "melodica://bridge/capabilities":
            payload = MCPToolHandlersLibrary.getBridgeCapabilities(policy: policy, config: manager.config, libraryVM: libraryVM)
        default:
            return .failure(.invalidParams("Unknown resource URI '\(uri)'."))
        }
        return .success([
            .object([
                "uri": .string(uri),
                "mimeType": .string("application/json"),
                "text": .string(payload.prettyJSONString())
            ])
        ])
    }

    // MARK: - Prompts (5)

    static let allPrompts: [MCPPromptDefinition] = [
        MCPPromptDefinition(
            name: "curate_playlist",
            description: "Build a cohesive Melodica playlist from visible library tracks matching a mood, genre, and target duration.",
            arguments: [
                MCPPromptArgument(name: "mood", description: "Mood or theme for the playlist (e.g. 'late night chill', 'workout').", required: true),
                MCPPromptArgument(name: "genre", description: "Optional preferred genre token.", required: false),
                MCPPromptArgument(name: "duration_minutes", description: "Optional target duration in minutes (default 60).", required: false)
            ]
        ),
        MCPPromptDefinition(
            name: "audit_library_health",
            description: "Run a comprehensive audit of duplicates, missing metadata, missing files, and cover artwork issues.",
            arguments: [
                MCPPromptArgument(name: "focus", description: "Audit focus: all, duplicates, missing_metadata, missing_files, or covers.", required: false)
            ]
        ),
        MCPPromptDefinition(
            name: "audit_audio_quality",
            description: "Inspect audio files with FakeDetector to spot lossy transcodes, upsamples, brickwalling, or clipping.",
            arguments: [
                MCPPromptArgument(name: "album", description: "Optional album name to inspect.", required: false),
                MCPPromptArgument(name: "format", description: "Optional file extension filter (e.g. flac, mp3).", required: false)
            ]
        ),
        MCPPromptDefinition(
            name: "organize_covers",
            description: "Audit missing/low-res covers and organize reusable cover preset groups for genres, artists, or playlists.",
            arguments: [
                MCPPromptArgument(name: "target_type", description: "Target category: genre, artist, playlist, smart_playlist, or album.", required: false)
            ]
        ),
        MCPPromptDefinition(
            name: "optimize_audio_setup",
            description: "Review active EQ, Reverb/Delay, 3D Spatial Audio, Crossfade/Gapless/ReplayGain, and CoreAudio output hardware and propose tailored tuning.",
            arguments: [
                MCPPromptArgument(name: "listening_setup", description: "Setup description: headphones, speakers, or dac.", required: false),
                MCPPromptArgument(name: "genre", description: "Optional primary genre you are listening to.", required: false)
            ]
        )
    ]

    static func visiblePromptWireObjects() -> [MCPJSONValue] {
        allPrompts.map { $0.toWireObject() }
    }

    static func getPrompt(name: String, arguments: [String: String]) -> Result<MCPJSONValue, MCPError> {
        guard let prompt = allPrompts.first(where: { $0.name == name }) else {
            return .failure(.invalidParams("Unknown prompt '\(name)'."))
        }

        let instruction: String
        switch name {
        case "curate_playlist":
            let mood = arguments["mood"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "balanced mix"
            let genre = arguments["genre"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let duration = arguments["duration_minutes"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "60"
            let genreClause = genre.flatMap { $0.isEmpty ? nil : " focusing on genre '\($0)'" } ?? ""
            instruction = """
            Curate a Melodica playlist for mood '\(mood)'\(genreClause) targeting approximately \(duration) minutes.
            1. Inspect `get_library_insights(section: "summary")` and `get_playlists(kind: "all")` to avoid duplicate names.
            2. Use `search_tracks` and `get_library_insights(section: "recommendations")` to find fitting visible tracks (respecting duration and variety).
            3. Present the proposed track list and ask before calling `manage_playlist(action: "create", ...)` if anything is ambiguous.
            """

        case "audit_library_health":
            let focus = arguments["focus"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "all"
            instruction = """
            Run a Melodica library health audit (focus: '\(focus)').
            1. Start with `get_library_insights(section: "summary")`.
            2. Run `audit_library` for the requested scopes (`duplicates`, `missing_metadata`, `missing_files`, `covers`).
            3. Summarize findings with counts and top actionable fixes (e.g., `update_file_tags` for missing tags, `manage_covers` for missing artwork). Do not modify files without confirming with the user.
            """

        case "audit_audio_quality":
            let album = arguments["album"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let format = arguments["format"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "flac"
            let scope = album.flatMap { $0.isEmpty ? nil : "album '\($0)'" } ?? ".\(format) tracks"
            instruction = """
            Perform a FakeDetector audio quality audit on \(scope).
            1. Find candidate tracks with `search_tracks` (up to 10 at a time).
            2. Call `analyze_audio(mode: "quality", track_ids: [...])` to inspect cutoffs, upsampling, brickwalling, clipping, DC offset, and silence issues.
            3. Report suspicious/fake verdicts clearly along with effective kbps, cutoff Hz, and reasons.
            """

        case "organize_covers":
            let targetType = arguments["target_type"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "genre"
            instruction = """
            Audit and organize cover artwork for '\(targetType)' targets in Melodica.
            1. Call `audit_library(scope: "covers", target_type: "\(targetType)")` to locate missing, low-resolution, duplicate, or corrupt artwork.
            2. Check existing groups with `get_covers(mode: "groups")` and readable folders via `browse_library(entity: "watched_folders")`.
            3. Propose assignments using `manage_covers` or `manage_cover_groups` (using `dry_run: true` first for `apply_group`).
            """

        case "optimize_audio_setup":
            let setup = arguments["listening_setup"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "headphones"
            let genre = arguments["genre"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let genreClause = genre.flatMap { $0.isEmpty ? nil : " for '\($0)'" } ?? ""
            instruction = """
            Review and optimize Melodica's audio setup for '\(setup)'\(genreClause).
            1. Read current state via `get_audio_state(sections: ["all"])` (or resource `melodica://audio/state`).
            2. Suggest concrete adjustments across EQ (`equalizer`/`eq_preset`), `spatial` (3D Spatial Audio), `playback_modes` (ReplayGain/Gapless/Crossfade/Silence Skip), and `output_hardware` (sample rate, Hog Mode, Direct Mode).
            3. Apply changes via `configure_audio` only after summarizing what will change (note that `output_hardware` triggers a confirmation prompt when Confirm UI & Settings is enabled).
            """

        default:
            return .failure(.invalidParams("Unknown prompt '\(name)'."))
        }

        return .success(.object([
            "description": .string(prompt.description),
            "messages": .array([
                .object([
                    "role": .string("user"),
                    "content": .object([
                        "type": .string("text"),
                        "text": .string(instruction)
                    ])
                ])
            ])
        ]))
    }

    // MARK: - Tool Discovery

    static func definition(named name: String) -> MCPToolDefinition? {
        allDefinitions.first { $0.name == name }
    }

    static func visibleToolWireObjects(for config: MCPBridgeConfig) -> [MCPJSONValue] {
        allDefinitions.compactMap { def in
            guard config.enabledToolGroups.contains(def.group) else { return nil }
            if config.permissionMode == .readOnly && def.isMutating {
                return nil
            }
            if def.isDestructive && !config.allowPlaylistDeletion {
                return nil
            }
            if def.writesToDisk && def.confirmCategory == .tagDiskWrites && !config.allowTagDiskWrites {
                return nil
            }
            if def.writesToDisk && def.confirmCategory == .m3uExport && !config.allowM3UExport {
                return nil
            }
            if def.requiresUISettingsControl && !config.allowUIAndSettingsControl {
                return nil
            }
            return def.toWireObject()
        }
    }

    // MARK: - Execution Pipeline

    static func executeTool(
        name: String,
        arguments: [String: MCPJSONValue],
        manager: MCPBridgeManager
    ) async -> MCPToolCallOutcome {
        let startTime = CFAbsoluteTimeGetCurrent()
        let argsSummary = MCPJSONValue.object(arguments).compactSummary(maxLength: 160)

        func finish(status: MCPActivityStatus, message: String, outcome: MCPToolCallOutcome) -> MCPToolCallOutcome {
            let durationMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
            MCPRecoveryStore.shared.recordActivity(
                toolName: name,
                argsSummary: argsSummary,
                status: status,
                message: message,
                durationMs: durationMs
            )
            manager.refreshHistory()
            return outcome
        }

        guard let def = definition(named: name) else {
            return finish(
                status: .error,
                message: "Unknown tool '\(name)'",
                outcome: .json(.object(["error": .string("Unknown tool '\(name)'")]), isError: true)
            )
        }

        guard let libraryVM = manager.libraryVM, let playerVM = manager.playerVM else {
            return finish(
                status: .error,
                message: "Library or player is not ready yet",
                outcome: .json(.object(["error": .string("Melodica library and player are still initializing. Try again shortly.")]), isError: true)
            )
        }

        let policy = manager.makeSecurityPolicy()

        if case .failure(let err) = policy.authorizeTool(def) {
            return finish(
                status: err.status,
                message: err.message,
                outcome: .json(.object(["error": .string(err.message)]), isError: true)
            )
        }

        do {
            let outcome = try await dispatch(
                def: def,
                arguments: arguments,
                policy: policy,
                config: manager.config,
                libraryVM: libraryVM,
                playerVM: playerVM,
                manager: manager
            )
            return finish(status: .allowed, message: "OK", outcome: outcome)
        } catch let err as MCPError {
            return finish(
                status: err.status,
                message: err.message,
                outcome: .json(.object(["error": .string(err.message)]), isError: true)
            )
        } catch {
            let msg = error.localizedDescription
            return finish(
                status: .error,
                message: msg,
                outcome: .json(.object(["error": .string(msg)]), isError: true)
            )
        }
    }

    // MARK: - Dispatch (29 Tools)

    private static func dispatch(
        def: MCPToolDefinition,
        arguments: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel,
        manager: MCPBridgeManager
    ) async throws -> MCPToolCallOutcome {
        switch def.name {
        // Group 1: Library, Insights, Audit, Covers & Management (9)
        case "browse_library":
            return .json(try MCPToolHandlersLibrary.browseLibrary(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "search_tracks":
            return .json(try MCPToolHandlersLibrary.searchTracks(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "get_tracks":
            return .json(try await MCPToolHandlersLibrary.getTracks(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "get_library_insights":
            return .json(try await MCPToolHandlersLibrary.getLibraryInsights(args: arguments, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))
        case "audit_library":
            return .json(try await MCPToolHandlersLibrary.auditLibrary(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "get_covers":
            return try await MCPToolHandlersCovers.getCovers(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM)
        case "manage_library":
            return .json(try await MCPToolHandlersLibrary.manageLibrary(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM, manager: manager))
        case "manage_covers":
            return .json(try await MCPToolHandlersCovers.manageCovers(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))
        case "manage_cover_groups":
            return .json(try await MCPToolHandlersCovers.manageCoverGroups(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        // Group 2: Playlists & Smart Playlists (5)
        case "get_playlists":
            return .json(try MCPToolHandlersPlaylists.getPlaylists(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "manage_playlist":
            return .json(try await MCPToolHandlersPlaylists.managePlaylist(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM))
        case "manage_smart_playlist":
            return .json(try await MCPToolHandlersPlaylists.manageSmartPlaylist(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))
        case "delete_playlist":
            return .json(try await MCPToolHandlersPlaylists.deletePlaylistUnified(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))
        case "export_playlist_m3u":
            return .json(try await MCPToolHandlersPlaylists.exportPlaylistM3U(args: arguments, def: def, policy: policy, libraryVM: libraryVM, playerVM: playerVM))

        // Group 3: Playback, Queue, Favorites & Ratings (5)
        case "get_playback_state":
            return .json(MCPToolHandlersPlayback.getPlaybackState(args: arguments, policy: policy, playerVM: playerVM))
        case "control_playback":
            return .json(try MCPToolHandlersPlayback.controlPlayback(args: arguments, playerVM: playerVM))
        case "play_items":
            return .json(try MCPToolHandlersPlayback.playItems(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "modify_queue":
            return .json(try MCPToolHandlersPlayback.modifyQueue(args: arguments, policy: policy, libraryVM: libraryVM, playerVM: playerVM))
        case "manage_favorites_and_ratings":
            return .json(try await MCPToolHandlersPlayback.manageFavoritesAndRatings(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        // Group 4: Lyrics (2)
        case "get_lyrics":
            return .json(try MCPToolHandlersLibrary.getLyrics(args: arguments, policy: policy, libraryVM: libraryVM))
        case "update_track_lyrics":
            return .json(try await MCPToolHandlersLibrary.updateTrackLyrics(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        // Group 5: Audio File Tags (2)
        case "read_file_tags":
            return .json(try await MCPToolHandlersTagsAndAudio.readFileTags(args: arguments, policy: policy, libraryVM: libraryVM))
        case "update_file_tags":
            return .json(try await MCPToolHandlersTagsAndAudio.updateFileTags(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        // Group 6: Audio Analysis, DSP, Spatial, Playback Modes & Hardware Output (4)
        case "analyze_audio":
            return .json(try await MCPToolHandlersTagsAndAudio.analyzeAudio(args: arguments, policy: policy, libraryVM: libraryVM))
        case "get_audio_state":
            return .json(try MCPToolHandlersTagsAndAudio.getAudioState(args: arguments))
        case "configure_audio":
            return .json(try await MCPToolHandlersTagsAndAudio.configureAudio(args: arguments, def: def, policy: policy, config: config))
        case "set_replaygain":
            return .json(try MCPToolHandlersTagsAndAudio.setReplayGain(args: arguments, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        // Group 7: App UI & Settings (2)
        case "get_ui_state":
            return .json(MCPToolHandlersTagsAndAudio.getUIState(libraryVM: libraryVM, playerVM: playerVM))
        case "control_ui":
            return .json(try await MCPToolHandlersTagsAndAudio.controlUI(args: arguments, def: def, policy: policy, config: config, libraryVM: libraryVM, playerVM: playerVM))

        default:
            throw MCPError.invalidParams("Unhandled tool '\(def.name)'")
        }
    }

    // MARK: - Shared Resolution & Formatting Helpers

    static func visibleTracks(in libraryVM: LibraryViewModel, policy: MCPSecurityPolicy) -> [Track] {
        libraryVM.tracks.filter { policy.isTrackVisible($0) }
    }

    static func resolveVisibleTrack(
        ref: String,
        libraryVM: LibraryViewModel,
        policy: MCPSecurityPolicy,
        includeCUE: Bool = false
    ) throws -> Track {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.invalidParams("Track identifier cannot be empty.")
        }
        var candidates = visibleTracks(in: libraryVM, policy: policy)
        if includeCUE {
            let cueTracks = libraryVM.cueAlbums
                .filter { policy.isPathVisible($0.file.path) }
                .flatMap { $0.makeTracks() }
            candidates.append(contentsOf: cueTracks)
        }

        if let uuid = UUID(uuidString: trimmed),
           let byID = candidates.first(where: { $0.id == uuid }) {
            return byID
        }
        if let byHash = candidates.first(where: { $0.smartHash == trimmed }) {
            return byHash
        }
        if let byPath = candidates.first(where: { $0.url.path == trimmed || $0.url.absoluteString == trimmed }) {
            return byPath
        }
        throw MCPError.invalidParams("Track not found or hidden by privacy rules: '\(trimmed)'")
    }

    static func resolveVisibleTracks(
        refs: [String],
        libraryVM: LibraryViewModel,
        policy: MCPSecurityPolicy
    ) throws -> [Track] {
        try refs.map { try resolveVisibleTrack(ref: $0, libraryVM: libraryVM, policy: policy) }
    }

    static func trackSummaryJSON(_ track: Track, favoriteIDs: Set<UUID>? = nil) -> MCPJSONValue {
        var obj: [String: MCPJSONValue] = [
            "id": .string(track.id.uuidString),
            "title": .string(track.title),
            "artist": .string(track.artist),
            "album": .string(track.album),
            "duration_sec": .double((track.duration * 100).rounded() / 100),
            "format": .string(track.url.pathExtension.lowercased()),
            "has_lyrics": .bool(track.hasLyrics),
            "is_cue": .bool(track.cueStartTime != nil),
            "file_path": .string(track.url.path)
        ]
        if let aa = track.albumArtist, !aa.isEmpty { obj["album_artist"] = .string(aa) }
        if let y = track.year { obj["year"] = .int(y) }
        if let tn = track.trackNumber { obj["track_number"] = .int(tn) }
        if let g = track.genre, !g.isEmpty { obj["genre"] = .string(g) }
        if track.starRating > 0 { obj["rating_stars"] = .int(track.starRating) }
        if let hash = track.smartHash, !hash.isEmpty { obj["smart_hash"] = .string(hash) }
        if let favoriteIDs { obj["is_favorite"] = .bool(favoriteIDs.contains(track.id)) }
        return .object(obj)
    }

    static func requireConfirmationIfNeeded(
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        actionTitle: String,
        summary: String,
        details: [String] = [],
        targetPaths: [String] = [],
        targetPlaylists: [String] = []
    ) async throws {
        let reasons = policy.confirmationReasons(
            for: def,
            targetPaths: targetPaths,
            targetPlaylists: targetPlaylists
        )
        guard !reasons.isEmpty else { return }

        try await MCPConfirmationPresenter.shared.requireConfirmation(
            toolName: def.name,
            actionTitle: actionTitle,
            summary: summary,
            details: details,
            reasons: reasons
        )
    }

    // MARK: - Schema Builders

    private static func objSchema(
        properties: [String: MCPJSONValue],
        required: [String] = []
    ) -> MCPJSONValue {
        var schema: [String: MCPJSONValue] = [
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object(schema)
    }

    private static func prop(_ type: String, _ desc: String, enumValues: [String]? = nil) -> MCPJSONValue {
        var dict: [String: MCPJSONValue] = [
            "type": .string(type),
            "description": .string(desc)
        ]
        if let enumValues {
            dict["enum"] = .array(enumValues.map { .string($0) })
        }
        return .object(dict)
    }

    private static func propMulti(_ types: [String], _ desc: String) -> MCPJSONValue {
        .object([
            "anyOf": .array(types.map { .object(["type": .string($0)]) }),
            "description": .string(desc)
        ])
    }

    private static func stringArrayProp(_ desc: String) -> MCPJSONValue {
        .object([
            "type": .string("array"),
            "description": .string(desc),
            "items": .object(["type": .string("string")])
        ])
    }

    // MARK: - Group 1: Library, Insights, Audit, Covers & Management (9 Tools)

    private static let libraryDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "browse_library",
            description: "Unified paginated browser for library entities: albums, artists (split on '/,&;'), genres (split on '/,&;'), watched_folders, cue_albums, clips (tracks with video clips & offsets), favorites, and recovery_snapshots. Multi-artist and multi-genre tracks are counted under each token.",
            group: .librarySearchStats,
            inputSchema: objSchema(
                properties: [
                    "entity": prop("string", "Entity collection to browse.", enumValues: ["albums", "artists", "genres", "watched_folders", "cue_albums", "clips", "favorites", "recovery_snapshots"]),
                    "query": prop("string", "Optional case-insensitive filter query."),
                    "include_tracks": prop("boolean", "For entity='cue_albums', include parsed virtual tracks."),
                    "kind": prop("string", "For entity='recovery_snapshots', optional snapshot kind filter.", enumValues: MCPSnapshotKind.allCases.map(\.rawValue)),
                    "include_restored": prop("boolean", "For entity='recovery_snapshots', include already-restored snapshots (default true)."),
                    "limit": prop("integer", "Max items to return (1-200; 1-100 for recovery_snapshots)."),
                    "offset": prop("integer", "Non-negative pagination offset (default 0).")
                ],
                required: ["entity"]
            )
        ),
        MCPToolDefinition(
            name: "search_tracks",
            description: "Searches visible library tracks using full-text search (title/artist/album/genre) and optional filters with strict pagination. Set include_cue=true to also search virtual CUE tracks.",
            group: .librarySearchStats,
            inputSchema: objSchema(properties: [
                "query": prop("string", "Full-text search query across title, artist, album, and genre."),
                "artist": prop("string", "Filter by artist substring (case-insensitive)."),
                "album": prop("string", "Filter by album substring (case-insensitive)."),
                "genre": prop("string", "Filter by genre name or substring (case-insensitive)."),
                "genre_match": prop("string", "'exact' matches normalized split genre tokens (default); 'contains' matches substring.", enumValues: ["exact", "contains"]),
                "year_min": prop("integer", "Minimum release year inclusive."),
                "year_max": prop("integer", "Maximum release year inclusive."),
                "min_rating": prop("integer", "Minimum star rating (0-5)."),
                "format": prop("string", "Filter by file extension, case-insensitive (e.g. flac, mp3, m4a, opus)."),
                "has_lyrics": prop("boolean", "Filter tracks that have LRC or embedded lyrics."),
                "favorite_only": prop("boolean", "If true, return only favorited tracks."),
                "include_cue": prop("boolean", "Include visible CUE album tracks (default false)."),
                "limit": prop("integer", "Max results to return (1-200, default 50)."),
                "offset": prop("integer", "Non-negative offset for pagination (default 0).")
            ])
        ),
        MCPToolDefinition(
            name: "get_tracks",
            description: "Returns detailed metadata, ReplayGain, lyrics availability, clip path/offset, and play/skip/block statistics for a single track (`track_id`) or batch of 1-50 tracks (`track_ids`). Supports CUE subtracks.",
            group: .librarySearchStats,
            inputSchema: objSchema(properties: [
                "track_id": prop("string", "Single track UUID, smart_hash, or file path."),
                "track_ids": stringArrayProp("Array of 1-50 track UUIDs, smart hashes, or file paths for batch lookup.")
            ])
        ),
        MCPToolDefinition(
            name: "get_library_insights",
            description: "Returns library summary (incl. CUE album count), listening statistics (incl. blocked_tracks), personalized recommendations, or MCP bridge capabilities/limits/resources/prompts.",
            group: .librarySearchStats,
            inputSchema: objSchema(properties: [
                "section": prop("string", "Insights section to return (default 'summary').", enumValues: ["summary", "listening_stats", "recommendations", "capabilities", "all"]),
                "top_limit": prop("integer", "For listening_stats: max top items (1-50, default 15)."),
                "mixed_limit": prop("integer", "For recommendations: max mixed items (1-60, default 20)."),
                "section_limit": prop("integer", "For recommendations: max items per category (1-30, default 10).")
            ])
        ),
        MCPToolDefinition(
            name: "audit_library",
            description: "Audits library health across covers (missing/low-res/duplicates/corrupt), duplicate tracks (exact_hash/artist_title/multi_format), missing metadata tags/lyrics/ReplayGain, or missing files on disk.",
            group: .librarySearchStats,
            inputSchema: objSchema(
                properties: [
                    "scope": prop("string", "Audit scope.", enumValues: ["covers", "duplicates", "missing_metadata", "missing_files"]),
                    "strategy": prop("string", "For scope='duplicates': matching strategy (default 'all').", enumValues: ["all", "exact_hash", "artist_title", "multi_format"]),
                    "fields": stringArrayProp("For scope='missing_metadata': subset of [album, genre, year, track_number, album_artist, lyrics, replay_gain]."),
                    "target_type": prop("string", "For scope='covers': target scope to audit.", enumValues: ["all", "track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                    "missing_only": prop("boolean", "For scope='covers': return only targets without cover."),
                    "max_resolution": prop("integer", "For scope='covers': flag covers below this pixel size (1-10000)."),
                    "duplicates_only": prop("boolean", "For scope='covers': return only duplicate sha256 covers."),
                    "corrupt_only": prop("boolean", "For scope='covers': return only corrupt/unreadable covers."),
                    "limit": prop("integer", "Max items per page (1-200, default 50)."),
                    "offset": prop("integer", "Non-negative pagination offset (default 0).")
                ],
                required: ["scope"]
            )
        ),
        MCPToolDefinition(
            name: "manage_library",
            description: "Performs library maintenance: refresh_metadata (1-50 tracks), rescan (incremental/full), restore_snapshot (AI Recovery rollback), set_clip_offset (-60..60s), or unblock_tracks (clear recommendation skip/block cooldown for 1-50 tracks).",
            group: .librarySearchStats,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Maintenance action.", enumValues: ["refresh_metadata", "rescan", "restore_snapshot", "set_clip_offset", "unblock_tracks"]),
                    "track_id": prop("string", "Single track UUID, smart_hash, or file path."),
                    "track_ids": stringArrayProp("Array of 1-50 track IDs (refresh_metadata / unblock_tracks)."),
                    "mode": prop("string", "For action='rescan': 'incremental' (default) or 'full'.", enumValues: ["incremental", "full"]),
                    "snapshot_id": prop("string", "For action='restore_snapshot': AI Recovery snapshot UUID."),
                    "offset_sec": prop("number", "For action='set_clip_offset': video audio sync offset in seconds (-60.0 to 60.0).")
                ],
                required: ["action"]
            )
        )
    ]

    private static let coverDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "get_covers",
            description: "Reads cover artwork metadata (`mode='info'`, 1 or batch 1-50 targets), native MCP image block for vision inspection (`mode='image'`), or reusable cover preset groups (`mode='groups'`).",
            group: .librarySearchStats,
            inputSchema: objSchema(
                properties: [
                    "mode": prop("string", "Read mode.", enumValues: ["info", "image", "groups"]),
                    "target_type": prop("string", "Target entity type for single info/image.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                    "target_id": prop("string", "Target identifier for single info/image."),
                    "targets": .object([
                        "type": .string("array"),
                        "description": .string("List of 1-50 {target_type, target_id} objects for batch mode='info'."),
                        "items": objSchema(
                            properties: [
                                "target_type": prop("string", "Target entity type.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                                "target_id": prop("string", "Target identifier.")
                            ],
                            required: ["target_type", "target_id"]
                        )
                    ]),
                    "max_dimension": prop("integer", "For mode='image': max pixel width/height (64-2048, default 512)."),
                    "query": prop("string", "For mode='groups': optional filter by group name."),
                    "limit": prop("integer", "For mode='groups': max groups (1-200, default 50)."),
                    "offset": prop("integer", "For mode='groups': pagination offset (default 0).")
                ],
                required: ["mode"]
            )
        ),
        MCPToolDefinition(
            name: "manage_covers",
            description: "Sets (`action='set'`) or clears (`action='clear'`) cover artwork for a single target or batch (up to 25). Supports app custom DB storage (default) or embedding/removing in audio file tags (`storage='file'`, requires Tag Disk Writes permission). Captures AI Recovery snapshots.",
            group: .librarySearchStats,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Cover action.", enumValues: ["set", "clear"]),
                    "target_type": prop("string", "Single target type.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                    "target_id": prop("string", "Single target identifier."),
                    "image_path": prop("string", "For single set: path to image file inside an authorized readable folder."),
                    "storage": prop("string", "'app' (default) or 'file' (track/album audio tags; requires Tag Disk Writes permission).", enumValues: ["app", "file"]),
                    "format": prop("string", "Output format for set: 'jpeg' (default) or 'png'.", enumValues: ["jpeg", "png"]),
                    "max_dimension": prop("integer", "Optional max dimension in pixels for set (64-4096)."),
                    "items": .object([
                        "type": .string("array"),
                        "description": .string("Batch set: 1-25 objects with target_type, target_id, image_path, and optional storage/format/max_dimension."),
                        "items": objSchema(
                            properties: [
                                "target_type": prop("string", "Target entity type.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                                "target_id": prop("string", "Target identifier."),
                                "image_path": prop("string", "Path to source image inside an authorized folder."),
                                "storage": prop("string", "'app' (default) or 'file'.", enumValues: ["app", "file"]),
                                "format": prop("string", "'jpeg' (default) or 'png'.", enumValues: ["jpeg", "png"]),
                                "max_dimension": prop("integer", "Optional max dimension (64-4096).")
                            ],
                            required: ["target_type", "target_id", "image_path"]
                        )
                    ]),
                    "targets": .object([
                        "type": .string("array"),
                        "description": .string("Batch clear: 1-25 objects with target_type, target_id, and optional storage."),
                        "items": objSchema(
                            properties: [
                                "target_type": prop("string", "Target entity type.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                                "target_id": prop("string", "Target identifier."),
                                "storage": prop("string", "'app' (default) or 'file'.", enumValues: ["app", "file"])
                            ],
                            required: ["target_type", "target_id"]
                        )
                    ])
                ],
                required: ["action"]
            )
        ),
        MCPToolDefinition(
            name: "manage_cover_groups",
            description: "Full CRUD and application for reusable cover preset groups: create, rename, delete, add_covers (1-25 files), remove_cover, assign_cover, or apply_group (with match rule, overwrite, dry_run). Enforces case-insensitive unique names and captures AI Recovery snapshots.",
            group: .librarySearchStats,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Cover group action.", enumValues: ["create", "rename", "delete", "add_covers", "remove_cover", "assign_cover", "apply_group"]),
                    "name": prop("string", "For create: unique group name."),
                    "id_or_name": prop("string", "For rename/delete: group UUID or name."),
                    "new_name": prop("string", "For rename: new unique group name."),
                    "group_id_or_name": prop("string", "For add_covers/remove_cover/assign_cover/apply_group: group UUID or name."),
                    "image_paths": stringArrayProp("For add_covers: 1-25 image paths inside authorized readable folders."),
                    "names": stringArrayProp("For add_covers: optional display names matching image_paths order."),
                    "cover_id": prop("string", "For remove_cover/assign_cover: cover UUID stem, display name, or 0-based index."),
                    "target_type": prop("string", "For assign_cover/apply_group: target type.", enumValues: ["track", "album", "artist", "genre", "playlist", "smart_playlist"]),
                    "target_id": prop("string", "For assign_cover: target identifier."),
                    "storage": prop("string", "For assign_cover: 'app' (default) or 'file' (track/album only).", enumValues: ["app", "file"]),
                    "match": prop("string", "For apply_group: matching rule (default 'name_exact').", enumValues: ["name_exact", "name_contains", "index", "round_robin"]),
                    "overwrite": prop("boolean", "For apply_group: overwrite existing custom covers (default false)."),
                    "dry_run": prop("boolean", "For apply_group: preview assignments without mutating (default false).")
                ],
                required: ["action"]
            )
        )
    ]

    // MARK: - Group 4: Lyrics (2 Tools)

    private static let lyricsDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "get_lyrics",
            description: "Reads track lyrics (`mode='track'`) or searches phrase matches across visible tracks (`mode='search'`). For sidecar .lrc files, `include_timestamps=true` (default) returns exact raw UTF-8 .lrc text for lossless round-trip editing with `update_track_lyrics`.",
            group: .lyrics,
            inputSchema: objSchema(
                properties: [
                    "mode": prop("string", "'track' to read one track, 'search' to search across library.", enumValues: ["track", "search"]),
                    "track_id": prop("string", "For mode='track': track UUID, smart_hash, or file path."),
                    "include_timestamps": prop("boolean", "For mode='track': true (default) returns raw .lrc text; false returns plain text lines."),
                    "query": prop("string", "For mode='search': keyword or phrase to search inside lyrics."),
                    "limit": prop("integer", "For mode='search': max matching tracks (1-50, default 20).")
                ]
            )
        ),
        MCPToolDefinition(
            name: "update_track_lyrics",
            description: "Writes or updates the UTF-8 sidecar .lrc lyrics file next to a track (or deletes it when lyrics is null/empty), saving a byte-exact AI Recovery snapshot. Requires Tag Disk Writes permission.",
            group: .lyrics,
            isMutating: true,
            writesToDisk: true,
            confirmCategory: .tagDiskWrites,
            inputSchema: objSchema(
                properties: [
                    "track_id": prop("string", "Track UUID, smart_hash, or file path."),
                    "lyrics": propMulti(["string", "null"], "Full LRC/lyrics text to write, or null/empty string to delete sidecar .lrc file.")
                ],
                required: ["track_id", "lyrics"]
            )
        )
    ]

    // MARK: - Group 2: Playlists & Smart Playlists (5 Tools)

    private static let playlistDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "get_playlists",
            description: "Lists regular and/or smart playlists (with pagination and query filter), or fetches tracks/rules for a single playlist when `id_or_name` is supplied.",
            group: .playlists,
            inputSchema: objSchema(properties: [
                "kind": prop("string", "Playlist kind filter (default 'all').", enumValues: ["all", "playlist", "smart_playlist"]),
                "id_or_name": prop("string", "Optional playlist name or smart playlist UUID/name to fetch full tracks/rules."),
                "query": prop("string", "Optional filter query when listing."),
                "limit": prop("integer", "Max playlists when listing (1-200, default 50)."),
                "offset": prop("integer", "Non-negative pagination offset (default 0).")
            ])
        ),
        MCPToolDefinition(
            name: "manage_playlist",
            description: "Creates (`create`), modifies tracks (`update_tracks`: add/remove/replace/reorder/deduplicate), renames (`rename`), or imports from .m3u/.m3u8 (`import_m3u`) a regular user playlist with AI Recovery snapshots.",
            group: .playlists,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Playlist mutation action.", enumValues: ["create", "update_tracks", "rename", "import_m3u"]),
                    "name": prop("string", "Playlist name (optional override for import_m3u)."),
                    "new_name": prop("string", "For rename: new unique playlist name."),
                    "mode": prop("string", "For update_tracks: mutation mode.", enumValues: ["add", "remove", "replace", "reorder", "deduplicate"]),
                    "track_ids": stringArrayProp("Track UUIDs, smart hashes, or paths (create / update_tracks)."),
                    "file_path": prop("string", "For import_m3u: path to .m3u or .m3u8 file inside an authorized readable folder."),
                    "overwrite": prop("boolean", "For import_m3u: overwrite existing playlist (default false)."),
                    "allow_duplicates": prop("boolean", "Allow duplicate tracks (default false).")
                ],
                required: ["action"]
            )
        ),
        MCPToolDefinition(
            name: "manage_smart_playlist",
            description: "Creates (`create`) or updates (`update`) a unique rule-based smart playlist. Rules: titleContains, artistContains, artistEquals, albumContains, albumEquals, genreContains, genreEquals (exact normalized token match), yearGreaterThan, yearLessThan, yearEquals, durationGreaterThan, durationLessThan, ratingGreaterThan, ratingLessThan, ratingEquals, hasRating, hasLyrics, hasReplayGain, isFavorite.",
            group: .playlists,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Smart playlist action.", enumValues: ["create", "update"]),
                    "id_or_name": prop("string", "For update: existing smart playlist UUID or name."),
                    "name": prop("string", "Unique smart playlist name (case-insensitive)."),
                    "icon": prop("string", "Optional SF Symbol name (default 'sparkles')."),
                    "match_all": prop("boolean", "True = ALL rules (AND); false = ANY rule (OR)."),
                    "rules": .object([
                        "type": .string("array"),
                        "description": .string("Array of rule objects: { \"type\": \"genreContains\", \"value\": \"electronic\" }."),
                        "items": objSchema(
                            properties: [
                                "type": prop("string", "Rule type name."),
                                "value": .object(["description": .string("Rule value (string, number, or boolean).")])
                            ],
                            required: ["type", "value"]
                        )
                    ])
                ],
                required: ["action"]
            )
        ),
        MCPToolDefinition(
            name: "delete_playlist",
            description: "Deletes a regular user playlist (`kind='playlist'`) or smart playlist (`kind='smart_playlist'`). Snapshot is saved to AI Recovery. Requires playlist deletion permission.",
            group: .playlists,
            isMutating: true,
            isDestructive: true,
            confirmCategory: .playlistDeletion,
            inputSchema: objSchema(
                properties: [
                    "kind": prop("string", "Type of playlist to delete.", enumValues: ["playlist", "smart_playlist"]),
                    "id_or_name": prop("string", "Playlist name or smart playlist UUID/name to delete.")
                ],
                required: ["kind", "id_or_name"]
            )
        ),
        MCPToolDefinition(
            name: "export_playlist_m3u",
            description: "Exports a regular playlist or smart playlist as a UTF-8 Extended M3U (.m3u8) file into an authorized writable library folder.",
            group: .playlists,
            isMutating: true,
            writesToDisk: true,
            confirmCategory: .m3uExport,
            inputSchema: objSchema(
                properties: [
                    "name": prop("string", "Playlist name or smart playlist name/UUID to export."),
                    "directory": prop("string", "Target directory inside an authorized watched folder."),
                    "filename": prop("string", "Optional filename without extension (saved as <filename>.m3u8)."),
                    "source_type": prop("string", "Playlist type: 'auto' (default), 'playlist', or 'smart_playlist'.", enumValues: ["auto", "playlist", "smart_playlist"])
                ],
                required: ["name", "directory"]
            )
        )
    ]

    // MARK: - Group 3: Playback, Queue, Favorites & Ratings (5 Tools)

    private static let playbackDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "get_playback_state",
            description: "Returns current track (redacted if hidden), is_playing, position, duration, volume, shuffle, repeat mode, and queue counts. Set include_queue=true and/or include_context_upcoming=true to return full queue lists.",
            group: .playbackQueueFavorites,
            inputSchema: objSchema(properties: [
                "include_queue": prop("boolean", "Include explicit priority queue items (default false)."),
                "include_context_upcoming": prop("boolean", "Include upcoming tracks from active playback context (default false).")
            ])
        ),
        MCPToolDefinition(
            name: "control_playback",
            description: "Controls playback via action enum: play, pause, toggle, next, previous, stop, seek, set_volume, volume_up, volume_down, set_shuffle, set_repeat. Preserves pause state during seek, next, and previous. When action='next' has no remaining tracks, the current track stays loaded and paused with reached_end=true.",
            group: .playbackQueueFavorites,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Control action.", enumValues: ["play", "pause", "toggle", "next", "previous", "stop", "seek", "set_volume", "volume_up", "volume_down", "set_shuffle", "set_repeat"]),
                    "seconds": prop("number", "Target position in seconds (>= 0; clamped within duration; action=seek)."),
                    "volume": prop("number", "Target volume 0.0-1.0 (action=set_volume)."),
                    "delta": prop("number", "Step size 0.001-1.0 (default 0.05; volume_up/volume_down)."),
                    "shuffle": prop("boolean", "Shuffle state (action=set_shuffle)."),
                    "repeat": prop("string", "Repeat mode (action=set_repeat).", enumValues: ["off", "one", "all"])
                ],
                required: ["action"]
            )
        ),
        MCPToolDefinition(
            name: "play_items",
            description: "Starts playback immediately from track IDs, a playlist, smart playlist, album, artist, or cue_album. For source='tracks', tracks after start_index are placed directly into the explicit queue (`queue_items`); container sources populate `upcoming_from_context`.",
            group: .playbackQueueFavorites,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "source": prop("string", "Source type to play.", enumValues: ["tracks", "playlist", "smart_playlist", "album", "artist", "cue_album"]),
                    "track_ids": stringArrayProp("Track UUIDs/hashes/paths when source=tracks."),
                    "name": prop("string", "Playlist, smart playlist, album, artist, or CUE album name."),
                    "start_index": prop("integer", "0-based starting track index (default 0).")
                ],
                required: ["source"]
            )
        ),
        MCPToolDefinition(
            name: "modify_queue",
            description: "Adds tracks to queue (play_next or append), removes tracks, moves an item to a 0-based destination index, or clears the explicit queue.",
            group: .playbackQueueFavorites,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Queue modification action.", enumValues: ["play_next", "append", "remove", "move", "clear"]),
                    "track_ids": stringArrayProp("Track UUIDs/hashes/paths for play_next, append, or remove."),
                    "from_index": prop("integer", "0-based source index for action=move."),
                    "to_index": prop("integer", "0-based destination index for action=move.")
                ],
                required: ["action"]
            )
        ),
        MCPToolDefinition(
            name: "manage_favorites_and_ratings",
            description: "Marks/unmarks favorites (`action='set_favorite'`) or sets/clears 1-5 star ratings (`action='set_rating'`, single track or batch 1-25 via `updates`; optional `write_to_file=true` requires Tag Disk Writes permission). Captures AI Recovery snapshots.",
            group: .playbackQueueFavorites,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "action": prop("string", "Action to perform.", enumValues: ["set_favorite", "set_rating"]),
                    "track_ids": stringArrayProp("For set_favorite: track UUIDs, smart hashes, or paths."),
                    "is_favorite": prop("boolean", "For set_favorite: true to add, false to remove."),
                    "track_id": prop("string", "For single set_rating: track UUID, smart_hash, or path."),
                    "stars": propMulti(["integer", "null"], "For single set_rating: 1-5, or 0/null to clear."),
                    "updates": .object([
                        "type": .string("array"),
                        "description": .string("For batch set_rating: 1-25 objects with track_id and stars (1-5 or 0/null)."),
                        "items": objSchema(
                            properties: [
                                "track_id": prop("string", "Track UUID, smart_hash, or file path."),
                                "stars": propMulti(["integer", "null"], "1-5, or 0/null to clear.")
                            ],
                            required: ["track_id"]
                        )
                    ]),
                    "write_to_file": prop("boolean", "For set_rating: also write rating tag into audio file(s) on disk (requires Tag Disk Writes permission).")
                ],
                required: ["action"]
            )
        )
    ]

    // MARK: - Group 5: Audio File Tags (2 Tools)

    private static let tagDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "read_file_tags",
            description: "Reads live metadata tags (raw string fields plus parsed year_int, track_number_int, rating_stars, has_embedded_cover) directly from disk for a single track (`track_id`) or batch 1-25 (`track_ids`).",
            group: .audioTagEditing,
            inputSchema: objSchema(properties: [
                "track_id": prop("string", "Single track UUID, smart_hash, or file path."),
                "track_ids": stringArrayProp("Batch of 1-25 track UUIDs, smart hashes, or file paths.")
            ])
        ),
        MCPToolDefinition(
            name: "update_file_tags",
            description: "Atomically edits text metadata tags directly in up to 25 audio files on disk via MetadataWriter with AI Recovery snapshot. Passing an integer year or track_number preserves existing extended suffixes (e.g. 2020 on '2017-07-14' -> '2020-07-14'; 5 on '1/12' -> '5/12'); passing a string replaces verbatim.",
            group: .audioTagEditing,
            isMutating: true,
            writesToDisk: true,
            confirmCategory: .tagDiskWrites,
            inputSchema: objSchema(
                properties: [
                    "edits": .object([
                        "type": .string("array"),
                        "description": .string("List of tag edit objects (max 25). Only supplied fields are modified; cover art is preserved."),
                        "items": objSchema(
                            properties: [
                                "track_id": prop("string", "Track UUID, smart_hash, or file path."),
                                "title": prop("string", "New track title."),
                                "artist": prop("string", "New artist."),
                                "album": prop("string", "New album."),
                                "album_artist": prop("string", "New album artist (empty string to clear)."),
                                "year": propMulti(["string", "integer", "null"], "Release year or full date string. Integer preserves date suffix; string replaces verbatim; 0/null/empty clears."),
                                "genre": prop("string", "New genre (empty string to clear)."),
                                "track_number": propMulti(["string", "integer", "null"], "Track number or 'N/Total'. Integer preserves '/Total' suffix; string replaces verbatim; 0/null/empty clears.")
                            ],
                            required: ["track_id"]
                        )
                    ])
                ],
                required: ["edits"]
            )
        )
    ]

    // MARK: - Group 6: Quality, ReplayGain, DSP, Spatial & Output Hardware (4 Tools)

    private static let dspDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "analyze_audio",
            description: "Runs audio analysis: `mode='quality'` (FakeDetector + signal clipping/DC/silence, 1 or batch 1-10 tracks) or `mode='replaygain'` (loudness scan in LUFS/dB/peak, 1 or batch 1-25 tracks).",
            group: .qualityAndAudioDSP,
            inputSchema: objSchema(
                properties: [
                    "mode": prop("string", "Analysis mode.", enumValues: ["quality", "replaygain"]),
                    "track_id": prop("string", "Single track UUID, smart_hash, or path."),
                    "track_ids": stringArrayProp("Batch track IDs (1-10 for quality, 1-25 for replaygain)."),
                    "force_recalculate": prop("boolean", "For mode='replaygain': bypass loudness cache (default false).")
                ],
                required: ["mode"]
            )
        ),
        MCPToolDefinition(
            name: "get_audio_state",
            description: "Returns full audio state: equalizer, eq_presets, effects (Reverb/Delay), spatial (3D Spatial Audio), playback_modes (Gapless/Crossfade/Silence Skip/ReplayGain), and output_hardware (CoreAudio devices, sample rate, Hog Mode, Direct Mode).",
            group: .qualityAndAudioDSP,
            inputSchema: objSchema(properties: [
                "sections": stringArrayProp("Optional subset: all (default), equalizer, eq_presets, effects, spatial, playback_modes, output_hardware."),
                "query": prop("string", "Optional filter for eq_presets."),
                "limit": prop("integer", "Max eq_presets to return (1-200, default 50)."),
                "offset": prop("integer", "Offset for eq_presets (default 0).")
            ])
        ),
        MCPToolDefinition(
            name: "configure_audio",
            description: "Configures one audio section with strict validation and full AI Recovery snapshot: `equalizer` (+ auto_apply_by_genre), `eq_preset` (apply/save/update/delete), `effects` (Reverb/Delay), `spatial` (3D Spatial Audio), `playback_modes` (Gapless/Crossfade/Silence Skip/RG), or `output_hardware` (device_uid/auto_sample_rate/hog_mode/direct_mode; asks confirmation if Confirm UI & Settings is enabled).",
            group: .qualityAndAudioDSP,
            isMutating: true,
            inputSchema: objSchema(
                properties: [
                    "section": prop("string", "Audio section to configure.", enumValues: ["equalizer", "eq_preset", "effects", "spatial", "playback_modes", "output_hardware"]),
                    // Equalizer & EQ Preset
                    "enabled": prop("boolean", "Enable/disable equalizer or spatial audio."),
                    "gains": .object([
                        "type": .string("array"),
                        "description": .string("Exactly 10 EQ band gains in dB (-12.0 to +12.0)."),
                        "items": .object(["type": .string("number")])
                    ]),
                    "clear_active_preset": prop("boolean", "For equalizer: detach active_preset_id."),
                    "auto_apply_by_genre": prop("boolean", "For equalizer: toggle auto-applying EQ presets by track genre."),
                    "preset_action": prop("string", "For eq_preset: action.", enumValues: ["apply", "save", "update", "delete"]),
                    "id_or_name": prop("string", "For eq_preset apply/update/delete: preset UUID or name."),
                    "name": prop("string", "For eq_preset save/update: unique preset name."),
                    "genres": stringArrayProp("For eq_preset save/update: associated genre names."),
                    // Effects
                    "reverb_preset": prop("string", "For effects: Reverb preset.", enumValues: ["off", "smallRoom", "mediumRoom", "largeRoom", "mediumHall", "largeHall", "mediumChamber", "largeChamber", "plate", "cathedral"]),
                    "reverb_wet_dry": prop("number", "For effects: Reverb wet/dry (0-100)."),
                    "delay_enabled": prop("boolean", "For effects: toggle Delay."),
                    "delay_time": prop("number", "For effects: Delay time in seconds (0.01-2.0)."),
                    "delay_feedback": prop("number", "For effects: Delay feedback % (0-60; up to 100 in advanced)."),
                    "delay_low_pass_cutoff": prop("number", "For effects: Delay low-pass Hz (1000-20000)."),
                    "delay_wet_dry": prop("number", "For effects: Delay wet/dry (0-100)."),
                    // 3D Spatial Audio
                    "reset": prop("boolean", "For spatial: reset spatial settings before applying overrides."),
                    "algorithm": prop("string", "For spatial: rendering algorithm.", enumValues: ["equalPower", "spherical", "hrtf", "hrtfHQ", "soundField"]),
                    "stereo_speakers": prop("boolean", "For spatial: virtual stereo speakers mode."),
                    "speaker_spread_m": prop("number", "For spatial: speaker spread in meters (0.5-10.0)."),
                    "pan_m": prop("number", "For spatial: horizontal pan in meters (-10.0 to 10.0)."),
                    "distance_m": prop("number", "For spatial: distance in meters (0.5-25.0)."),
                    "elevation_m": prop("number", "For spatial: elevation in meters (-5.0 to 5.0)."),
                    "room_preset": prop("string", "For spatial: room preset.", enumValues: ["off", "smallRoom", "mediumRoom", "largeRoom", "mediumHall", "largeHall", "cathedral", "plate"]),
                    "reverb_blend_pct": prop("number", "For spatial: room reverb blend % (0-100)."),
                    "obstruction_db": prop("number", "For spatial: obstruction attenuation dB (-40 to 0)."),
                    "occlusion_db": prop("number", "For spatial: occlusion attenuation dB (-40 to 0)."),
                    "rolloff": prop("number", "For spatial: distance rolloff factor (0.0-2.0)."),
                    // Playback modes
                    "gapless_enabled": prop("boolean", "For playback_modes: toggle gapless playback."),
                    "gapless_threshold_db": prop("number", "For playback_modes: gapless threshold dB (-60 to 0)."),
                    "crossfade_enabled": prop("boolean", "For playback_modes: toggle crossfade."),
                    "crossfade_duration_sec": prop("number", "For playback_modes: crossfade duration seconds (1-20)."),
                    "silence_skip_enabled": prop("boolean", "For playback_modes: toggle silence skipping."),
                    "silence_skip_threshold_db": prop("number", "For playback_modes: silence skip threshold dB (-80 to -20)."),
                    "rg_mode": prop("string", "For playback_modes: ReplayGain mode.", enumValues: ["off", "track", "album"]),
                    "auto_volume_leveling": prop("boolean", "For playback_modes: toggle auto volume leveling."),
                    // Output hardware
                    "device_uid": propMulti(["string", "null"], "For output_hardware: CoreAudio device UID from get_audio_state, or null for System Default."),
                    "auto_sample_rate": prop("boolean", "For output_hardware: auto-switch DAC sample rate to match track."),
                    "hog_mode": prop("boolean", "For output_hardware: exclusive CoreAudio Hog Mode."),
                    "direct_mode": prop("boolean", "For output_hardware: Direct Mode hardware volume control.")
                ],
                required: ["section"]
            )
        ),
        MCPToolDefinition(
            name: "set_replaygain",
            description: "Updates or clears ReplayGain values (track/album gain & peak) in Melodica's database/cache for 1-25 tracks with AI Recovery snapshot.",
            group: .qualityAndAudioDSP,
            isMutating: true,
            inputSchema: objSchema(properties: [
                "track_id": prop("string", "Single track UUID, smart_hash, or file path."),
                "track_gain_db": propMulti(["number", "null"], "Track gain in dB (-48..48) or null."),
                "track_peak": propMulti(["number", "null"], "Track peak (>0..10) or null."),
                "album_gain_db": propMulti(["number", "null"], "Album gain in dB (-48..48) or null."),
                "album_peak": propMulti(["number", "null"], "Album peak (>0..10) or null."),
                "updates": .object([
                    "type": .string("array"),
                    "description": .string("Batch of 1-25 ReplayGain update objects."),
                    "items": objSchema(
                        properties: [
                            "track_id": prop("string", "Track UUID, smart_hash, or path."),
                            "track_gain_db": propMulti(["number", "null"], "Track gain in dB (-48..48) or null."),
                            "track_peak": propMulti(["number", "null"], "Track peak (>0..10) or null."),
                            "album_gain_db": propMulti(["number", "null"], "Album gain in dB (-48..48) or null."),
                            "album_peak": propMulti(["number", "null"], "Album peak (>0..10) or null.")
                        ],
                        required: ["track_id"]
                    )
                ])
            ])
        )
    ]

    // MARK: - Group 7: App UI & Settings (2 Tools)

    private static let uiDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "get_ui_state",
            description: "Returns current Melodica theme, animation style, 6 Liquid Glass surface presets, visualization_mode, sort field, search text, language, is_playing, and watched folders count.",
            group: .appUIAndSettings,
            inputSchema: objSchema(properties: [:])
        ),
        MCPToolDefinition(
            name: "control_ui",
            description: "Navigates Melodica UI (section, search_text, toggle_lyrics, toggle_mini_player) and updates appearance (theme, animation_style, liquid_glass_preset, individual 6 liquid_glass_surfaces, visualization_mode). MCP Bridge settings remain strictly locked.",
            group: .appUIAndSettings,
            isMutating: true,
            requiresUISettingsControl: true,
            confirmCategory: .uiSettingsChange,
            inputSchema: objSchema(properties: [
                "section": prop("string", "Library section/sort field to display.", enumValues: Track.SortField.allCases.map(\.rawValue)),
                "search_text": prop("string", "Text to place in Melodica's search field."),
                "toggle_lyrics": prop("boolean", "Toggle right lyrics panel."),
                "toggle_mini_player": prop("boolean", "Toggle mini player."),
                "theme": prop("string", "Main UI theme.", enumValues: ["default", "liquid_glass"]),
                "animation_style": prop("string", "Animation mode.", enumValues: ["standard", "immersive"]),
                "liquid_glass_preset": prop("string", "Apply preset to all 6 Liquid Glass surfaces.", enumValues: LiquidGlassSurfacePreset.allCases.map(\.rawValue)),
                "liquid_glass_surfaces": .object([
                    "type": .string("object"),
                    "description": .string("Map of individual surface names (sidebar, player_bar, search_bar, detail_header, cards, controls) to preset raw values.")
                ]),
                "visualization_mode": prop("string", "Visualizer mode.", enumValues: ["off", "spectrum", "waveform", "circular"])
            ])
        )
    ]
}
#endif
