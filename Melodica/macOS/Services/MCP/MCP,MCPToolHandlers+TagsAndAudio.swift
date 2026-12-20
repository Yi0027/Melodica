// MCP,MCPToolHandlers+TagsAndAudio.swift
// Implementations for Group 5 (Disk Tag Editing), Group 6 (FakeDetector Quality & Audio DSP), and Group 7 (UI & Settings).

#if os(macOS)
import Foundation

@MainActor
enum MCPToolHandlersTagsAndAudio {

    // MARK: - Group 5: Audio File Tags (Disk)

    private static func mergeIntegerYear(_ yearInt: Int, existing: String) -> String {
        let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4 else { return String(yearInt) }
        let prefix = trimmed.prefix(4)
        guard prefix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return String(yearInt) }
        let suffix = trimmed.dropFirst(4)
        guard !suffix.isEmpty else { return String(yearInt) }
        return String(format: "%04d", yearInt) + suffix
    }

    private static func mergeIntegerTrackNumber(_ number: Int, existing: String) -> String {
        let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("/") else { return String(number) }
        let parts = trimmed.split(separator: "/", maxSplits: 1)
        if parts.count == 2 {
            let suffix = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty {
                return "\(number)/\(suffix)"
            }
        }
        return String(number)
    }

    static func readFileTags(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        if let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty {
            guard refs.count <= 25 else {
                throw MCPError.invalidParams("Maximum 25 tracks can have file tags read in a single call.")
            }
            var tracks: [MCPJSONValue] = []
            var errors: [MCPJSONValue] = []
            for ref in refs {
                do {
                    tracks.append(try await readSingleFileTags(ref: ref, policy: policy, libraryVM: libraryVM))
                } catch let err as MCPError {
                    errors.append(.object([
                        "track_id": .string(ref),
                        "error": .string(err.message)
                    ]))
                }
            }
            return .object([
                "requested_count": .int(refs.count),
                "read_count": .int(tracks.count),
                "error_count": .int(errors.count),
                "tracks": .array(tracks),
                "errors": .array(errors)
            ])
        }

        guard let ref = args["track_id"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: track_id or track_ids (1-25 items).")
        }
        return try await readSingleFileTags(ref: ref, policy: policy, libraryVM: libraryVM)
    }

    private static func readSingleFileTags(
        ref: String,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
        guard !policy.isTrackMetadataOnly(track) else {
            throw MCPError.permissionDenied("Track is in a Metadata-Only folder; direct file reads are restricted.")
        }
        guard track.cueStartTime == nil else {
            throw MCPError.invalidParams("Virtual CUE tracks do not have standalone editable audio tag headers.")
        }

        let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
        let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
        defer {
            if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
        }

        let tags = try await MetadataWriter.readTags(from: track.url)
        return .object([
            "track_id": .string(track.id.uuidString),
            "file_path": .string(track.url.path),
            "title": .string(tags.title),
            "artist": .string(tags.artist),
            "album": .string(tags.album),
            "album_artist": .string(tags.albumArtist),
            "year": .string(tags.year),
            "year_int": TrackTags.parseYearInt(tags.year).map { .int($0) } ?? .null,
            "genre": .string(tags.genre),
            "track_number": .string(tags.trackNumber),
            "track_number_int": TrackTags.parseTrackNumberInt(tags.trackNumber).map { .int($0) } ?? .null,
            "rating_stars": tags.ratingStars.map { .int($0) } ?? .null,
            "has_embedded_cover": .bool(tags.coverData != nil),
            "is_mp3": .bool(tags.isMP3)
        ])
    }

    static func updateFileTags(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        guard let editsArray = args["edits"]?.arrayValue, !editsArray.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty array argument: edits")
        }
        guard editsArray.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 tracks can be tagged in a single call.")
        }

        struct PreparedEdit {
            let track: Track
            let before: TrackTags
            let payload: TagEditPayload
            let summaryLine: String
        }

        var prepared: [PreparedEdit] = []
        for item in editsArray {
            guard let obj = item.objectValue,
                  let ref = obj["track_id"]?.stringValue else {
                throw MCPError.invalidParams("Each edit entry requires 'track_id'.")
            }
            let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
            guard track.cueStartTime == nil else {
                throw MCPError.invalidParams("Cannot write tags to virtual CUE track '\(track.title)'.")
            }
            guard policy.canWriteToPath(track.url.path) else {
                throw MCPError.permissionDenied("File '\(track.url.path)' is not writable under current Privacy & Path Scope rules.")
            }

            let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
            let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
            let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
            let beforeTags: TrackTags
            do {
                beforeTags = try await MetadataWriter.readTags(from: track.url)
                if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
            } catch {
                if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
                if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
                throw MCPError.executionFailed("Failed to read existing tags from '\(track.fileName)': \(error.localizedDescription)")
            }

            let newTitle = obj["title"]?.stringValue ?? beforeTags.title
            let newArtist = obj["artist"]?.stringValue ?? beforeTags.artist
            let newAlbum = obj["album"]?.stringValue ?? beforeTags.album
            let newAlbumArtist = obj["album_artist"]?.stringValue ?? beforeTags.albumArtist
            let newYear: String
            if let val = obj["year"] {
                switch val {
                case .null:
                    newYear = ""
                case .int(let y):
                    guard y >= 0 else {
                        throw MCPError.invalidParams("'year' must be non-negative or a string.")
                    }
                    newYear = y > 0 ? mergeIntegerYear(y, existing: beforeTags.year) : ""
                case .string(let s):
                    newYear = s
                default:
                    throw MCPError.invalidParams("'year' must be a string (e.g. '2020' or '2017-07-14'), integer, or null.")
                }
            } else {
                newYear = beforeTags.year
            }

            let newGenre = obj["genre"]?.stringValue ?? beforeTags.genre

            let newTrackNum: String
            if let val = obj["track_number"] {
                switch val {
                case .null:
                    newTrackNum = ""
                case .int(let n):
                    guard n >= 0 else {
                        throw MCPError.invalidParams("'track_number' must be non-negative or a string.")
                    }
                    newTrackNum = n > 0 ? mergeIntegerTrackNumber(n, existing: beforeTags.trackNumber) : ""
                case .string(let s):
                    newTrackNum = s
                default:
                    throw MCPError.invalidParams("'track_number' must be a string (e.g. '5' or '1/12'), integer, or null.")
                }
            } else {
                newTrackNum = beforeTags.trackNumber
            }

            let payload = TagEditPayload(
                title: newTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                artist: newArtist.trimmingCharacters(in: .whitespacesAndNewlines),
                album: newAlbum.trimmingCharacters(in: .whitespacesAndNewlines),
                albumArtist: newAlbumArtist.trimmingCharacters(in: .whitespacesAndNewlines),
                year: newYear.trimmingCharacters(in: .whitespacesAndNewlines),
                genre: newGenre.trimmingCharacters(in: .whitespacesAndNewlines),
                trackNumber: newTrackNum.trimmingCharacters(in: .whitespacesAndNewlines),
                coverChange: .keep,
                targetID3Version: beforeTags.isMP3 ? beforeTags.id3Version : nil
            )

            prepared.append(PreparedEdit(
                track: track,
                before: beforeTags,
                payload: payload,
                summaryLine: "\(track.fileName): \(payload.artist) — \(payload.title) [\(payload.album), \(payload.genre), \(payload.year)]"
            ))
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Write Tags to \(prepared.count) Audio File(s)",
            summary: "MetadataWriter will atomically rewrite header tags on disk (verified audio stream).",
            details: prepared.map(\.summaryLine),
            targetPaths: prepared.map { $0.track.url.path }
        )

        if config.autoCaptureRecoverySnapshots {
            let entries = prepared.map { item in
                MCPTrackTagSnapshotEntry(
                    trackID: item.track.id.uuidString,
                    filePath: item.track.url.path,
                    title: item.before.title,
                    artist: item.before.artist,
                    album: item.before.album,
                    albumArtist: item.before.albumArtist,
                    year: item.before.year,
                    genre: item.before.genre,
                    trackNumber: item.before.trackNumber,
                    isMP3: item.before.isMP3,
                    id3VersionRaw: item.before.id3Version?.rawValue
                )
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .trackTags,
                summary: "Before editing tags on \(entries.count) audio file(s)",
                targetCount: entries.count,
                payload: .trackTags(entries)
            )
        }

        var results: [MCPJSONValue] = []
        for item in prepared {
            let folderURL = libraryVM.watchedFolders.first(where: { item.track.url.path.hasPrefix($0.url.path) })?.url
            let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
            let startedFile = SecurityScopeManager.shared.startAccessing(item.track.url)
            let writeResult = await MetadataWriter.writeTagsAsync(item.payload, to: item.track.url)
            if startedFile { SecurityScopeManager.shared.stopAccessing(item.track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }

            switch writeResult {
            case .success:
                let newHash = SmartTrackIDService.makeHash(for: item.track.url)
                let updated = libraryVM.applyWrittenTags(
                    for: item.track,
                    payload: item.payload,
                    newSmartHash: newHash,
                    playerVM: playerVM
                )
                results.append(.object([
                    "track_id": .string(updated.id.uuidString),
                    "file_name": .string(updated.fileName),
                    "status": .string("written"),
                    "year": .string(item.payload.year),
                    "track_number": .string(item.payload.trackNumber)
                ]))
            case .failure(let err):
                results.append(.object([
                    "track_id": .string(item.track.id.uuidString),
                    "file_name": .string(item.track.fileName),
                    "status": .string("failed"),
                    "error": .string(err.localizedDescription)
                ]))
            }
        }

        return .object([
            "processed_count": .int(results.count),
            "results": .array(results)
        ])
    }

    // MARK: - Group 6: FakeDetector Quality & Audio DSP

    static func analyzeAudio(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        guard let mode = args["mode"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: mode ('quality' or 'replaygain').")
        }
        switch mode {
        case "replaygain":
            return try await scanReplayGain(args: args, policy: policy, libraryVM: libraryVM)
        case "quality":
            if let refs = args["track_ids"]?.stringArrayValue(), !refs.isEmpty {
                guard refs.count <= 10 else {
                    throw MCPError.invalidParams("Maximum 10 tracks can be quality-analyzed in a single call.")
                }
                var results: [MCPJSONValue] = []
                var errors: [MCPJSONValue] = []
                for ref in refs {
                    do {
                        results.append(try await analyzeSingleTrackQuality(ref: ref, policy: policy, libraryVM: libraryVM))
                    } catch let err as MCPError {
                        errors.append(.object([
                            "track_id": .string(ref),
                            "error": .string(err.message)
                        ]))
                    }
                }
                return .object([
                    "requested_count": .int(refs.count),
                    "analyzed_count": .int(results.count),
                    "error_count": .int(errors.count),
                    "results": .array(results),
                    "errors": .array(errors)
                ])
            }
            guard let ref = args["track_id"]?.stringValue else {
                throw MCPError.invalidParams("mode='quality' requires 'track_id' or 'track_ids' (1-10 items).")
            }
            return try await analyzeSingleTrackQuality(ref: ref, policy: policy, libraryVM: libraryVM)
        default:
            throw MCPError.invalidParams("Invalid mode '\(mode)'. Allowed: quality, replaygain.")
        }
    }

    private static func analyzeSingleTrackQuality(
        ref: String,
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
        guard !policy.isTrackMetadataOnly(track) else {
            throw MCPError.permissionDenied("Track is in a Metadata-Only folder; audio inspection is restricted.")
        }
        guard track.cueStartTime == nil else {
            throw MCPError.invalidParams("FakeDetector requires a standalone audio file URL (CUE subtracks are not analyzed individually).")
        }

        let folderURL = libraryVM.watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
        let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
        defer {
            if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
        }

        async let bitrateTask = BitrateAnalyzer.analyzeURL(track.url)
        let qualityTask = Task.detached(priority: .userInitiated) {
            QualityAnalyzer.analyze(track.url)
        }

        let bitrateResult = await bitrateTask
        let qualityResult = await qualityTask.value

        guard let bitrateResult else {
            throw MCPError.executionFailed("Could not analyze audio file '\(track.fileName)'.")
        }

        var dict: [String: MCPJSONValue] = [
            "track_id": .string(track.id.uuidString),
            "title": .string(track.title),
            "artist": .string(track.artist),
            "container_format": .string(bitrateResult.containerFormat),
            "sample_rate_hz": .int(bitrateResult.sampleRate),
            "declared_kbps": bitrateResult.declaredKbps.map { .int($0) } ?? .null,
            "declared_source": .string(bitrateResult.declaredSource),
            "effective_kbps": .int(bitrateResult.effectiveKbps),
            "cutoff_hz": .double(bitrateResult.cutoffHz.rounded()),
            "verdict_code": .string(bitrateResult.verdict.rawValue),
            "verdict_label": .string(bitrateResult.verdict.localized),
            "suspicion_score": .int(bitrateResult.score),
            "confidence": .string(bitrateResult.confidence),
            "is_upsampled": .bool(bitrateResult.isUpsampled),
            "is_brickwall": .bool(bitrateResult.isBrickwall),
            "reasons": .array(bitrateResult.reasons.map { .string($0) })
        ]

        if let upsampledFrom = bitrateResult.upsampledFrom {
            dict["upsampled_from_hz"] = .int(upsampledFrom)
        }

        if let q = qualityResult {
            dict["signal_quality"] = .object([
                "has_clipping": .bool(q.hasClipping),
                "clipping_percentage": .double((q.clippingPercentage * 1000).rounded() / 1000),
                "has_dc_offset": .bool(q.hasDCOffset),
                "dc_offset_value": .double(q.dcOffsetValue),
                "has_silence_issue": .bool(q.hasSilenceIssue),
                "leading_silence_sec": .double((q.leadingSilenceSec * 100).rounded() / 100),
                "trailing_silence_sec": .double((q.trailingSilenceSec * 100).rounded() / 100)
            ])
        }

        return .object(dict)
    }

    static func getAudioState(args: [String: MCPJSONValue]) throws -> MCPJSONValue {
        let allowedSections: Set<String> = ["all", "equalizer", "eq_presets", "effects", "spatial", "playback_modes", "output_hardware"]
        let requested: Set<String>
        if let arr = args["sections"]?.stringArrayValue(), !arr.isEmpty {
            for s in arr where !allowedSections.contains(s) {
                throw MCPError.invalidParams("Invalid audio state section '\(s)'. Allowed: \(allowedSections.sorted().joined(separator: ", ")).")
            }
            requested = arr.contains("all")
                ? Set(["equalizer", "eq_presets", "effects", "spatial", "playback_modes", "output_hardware"])
                : Set(arr)
        } else {
            requested = Set(["equalizer", "eq_presets", "effects", "spatial", "playback_modes", "output_hardware"])
        }

        let eq = EqualizerManager.shared
        let presets = EQPresetManager.shared
        let fx = AudioEffectsManager.shared
        let settings = SettingsManager.shared
        var out: [String: MCPJSONValue] = [:]

        if requested.contains("equalizer") {
            out["equalizer"] = .object([
                "enabled": .bool(eq.isEnabled),
                "active_preset_id": presets.activePresetID.map { .string($0.uuidString) } ?? .null,
                "auto_apply_by_genre": .bool(presets.autoApplyByGenre),
                "bands": .array(eq.bands.map { band in
                    .object([
                        "frequency_hz": .int(band.frequency),
                        "label": .string(band.label),
                        "gain_db": .double((Double(band.gain) * 100).rounded() / 100)
                    ])
                })
            ])
        }

        if requested.contains("eq_presets") {
            out["eq_presets"] = try listEQPresets(args: args)
        }

        if requested.contains("effects") {
            out["effects"] = .object([
                "reverb": .object([
                    "preset": .string(fx.reverbPreset),
                    "wet_dry_pct": .double(Double(fx.reverbWetDry))
                ]),
                "delay": .object([
                    "enabled": .bool(fx.delayEnabled),
                    "time_sec": .double(Double(fx.delayTime)),
                    "feedback_pct": .double(Double(fx.delayFeedback)),
                    "low_pass_cutoff_hz": .double(Double(fx.delayLowPassCutoff)),
                    "wet_dry_pct": .double(Double(fx.delayWetDry))
                ])
            ])
        }

        if requested.contains("spatial") {
            out["spatial"] = .object([
                "enabled": .bool(settings.spatialAudioEnabled),
                "algorithm": .string(settings.spatialAlgorithm),
                "stereo_speakers": .bool(settings.spatialStereoSpeakers),
                "speaker_spread_m": .double((Double(settings.spatialSpeakerSpread) * 100).rounded() / 100),
                "pan_m": .double((Double(settings.spatialPan) * 100).rounded() / 100),
                "distance_m": .double((Double(settings.spatialDistance) * 100).rounded() / 100),
                "elevation_m": .double((Double(settings.spatialElevation) * 100).rounded() / 100),
                "room_preset": .string(settings.spatialRoomPreset),
                "reverb_blend_pct": .double((Double(settings.spatialReverbBlend) * 100).rounded() / 100),
                "obstruction_db": .double((Double(settings.spatialObstruction) * 100).rounded() / 100),
                "occlusion_db": .double((Double(settings.spatialOcclusion) * 100).rounded() / 100),
                "rolloff": .double((Double(settings.spatialRolloff) * 100).rounded() / 100)
            ])
        }

        if requested.contains("playback_modes") {
            out["playback_modes"] = .object([
                "gapless_enabled": .bool(settings.gaplessEnabled),
                "gapless_threshold_db": .double(settings.gaplessThreshold),
                "crossfade_enabled": .bool(settings.crossfadeEnabled),
                "crossfade_duration_sec": .double(settings.crossfadeDuration),
                "silence_skip_enabled": .bool(settings.silenceSkipEnabled),
                "silence_skip_threshold_db": .double(settings.silenceSkipThreshold),
                "rg_mode": .string(settings.rgMode),
                "auto_volume_leveling": .bool(settings.autoVolumeLevelingEnabled)
            ])
        }

        if requested.contains("output_hardware") {
            let hw = AudioHardwareManager.shared
            hw.refreshDevices()
            let hogStateStr: String
            switch hw.hogModeState {
            case .inactive: hogStateStr = "inactive"
            case .armedWaitingForPlayback: hogStateStr = "armed"
            case .active(_, let dev): hogStateStr = "active:\(dev)"
            case .unsupported(let r): hogStateStr = "unsupported:\(r)"
            case .busyByAnotherApp(let pid): hogStateStr = "busy_pid:\(pid)"
            case .failed(let st): hogStateStr = "failed:\(st)"
            }
            let volModeStr: String
            switch hw.activeVolumeMode {
            case .standard: volModeStr = "standard"
            case .directHardware(let dev): volModeStr = "direct_hardware:\(dev)"
            case .directSoftware: volModeStr = "direct_software"
            }
            out["output_hardware"] = .object([
                "selected_device_uid": settings.selectedAudioDeviceUID.map { .string($0) } ?? .null,
                "active_device_name": .string(hw.activeDeviceName),
                "active_hardware_sample_rate_hz": .double(hw.activeHardwareSampleRate),
                "active_track_sample_rate_hz": .double(hw.activeTrackSampleRate),
                "auto_sample_rate": .bool(settings.autoSampleRateEnabled),
                "hog_mode_enabled": .bool(settings.hogModeEnabled),
                "hog_mode_state": .string(hogStateStr),
                "direct_mode_enabled": .bool(settings.directModeEnabled),
                "active_volume_mode": .string(volModeStr),
                "is_headphones": .bool(hw.isActiveDeviceHeadphones),
                "devices": .array(hw.outputDevices.map { dev in
                    var dObj: [String: MCPJSONValue] = [
                        "uid": .string(dev.uid),
                        "name": .string(dev.name),
                        "transport": .string(dev.transport.rawValue),
                        "current_sample_rate_hz": .double(dev.currentSampleRate),
                        "discrete_sample_rates_hz": .array(dev.discreteSampleRates.map { .double($0) }),
                        "supports_hog_mode": .bool(dev.supportsHogMode),
                        "supports_hardware_volume": .bool(dev.supportsHardwareVolume),
                        "is_default": .bool(dev.isDefault)
                    ]
                    if let reason = dev.hogModeUnsupportedReason {
                        dObj["hog_unsupported_reason"] = .string(reason)
                    }
                    return .object(dObj)
                })
            ])
        }

        return .object(out)
    }

    static func configureAudio(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig
    ) async throws -> MCPJSONValue {
        guard let section = args["section"]?.stringValue else {
            throw MCPError.invalidParams("Missing required argument: section ('equalizer', 'eq_preset', 'effects', 'spatial', 'playback_modes', or 'output_hardware').")
        }

        switch section {
        case "equalizer":
            let eq = EqualizerManager.shared
            let newEnabled = args["enabled"]?.boolValue
            let clearPreset = args["clear_active_preset"]?.boolValue ?? false
            let autoApply = args["auto_apply_by_genre"]?.boolValue
            let parsedGains: [Float]?
            if let gainsVal = args["gains"] {
                parsedGains = try parseValidatedEQGains(gainsVal, expectedCount: eq.bands.count)
            } else {
                parsedGains = nil
            }
            guard newEnabled != nil || parsedGains != nil || clearPreset || autoApply != nil else {
                throw MCPError.invalidParams("Provide 'enabled', 'gains', 'clear_active_preset', and/or 'auto_apply_by_genre'.")
            }
            captureAudioSnapshotIfNeeded(toolName: def.name, summary: "Before modifying Equalizer", config: config)
            if let parsedGains {
                for i in 0..<eq.bands.count {
                    eq.bands[i].gain = parsedGains[i]
                }
                EQPresetManager.shared.syncActivePresetState()
            }
            if clearPreset {
                EQPresetManager.shared.activePresetID = nil
            }
            if let autoApply {
                EQPresetManager.shared.autoApplyByGenre = autoApply
                EQPresetManager.shared.save()
            }
            if let newEnabled {
                eq.isEnabled = newEnabled
            }
            eq.save()
            NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)
            return try getAudioState(args: ["sections": .array([.string("equalizer")])])

        case "eq_preset":
            guard let presetAction = args["preset_action"]?.stringValue else {
                throw MCPError.invalidParams("section='eq_preset' requires 'preset_action' ('apply', 'save', 'update', or 'delete').")
            }
            switch presetAction {
            case "apply":
                return try applyEQPreset(args: args, config: config)
            case "save":
                return try saveEQPreset(args: args, config: config)
            case "update":
                return try updateEQPreset(args: args, config: config)
            case "delete":
                return try deleteEQPreset(args: args, config: config)
            default:
                throw MCPError.invalidParams("Invalid preset_action '\(presetAction)'. Allowed: apply, save, update, delete.")
            }

        case "effects":
            _ = try setAudioEffects(args: args, config: config)
            return try getAudioState(args: ["sections": .array([.string("effects")])])

        case "spatial":
            let reset = args["reset"]?.boolValue ?? false
            let enabled = args["enabled"]?.boolValue
            let algorithm = args["algorithm"]?.stringValue
            let validAlgos: Set<String> = ["equalPower", "spherical", "hrtf", "hrtfHQ", "soundField"]
            if let algorithm, !validAlgos.contains(algorithm) {
                throw MCPError.invalidParams("Invalid spatial algorithm '\(algorithm)'. Allowed: \(validAlgos.sorted().joined(separator: ", ")).")
            }
            let roomPreset = args["room_preset"]?.stringValue
            let validRooms: Set<String> = ["off", "smallRoom", "mediumRoom", "largeRoom", "mediumHall", "largeHall", "cathedral", "plate"]
            if let roomPreset, !validRooms.contains(roomPreset) {
                throw MCPError.invalidParams("Invalid spatial room_preset '\(roomPreset)'. Allowed: \(validRooms.sorted().joined(separator: ", ")).")
            }
            let stereoSpeakers = args["stereo_speakers"]?.boolValue
            let spread = try validateDoubleRange(args["speaker_spread_m"], name: "speaker_spread_m", min: 0.5, max: 10.0)
            let pan = try validateDoubleRange(args["pan_m"], name: "pan_m", min: -10.0, max: 10.0)
            let distance = try validateDoubleRange(args["distance_m"], name: "distance_m", min: 0.5, max: 25.0)
            let elevation = try validateDoubleRange(args["elevation_m"], name: "elevation_m", min: -5.0, max: 5.0)
            let revBlend = try validateDoubleRange(args["reverb_blend_pct"], name: "reverb_blend_pct", min: 0.0, max: 100.0)
            let obstruction = try validateDoubleRange(args["obstruction_db"], name: "obstruction_db", min: -40.0, max: 0.0)
            let occlusion = try validateDoubleRange(args["occlusion_db"], name: "occlusion_db", min: -40.0, max: 0.0)
            let rolloff = try validateDoubleRange(args["rolloff"], name: "rolloff", min: 0.0, max: 2.0)

            guard reset || enabled != nil || algorithm != nil || roomPreset != nil || stereoSpeakers != nil
                    || spread != nil || pan != nil || distance != nil || elevation != nil
                    || revBlend != nil || obstruction != nil || occlusion != nil || rolloff != nil else {
                throw MCPError.invalidParams("Provide at least one spatial audio parameter or reset=true.")
            }

            captureAudioSnapshotIfNeeded(toolName: def.name, summary: "Before modifying 3D Spatial Audio", config: config)
            let s = SettingsManager.shared
            if reset { s.resetSpatialSettings() }
            if let enabled { s.setSpatialAudioEnabled(enabled) }
            if let algorithm { s.setSpatialAlgorithm(algorithm) }
            if let stereoSpeakers { s.setSpatialStereoSpeakers(stereoSpeakers) }
            if let spread { s.setSpatialSpeakerSpread(spread) }
            if let pan { s.setSpatialPan(pan) }
            if let distance { s.setSpatialDistance(distance) }
            if let elevation { s.setSpatialElevation(elevation) }
            if let roomPreset { s.setSpatialRoomPreset(roomPreset) }
            if let revBlend { s.setSpatialReverbBlend(revBlend) }
            if let obstruction { s.setSpatialObstruction(obstruction) }
            if let occlusion { s.setSpatialOcclusion(occlusion) }
            if let rolloff { s.setSpatialRolloff(rolloff) }
            return try getAudioState(args: ["sections": .array([.string("spatial")])])

        case "playback_modes":
            let gapless = args["gapless_enabled"]?.boolValue
            let gaplessTh = try MCPToolHandlersLibrary.validateDoubleParam(args["gapless_threshold_db"], name: "gapless_threshold_db", min: -60.0, max: 0.0)
            let crossfade = args["crossfade_enabled"]?.boolValue
            let crossfadeDur = try MCPToolHandlersLibrary.validateDoubleParam(args["crossfade_duration_sec"], name: "crossfade_duration_sec", min: 1.0, max: 20.0)
            let silenceSkip = args["silence_skip_enabled"]?.boolValue
            let silenceTh = try MCPToolHandlersLibrary.validateDoubleParam(args["silence_skip_threshold_db"], name: "silence_skip_threshold_db", min: -80.0, max: -20.0)
            let rgMode = args["rg_mode"]?.stringValue
            if let rgMode, !["off", "track", "album"].contains(rgMode) {
                throw MCPError.invalidParams("Invalid rg_mode '\(rgMode)'. Allowed: off, track, album.")
            }
            let autoLevel = args["auto_volume_leveling"]?.boolValue

            guard gapless != nil || gaplessTh != nil || crossfade != nil || crossfadeDur != nil
                    || silenceSkip != nil || silenceTh != nil || rgMode != nil || autoLevel != nil else {
                throw MCPError.invalidParams("Provide at least one playback mode parameter.")
            }

            captureAudioSnapshotIfNeeded(toolName: def.name, summary: "Before modifying playback modes", config: config)
            let s = SettingsManager.shared
            if let gapless { s.setGapless(enabled: gapless) }
            if let gaplessTh { s.setGaplessThreshold(gaplessTh) }
            if let crossfade { s.setCrossfade(enabled: crossfade) }
            if let crossfadeDur { s.setCrossfadeDuration(crossfadeDur) }
            if let silenceSkip { s.setSilenceSkip(enabled: silenceSkip) }
            if let silenceTh { s.setSilenceSkipThreshold(silenceTh) }
            if let rgMode { s.setRGMode(rgMode) }
            if let autoLevel { s.setAutoVolumeLevelingEnabled(autoLevel) }
            return try getAudioState(args: ["sections": .array([.string("playback_modes")])])

        case "output_hardware":
            let hasDeviceArg = args["device_uid"] != nil
            var targetDeviceUID: String? = nil
            let hw = AudioHardwareManager.shared
            hw.refreshDevices()
            if hasDeviceArg, let rawDev = args["device_uid"] {
                switch rawDev {
                case .null:
                    targetDeviceUID = nil
                case .string(let uid):
                    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        targetDeviceUID = nil
                    } else {
                        guard hw.outputDevices.contains(where: { $0.uid == trimmed }) else {
                            let avail = hw.outputDevices.map(\.uid).joined(separator: ", ")
                            throw MCPError.invalidParams("Audio output device '\(trimmed)' not found. Available UIDs: \(avail)")
                        }
                        targetDeviceUID = trimmed
                    }
                default:
                    throw MCPError.invalidParams("'device_uid' must be a string UID or null (system default).")
                }
            }
            let autoRate = args["auto_sample_rate"]?.boolValue
            let hogMode = args["hog_mode"]?.boolValue
            let directMode = args["direct_mode"]?.boolValue

            guard hasDeviceArg || autoRate != nil || hogMode != nil || directMode != nil else {
                throw MCPError.invalidParams("Provide 'device_uid', 'auto_sample_rate', 'hog_mode', and/or 'direct_mode'.")
            }

            if policy.config.privacy.confirmCategories.contains(.uiSettingsChange) {
                var details: [String] = []
                if hasDeviceArg {
                    let label = targetDeviceUID.flatMap { uid in hw.outputDevices.first(where: { $0.uid == uid })?.name } ?? "System Default"
                    details.append("Output device -> \(label)")
                }
                if let autoRate { details.append("Auto sample rate -> \(autoRate)") }
                if let hogMode { details.append("Hog mode (exclusive) -> \(hogMode)") }
                if let directMode { details.append("Direct mode (hardware volume) -> \(directMode)") }
                try await MCPConfirmationPresenter.shared.requireConfirmation(
                    toolName: def.name,
                    actionTitle: "Change Audio Output Hardware Settings",
                    summary: "Modify macOS CoreAudio output configuration.",
                    details: details,
                    reasons: [NSLocalizedString(MCPConfirmCategory.uiSettingsChange.titleKey, comment: "")]
                )
            }

            captureAudioSnapshotIfNeeded(toolName: def.name, summary: "Before modifying audio output hardware", config: config)
            let s = SettingsManager.shared
            if hasDeviceArg { s.setSelectedAudioDeviceUID(targetDeviceUID) }
            if let autoRate { s.setAutoSampleRateEnabled(autoRate) }
            if let hogMode { s.setHogModeEnabled(hogMode) }
            if let directMode { s.setDirectModeEnabled(directMode) }
            return try getAudioState(args: ["sections": .array([.string("output_hardware")])])

        default:
            throw MCPError.invalidParams("Invalid section '\(section)'. Allowed: equalizer, eq_preset, effects, spatial, playback_modes, output_hardware.")
        }
    }

    private static func captureAudioSnapshotIfNeeded(toolName: String, summary: String, config: MCPBridgeConfig) {
        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: toolName,
                kind: .audioDSP,
                summary: summary,
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }
    }

    private static func updateEQPreset(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw MCPError.invalidParams("preset_action='update' requires 'id_or_name'.")
        }
        let pm = EQPresetManager.shared
        let match: EQPreset?
        if let uuid = UUID(uuidString: key) {
            match = pm.presets.first { $0.id == uuid }
        } else {
            match = pm.presets.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        }
        guard let preset = match else {
            throw MCPError.invalidParams("EQ preset '\(key)' not found.")
        }

        let newName = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let newName {
            guard !newName.isEmpty else {
                throw MCPError.invalidParams("'name' cannot be empty.")
            }
            guard !pm.presets.contains(where: { $0.id != preset.id && $0.name.caseInsensitiveCompare(newName) == .orderedSame }) else {
                throw MCPError.invalidParams("An EQ preset named '\(newName)' already exists.")
            }
        }

        let newGains: [Float]?
        if let gainsVal = args["gains"] {
            newGains = try parseValidatedEQGains(gainsVal, expectedCount: EqualizerManager.shared.bands.count)
        } else {
            newGains = nil
        }

        let newGenres = args["genres"]?.stringArrayValue()
        guard newName != nil || newGains != nil || newGenres != nil else {
            throw MCPError.invalidParams("Provide 'name', 'gains', and/or 'genres' to update.")
        }

        captureAudioSnapshotIfNeeded(toolName: "configure_audio", summary: "Before updating EQ preset '\(preset.name)'", config: config)

        if let newName { pm.rename(preset, to: newName) }
        if let newGains { pm.updateGains(preset, gains: newGains) }
        if let newGenres { pm.updateGenres(preset, genres: newGenres) }

        let updated = pm.presets.first(where: { $0.id == preset.id }) ?? preset
        return .object([
            "updated": .bool(true),
            "id": .string(updated.id.uuidString),
            "name": .string(updated.name),
            "gains": .array(updated.gains.map { .double((Double($0) * 100).rounded() / 100) }),
            "genres": .array(updated.genres.map { .string($0) })
        ])
    }

    static func getAudioDSPState() -> MCPJSONValue {
        let eq = EqualizerManager.shared
        let presets = EQPresetManager.shared
        let fx = AudioEffectsManager.shared

        return .object([
            "equalizer": .object([
                "enabled": .bool(eq.isEnabled),
                "active_preset_id": presets.activePresetID.map { .string($0.uuidString) } ?? .null,
                "bands": .array(eq.bands.map { band in
                    .object([
                        "frequency_hz": .int(band.frequency),
                        "label": .string(band.label),
                        "gain_db": .double((Double(band.gain) * 100).rounded() / 100)
                    ])
                })
            ]),
            "reverb": .object([
                "preset": .string(fx.reverbPreset),
                "wet_dry_pct": .double(Double(fx.reverbWetDry))
            ]),
            "delay": .object([
                "enabled": .bool(fx.delayEnabled),
                "time_sec": .double(Double(fx.delayTime)),
                "feedback_pct": .double(Double(fx.delayFeedback)),
                "low_pass_cutoff_hz": .double(Double(fx.delayLowPassCutoff)),
                "wet_dry_pct": .double(Double(fx.delayWetDry))
            ])
        ])
    }

    private static func parseValidatedEQGains(
        _ value: MCPJSONValue,
        expectedCount: Int
    ) throws -> [Float] {
        guard let arr = value.arrayValue, arr.count == expectedCount else {
            throw MCPError.invalidParams("'gains' must be an array of exactly \(expectedCount) numbers (-12.0 to +12.0 dB).")
        }
        var result: [Float] = []
        result.reserveCapacity(expectedCount)
        for (idx, item) in arr.enumerated() {
            guard let num = item.doubleValue, num.isFinite else {
                throw MCPError.invalidParams("'gains[\(idx)]' must be a finite number (-12.0 to +12.0 dB).")
            }
            guard num >= -12.0 && num <= 12.0 else {
                throw MCPError.invalidParams("'gains[\(idx)]' = \(num) is out of range [-12.0, +12.0] dB.")
            }
            result.append(Float(num))
        }
        return result
    }

    static func setEqualizer(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        let eq = EqualizerManager.shared
        let newEnabled = args["enabled"]?.boolValue
        let clearPreset = args["clear_active_preset"]?.boolValue ?? false

        let parsedGains: [Float]?
        if let gainsVal = args["gains"] {
            parsedGains = try parseValidatedEQGains(gainsVal, expectedCount: eq.bands.count)
        } else {
            parsedGains = nil
        }

        guard newEnabled != nil || parsedGains != nil || clearPreset else {
            throw MCPError.invalidParams("Provide 'enabled', 'gains', and/or 'clear_active_preset'.")
        }

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "set_equalizer",
                kind: .audioDSP,
                summary: "Before modifying 10-band Equalizer",
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }

        if let parsedGains {
            for i in 0..<eq.bands.count {
                eq.bands[i].gain = parsedGains[i]
            }
            EQPresetManager.shared.syncActivePresetState()
        }
        if clearPreset {
            EQPresetManager.shared.activePresetID = nil
        }
        if let newEnabled {
            eq.isEnabled = newEnabled
        }
        eq.save()
        NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)

        return getAudioDSPState()
    }

    static func listEQPresets(args: [String: MCPJSONValue]) throws -> MCPJSONValue {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = try MCPToolHandlersLibrary.validateIntParam(args["limit"], name: "limit", defaultValue: 50, min: 1, max: 200)
        let offset = try MCPToolHandlersLibrary.validateOffset(args["offset"])

        let pm = EQPresetManager.shared
        var presets = pm.presets
        if !query.isEmpty {
            presets = presets.filter { p in
                p.name.lowercased().contains(query) ||
                p.genres.contains { $0.lowercased().contains(query) }
            }
        }
        let page = Array(presets.dropFirst(offset).prefix(limit))

        return .object([
            "total_presets": .int(presets.count),
            "count": .int(page.count),
            "offset": .int(offset),
            "limit": .int(limit),
            "auto_apply_by_genre": .bool(pm.autoApplyByGenre),
            "active_preset_id": pm.activePresetID.map { .string($0.uuidString) } ?? .null,
            "presets": .array(page.map { p in
                .object([
                    "id": .string(p.id.uuidString),
                    "name": .string(p.name),
                    "gains": .array(p.gains.map { .double((Double($0) * 100).rounded() / 100) }),
                    "genres": .array(p.genres.map { .string($0) })
                ])
            })
        ])
    }

    static func applyEQPreset(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue, !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        let pm = EQPresetManager.shared
        let match: EQPreset?
        if let uuid = UUID(uuidString: key) {
            match = pm.presets.first { $0.id == uuid }
        } else {
            match = pm.presets.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        }
        guard let preset = match else {
            throw MCPError.invalidParams("EQ preset '\(key)' not found.")
        }

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "apply_eq_preset",
                kind: .audioDSP,
                summary: "Before applying EQ preset '\(preset.name)'",
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }

        pm.applyPreset(preset)
        return .object([
            "applied": .bool(true),
            "preset_id": .string(preset.id.uuidString),
            "preset_name": .string(preset.name)
        ])
    }

    static func saveEQPreset(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let name = args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            throw MCPError.invalidParams("Missing required non-empty argument: name")
        }

        let pm = EQPresetManager.shared
        guard !pm.presets.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPError.invalidParams("An EQ preset named '\(name)' already exists.")
        }

        let eq = EqualizerManager.shared
        let gains: [Float]
        if let gainsVal = args["gains"] {
            gains = try parseValidatedEQGains(gainsVal, expectedCount: eq.bands.count)
        } else {
            gains = eq.bands.map(\.gain)
        }
        let genres = args["genres"]?.stringArrayValue() ?? []

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "save_eq_preset",
                kind: .audioDSP,
                summary: "Before saving EQ preset '\(name)'",
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }

        let preset = pm.create(name: name, gains: gains, genres: genres)
        return .object([
            "created": .bool(true),
            "id": .string(preset.id.uuidString),
            "name": .string(preset.name)
        ])
    }

    static func deleteEQPreset(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        guard let key = args["id_or_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw MCPError.invalidParams("Missing required argument: id_or_name")
        }
        let pm = EQPresetManager.shared
        let match: EQPreset?
        if let uuid = UUID(uuidString: key) {
            match = pm.presets.first { $0.id == uuid }
        } else {
            match = pm.presets.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        }
        guard let preset = match else {
            throw MCPError.invalidParams("EQ preset '\(key)' not found.")
        }

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "delete_eq_preset",
                kind: .audioDSP,
                summary: "Before deleting EQ preset '\(preset.name)'",
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }

        pm.delete(preset)
        return .object([
            "deleted": .bool(true),
            "id": .string(preset.id.uuidString),
            "name": .string(preset.name)
        ])
    }

    private static func validateDoubleRange(
        _ value: MCPJSONValue?,
        name: String,
        min minVal: Double,
        max maxVal: Double
    ) throws -> Float? {
        guard let value else { return nil }
        guard let d = value.doubleValue, d.isFinite else {
            throw MCPError.invalidParams("'\(name)' must be a finite number between \(minVal) and \(maxVal).")
        }
        guard d >= minVal && d <= maxVal else {
            throw MCPError.invalidParams("'\(name)' = \(d) is out of allowed range [\(minVal), \(maxVal)].")
        }
        return Float(d)
    }

    static func setAudioEffects(
        args: [String: MCPJSONValue],
        config: MCPBridgeConfig
    ) throws -> MCPJSONValue {
        let fx = AudioEffectsManager.shared
        let validReverbPresets: Set<String> = [
            "off", "smallRoom", "mediumRoom", "largeRoom",
            "mediumHall", "largeHall", "mediumChamber", "largeChamber",
            "plate", "cathedral"
        ]
        if let revPreset = args["reverb_preset"]?.stringValue, !validReverbPresets.contains(revPreset) {
            throw MCPError.invalidParams("Invalid reverb_preset '\(revPreset)'. Allowed: \(validReverbPresets.sorted().joined(separator: ", "))")
        }

        let rwd = try validateDoubleRange(args["reverb_wet_dry"], name: "reverb_wet_dry", min: 0.0, max: 100.0)
        let dt = try validateDoubleRange(args["delay_time"], name: "delay_time", min: 0.01, max: 2.0)
        let maxFeedback = fx.delayAdvanced ? 100.0 : 60.0
        let df = try validateDoubleRange(args["delay_feedback"], name: "delay_feedback", min: 0.0, max: maxFeedback)
        let dlc = try validateDoubleRange(args["delay_low_pass_cutoff"], name: "delay_low_pass_cutoff", min: 1000.0, max: 20000.0)
        let dwd = try validateDoubleRange(args["delay_wet_dry"], name: "delay_wet_dry", min: 0.0, max: 100.0)

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "set_audio_effects",
                kind: .audioDSP,
                summary: "Before modifying Reverb / Delay effects",
                targetCount: 1,
                payload: .audioDSP(MCPRecoveryStore.shared.makeAudioDSPSnapshot())
            )
        }

        if let rp = args["reverb_preset"]?.stringValue {
            fx.reverbPreset = rp
        }
        if let rwd {
            fx.reverbWetDry = rwd
        }
        if let de = args["delay_enabled"]?.boolValue {
            fx.delayEnabled = de
        }
        if let dt {
            fx.delayTime = dt
        }
        if let df {
            fx.delayFeedback = df
        }
        if let dlc {
            fx.delayLowPassCutoff = dlc
        }
        if let dwd {
            fx.delayWetDry = dwd
        }

        return getAudioDSPState()
    }

    // MARK: - ReplayGain Scanning & Library Updates

    static func scanReplayGain(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        let refs: [String]
        if let arr = args["track_ids"]?.stringArrayValue(), !arr.isEmpty {
            refs = arr
        } else if let single = args["track_id"]?.stringValue, !single.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refs = [single]
        } else {
            throw MCPError.invalidParams("Provide 'track_ids' (1-25 items) or 'track_id'.")
        }
        guard refs.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 tracks can be loudness-scanned in a single call.")
        }
        let forceRecalculate = args["force_recalculate"]?.boolValue ?? false

        var results: [MCPJSONValue] = []
        var errors: [MCPJSONValue] = []

        for ref in refs {
            do {
                let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)
                guard !policy.isTrackMetadataOnly(track) else {
                    throw MCPError.permissionDenied("Track '\(track.title)' is in a Metadata-Only folder; audio DSP analysis is restricted.")
                }
                guard let analyzed = await AutoVolumeLevelingService.shared.analyzeLoudness(for: track, forceRecalculate: forceRecalculate) else {
                    throw MCPError.executionFailed("Could not analyze audio loudness for '\(track.fileName)'.")
                }
                var item: [String: MCPJSONValue] = [
                    "track_id": .string(track.id.uuidString),
                    "title": .string(track.title),
                    "artist": .string(track.artist),
                    "gain_db": .double((Double(analyzed.result.gain) * 100).rounded() / 100),
                    "peak": .double((Double(analyzed.result.peak) * 10000).rounded() / 10000),
                    "integrated_lufs": .double((Double(analyzed.result.integratedLUFS) * 100).rounded() / 100),
                    "from_cache": .bool(analyzed.fromCache)
                ]
                if let existingGain = track.replayGain {
                    item["existing_track_gain_db"] = .double((Double(existingGain) * 100).rounded() / 100)
                }
                if let existingAlbum = track.replayGainAlbum {
                    item["existing_album_gain_db"] = .double((Double(existingAlbum) * 100).rounded() / 100)
                }
                results.append(.object(item))
            } catch let err as MCPError {
                errors.append(.object([
                    "track_id": .string(ref),
                    "error": .string(err.message)
                ]))
            }
        }

        return .object([
            "requested_count": .int(refs.count),
            "scanned_count": .int(results.count),
            "error_count": .int(errors.count),
            "results": .array(results),
            "errors": .array(errors)
        ])
    }

    static func setReplayGain(
        args: [String: MCPJSONValue],
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) throws -> MCPJSONValue {
        let rawUpdates: [[String: MCPJSONValue]]
        if let arr = args["updates"]?.arrayValue, !arr.isEmpty {
            rawUpdates = try arr.map { item in
                guard let obj = item.objectValue else {
                    throw MCPError.invalidParams("Each entry in 'updates' must be an object.")
                }
                return obj
            }
        } else if args["track_id"]?.stringValue != nil {
            rawUpdates = [args]
        } else {
            throw MCPError.invalidParams("Provide 'updates' (1-25 items) or 'track_id' with ReplayGain fields.")
        }

        guard rawUpdates.count <= 25 else {
            throw MCPError.invalidParams("Maximum 25 tracks can have ReplayGain updated in a single call.")
        }

        struct PreparedRG {
            let track: Track
            let gain: Float?
            let peak: Float?
            let albumGain: Float?
            let albumPeak: Float?
        }

        func parseOptionalFloat(
            in obj: [String: MCPJSONValue],
            key: String,
            fallback: Float?,
            min: Double,
            max: Double,
            strictGreaterThanMin: Bool = false
        ) throws -> (present: Bool, value: Float?) {
            guard let raw = obj[key] else { return (false, fallback) }
            if case .null = raw { return (true, nil) }
            guard let d = raw.doubleValue, d.isFinite else {
                throw MCPError.invalidParams("'\(key)' must be a finite number or null.")
            }
            let inBounds = strictGreaterThanMin ? (d > min && d <= max) : (d >= min && d <= max)
            guard inBounds else {
                throw MCPError.invalidParams("'\(key)' = \(d) is out of allowed range [\(min), \(max)].")
            }
            return (true, Float(d))
        }

        var prepared: [PreparedRG] = []
        for obj in rawUpdates {
            guard let ref = obj["track_id"]?.stringValue else {
                throw MCPError.invalidParams("Each ReplayGain update requires 'track_id'.")
            }
            let track = try MCPToolRegistry.resolveVisibleTrack(ref: ref, libraryVM: libraryVM, policy: policy)

            let tg = try parseOptionalFloat(in: obj, key: "track_gain_db", fallback: track.replayGain, min: -48.0, max: 48.0)
            let tp = try parseOptionalFloat(in: obj, key: "track_peak", fallback: track.replayGainPeak, min: 0.0, max: 10.0, strictGreaterThanMin: true)
            let ag = try parseOptionalFloat(in: obj, key: "album_gain_db", fallback: track.replayGainAlbum, min: -48.0, max: 48.0)
            let ap = try parseOptionalFloat(in: obj, key: "album_peak", fallback: track.replayGainAlbumPeak, min: 0.0, max: 10.0, strictGreaterThanMin: true)

            guard tg.present || tp.present || ag.present || ap.present else {
                throw MCPError.invalidParams("At least one ReplayGain field ('track_gain_db', 'track_peak', 'album_gain_db', 'album_peak') must be provided for '\(track.title)'.")
            }
            prepared.append(PreparedRG(track: track, gain: tg.value, peak: tp.value, albumGain: ag.value, albumPeak: ap.value))
        }

        if config.autoCaptureRecoverySnapshots {
            let entries = prepared.map { item in
                MCPReplayGainSnapshotEntry(
                    trackID: item.track.id.uuidString,
                    smartHash: item.track.smartHash,
                    filePath: item.track.url.path,
                    previousGain: item.track.replayGain,
                    previousPeak: item.track.replayGainPeak,
                    previousAlbumGain: item.track.replayGainAlbum,
                    previousAlbumPeak: item.track.replayGainAlbumPeak
                )
            }
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: "set_replaygain",
                kind: .replayGain,
                summary: "Before updating ReplayGain on \(prepared.count) track(s)",
                targetCount: prepared.count,
                payload: .replayGain(entries)
            )
        }

        var results: [MCPJSONValue] = []
        for item in prepared {
            libraryVM.applyTrackReplayGain(
                gain: item.gain,
                peak: item.peak,
                albumGain: item.albumGain,
                albumPeak: item.albumPeak,
                for: item.track,
                playerVM: playerVM
            )
            results.append(.object([
                "track_id": .string(item.track.id.uuidString),
                "title": .string(item.track.title),
                "track_gain_db": item.gain.map { .double((Double($0) * 100).rounded() / 100) } ?? .null,
                "track_peak": item.peak.map { .double((Double($0) * 10000).rounded() / 10000) } ?? .null,
                "album_gain_db": item.albumGain.map { .double((Double($0) * 100).rounded() / 100) } ?? .null,
                "album_peak": item.albumPeak.map { .double((Double($0) * 10000).rounded() / 10000) } ?? .null
            ]))
        }

        return .object([
            "updated_count": .int(results.count),
            "storage": .string("app"),
            "results": .array(results)
        ])
    }

    // MARK: - Group 7: App UI & Settings (Strictly Excluding MCP Bridge)

    static func getUIState(
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) -> MCPJSONValue {
        let settings = SettingsManager.shared
        let lg = settings.liquidGlassStyles
        return .object([
            "active_theme": .string(settings.activeTheme),
            "animation_style": .string(settings.animationStyle.rawValue),
            "liquid_glass_styles": .object([
                "sidebar": .string(lg.sidebar.rawValue),
                "player_bar": .string(lg.playerBar.rawValue),
                "search_bar": .string(lg.searchBar.rawValue),
                "detail_header": .string(lg.detailHeader.rawValue),
                "cards": .string(lg.cards.rawValue),
                "controls": .string(lg.controls.rawValue)
            ]),
            "sort_field": .string(libraryVM.sortField.rawValue),
            "search_text": .string(libraryVM.searchText),
            "language": .string(settings.language),
            "visualization_mode": .string(settings.visualizationMode.lowercased()),
            "is_playing": .bool(playerVM.isPlaying),
            "watched_folders_count": .int(libraryVM.watchedFolders.count)
        ])
    }

    static func controlUI(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel
    ) async throws -> MCPJSONValue {
        let sortSection = args["section"]?.stringValue
        let searchText = args["search_text"]?.stringValue
        let toggleLyrics = args["toggle_lyrics"]?.boolValue == true
        let toggleMiniPlayer = args["toggle_mini_player"]?.boolValue == true
        let theme = args["theme"]?.stringValue
        let animRaw = args["animation_style"]?.stringValue
        let glassPresetRaw = args["liquid_glass_preset"]?.stringValue
        let glassSurfacesObj = args["liquid_glass_surfaces"]?.objectValue
        let visModeRaw = args["visualization_mode"]?.stringValue

        guard sortSection != nil || searchText != nil || toggleLyrics || toggleMiniPlayer
                || theme != nil || animRaw != nil || glassPresetRaw != nil
                || (glassSurfacesObj != nil && !glassSurfacesObj!.isEmpty) || visModeRaw != nil else {
            throw MCPError.invalidParams("Provide at least one navigation or appearance argument.")
        }

        var resolvedSort: Track.SortField? = nil
        if let sortSection {
            guard let field = Track.SortField(rawValue: sortSection) else {
                throw MCPError.invalidParams("Unknown section '\(sortSection)'.")
            }
            resolvedSort = field
        }
        if let theme, theme != "default" && theme != "liquid_glass" {
            throw MCPError.invalidParams("'theme' must be 'default' or 'liquid_glass'.")
        }
        var resolvedAnim: AnimationStyleMode? = nil
        if let animRaw {
            guard let style = AnimationStyleMode(rawValue: animRaw) else {
                throw MCPError.invalidParams("'animation_style' must be 'standard' or 'immersive'.")
            }
            resolvedAnim = style
        }
        var resolvedPreset: LiquidGlassSurfacePreset? = nil
        if let glassPresetRaw {
            guard let preset = LiquidGlassSurfacePreset(rawValue: glassPresetRaw) else {
                throw MCPError.invalidParams("Unknown liquid_glass_preset '\(glassPresetRaw)'.")
            }
            resolvedPreset = preset
        }
        var resolvedSurfaces: [(LiquidGlassElement, LiquidGlassSurfacePreset)] = []
        if let glassSurfacesObj {
            for (k, v) in glassSurfacesObj {
                guard let element = LiquidGlassElement(rawValue: k) else {
                    throw MCPError.invalidParams("Unknown Liquid Glass surface '\(k)'. Allowed: \(LiquidGlassElement.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                guard let rawVal = v.stringValue, let preset = LiquidGlassSurfacePreset(rawValue: rawVal) else {
                    throw MCPError.invalidParams("Invalid preset for surface '\(k)'. Allowed: \(LiquidGlassSurfacePreset.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                resolvedSurfaces.append((element, preset))
            }
        }
        var resolvedVisMode: VisualizationEngine.VisualizationMode? = nil
        if let visModeRaw {
            guard let mode = VisualizationEngine.VisualizationMode.allCases.first(where: {
                $0.rawValue.caseInsensitiveCompare(visModeRaw) == .orderedSame
            }) else {
                throw MCPError.invalidParams("Invalid visualization_mode '\(visModeRaw)'. Allowed: off, spectrum, waveform, circular.")
            }
            resolvedVisMode = mode
        }

        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Control App UI & Appearance",
            summary: "Update navigation or appearance settings (MCP Bridge settings remain locked)."
        )

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .uiState,
                summary: "Before UI / appearance update via MCP",
                targetCount: 1,
                payload: .uiState(MCPRecoveryStore.shared.makeUISnapshot(from: libraryVM))
            )
        }

        if let resolvedSort { libraryVM.sortField = resolvedSort }
        if let searchText { libraryVM.searchText = searchText }
        if toggleLyrics { NotificationCenter.default.post(name: .toggleLyricsPanel, object: nil) }
        if toggleMiniPlayer { NotificationCenter.default.post(name: .toggleMiniPlayer, object: nil) }

        let settings = SettingsManager.shared
        if let theme { settings.setTheme(theme) }
        if let resolvedAnim { settings.setAnimationStyle(resolvedAnim) }
        if let resolvedPreset { settings.applyLiquidGlassStyleToAll(resolvedPreset) }
        for (element, preset) in resolvedSurfaces {
            settings.setLiquidGlassStyle(preset, for: element)
        }
        if let resolvedVisMode {
            VisualizationEngine.shared.setMode(resolvedVisMode)
        }

        return getUIState(libraryVM: libraryVM, playerVM: playerVM)
    }

    static func navigateUI(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Control App UI Navigation",
            summary: "Switch active section or UI view in Melodica."
        )

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .uiState,
                summary: "Before UI navigation via MCP",
                targetCount: 1,
                payload: .uiState(MCPRecoveryStore.shared.makeUISnapshot(from: libraryVM))
            )
        }

        if let secRaw = args["section"]?.stringValue {
            guard let field = Track.SortField(rawValue: secRaw) else {
                throw MCPError.invalidParams("Unknown section '\(secRaw)'.")
            }
            libraryVM.sortField = field
        }
        if let search = args["search_text"]?.stringValue {
            libraryVM.searchText = search
        }
        if args["toggle_lyrics"]?.boolValue == true {
            NotificationCenter.default.post(name: .toggleLyricsPanel, object: nil)
        }
        if args["toggle_mini_player"]?.boolValue == true {
            NotificationCenter.default.post(name: .toggleMiniPlayer, object: nil)
        }

        return .object([
            "sort_field": .string(libraryVM.sortField.rawValue),
            "search_text": .string(libraryVM.searchText)
        ])
    }

    static func setAppearance(
        args: [String: MCPJSONValue],
        def: MCPToolDefinition,
        policy: MCPSecurityPolicy,
        config: MCPBridgeConfig,
        libraryVM: LibraryViewModel
    ) async throws -> MCPJSONValue {
        try await MCPToolRegistry.requireConfirmationIfNeeded(
            def: def,
            policy: policy,
            actionTitle: "Change Appearance Settings",
            summary: "Update theme, animation style, or Liquid Glass preset (MCP Bridge settings remain locked)."
        )

        if config.autoCaptureRecoverySnapshots {
            MCPRecoveryStore.shared.captureSnapshot(
                toolName: def.name,
                kind: .uiState,
                summary: "Before changing appearance via MCP",
                targetCount: 1,
                payload: .uiState(MCPRecoveryStore.shared.makeUISnapshot(from: libraryVM))
            )
        }

        let settings = SettingsManager.shared
        if let theme = args["theme"]?.stringValue {
            guard theme == "default" || theme == "liquid_glass" else {
                throw MCPError.invalidParams("'theme' must be 'default' or 'liquid_glass'.")
            }
            settings.setTheme(theme)
        }
        if let animRaw = args["animation_style"]?.stringValue {
            guard let style = AnimationStyleMode(rawValue: animRaw) else {
                throw MCPError.invalidParams("'animation_style' must be 'standard' or 'immersive'.")
            }
            settings.setAnimationStyle(style)
        }
        if let glassRaw = args["liquid_glass_preset"]?.stringValue {
            guard let preset = LiquidGlassSurfacePreset(rawValue: glassRaw) else {
                throw MCPError.invalidParams("Unknown liquid_glass_preset '\(glassRaw)'.")
            }
            settings.applyLiquidGlassStyleToAll(preset)
        }

        return .object([
            "active_theme": .string(settings.activeTheme),
            "animation_style": .string(settings.animationStyle.rawValue)
        ])
    }
}
#endif
