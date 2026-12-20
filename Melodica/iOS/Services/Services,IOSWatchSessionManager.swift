// Services,IOSWatchSessionManager.swift
// Manages bidirectional WatchConnectivity communication between the iOS app and Apple Watch companion.

#if os(iOS)
import Foundation
import UIKit
import Combine
import WatchConnectivity
import MediaPlayer
import AVFoundation

/// Coordinates iPhone-side `WCSession` state synchronization, artwork compression, and remote watchOS command execution.
@MainActor
final class IOSWatchSessionManager: NSObject, ObservableObject {
    static let shared = IOSWatchSessionManager()

    private weak var playerVM: PlayerViewModel?
    private weak var libraryVM: LibraryViewModel?
    private var cancellables = Set<AnyCancellable>()
    private var isActivated = false
    private var isBoundToViewModels = false

    private var cachedRecommendations: [Track] = []
    private var lastEncodedArtworkTrackID: UUID?
    private var cachedCompressedArtworkData: Data?
    private var isPreparingArtworkForTrackID: UUID?
    private var lastStatePushDate: Date = .distantPast
    private var lastWatchVolumeCommandDate: Date = .distantPast
    private var pendingCatalogPushTask: Task<Void, Never>?
    private var pendingLibrarySyncTask: Task<Void, Never>?
    private var lastSentLibraryRevision: String?

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private override init() {
        super.init()
    }

    /// Early activation during `application(_:didFinishLaunchingWithOptions:)` so background Watch wakeups succeed immediately.
    func activateSession() {
        guard WCSession.isSupported(), !isActivated else { return }
        isActivated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Binds iOS view models and starts Combine subscriptions for live Watch synchronization.
    func start(playerVM: PlayerViewModel, libraryVM: LibraryViewModel) {
        activateSession()
        self.playerVM = playerVM
        self.libraryVM = libraryVM

        guard !isBoundToViewModels else {
            pushState(forceArtwork: true)
            return
        }
        isBoundToViewModels = true

        playerVM.$currentTrack
            .sink { [weak self] track in
                self?.handleTrackChanged(track)
            }
            .store(in: &cancellables)

        playerVM.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        playerVM.$shuffleMode
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        playerVM.$repeatMode
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        playerVM.$favorites
            .dropFirst()
            .debounce(for: .milliseconds(200), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
                self?.scheduleCatalogPush()
                self?.scheduleLibraryIndexSync()
            }
            .store(in: &cancellables)

        playerVM.$queue
            .dropFirst()
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleCatalogPush()
            }
            .store(in: &cancellables)

        playerVM.volumeState.$volume
            .dropFirst()
            .debounce(for: .milliseconds(160), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if Date().timeIntervalSince(self.lastWatchVolumeCommandDate) < 0.35 {
                    return
                }
                self.pushState()
            }
            .store(in: &cancellables)

        EQPresetManager.shared.$activePresetID
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        EQPresetManager.shared.$presets
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        EqualizerManager.shared.$isEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        let settings = SettingsManager.shared
        Publishers.CombineLatest4(
            settings.$spatialAudioEnabled.removeDuplicates(),
            settings.$crossfadeEnabled.removeDuplicates(),
            settings.$gaplessEnabled.removeDuplicates(),
            settings.$rgMode.removeDuplicates()
        )
        .dropFirst()
        .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.pushState()
        }
        .store(in: &cancellables)

        settings.$autoVolumeLevelingEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        settings.$language
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        libraryVM.$tracks
            .dropFirst()
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleLibraryIndexSync()
            }
            .store(in: &cancellables)

        IOSThemeManager.shared.$accentHex
            .dropFirst()
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .smartPlaylistsNeedRefresh)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleCatalogPush()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .recommendationsDidUpdate)
            .sink { [weak self] _ in
                self?.refreshRecommendationsCacheAndPush()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSNotification.Name("eqDidChange"))
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .trackChanged)
            .sink { [weak self] _ in
                self?.pushState()
            }
            .store(in: &cancellables)

        refreshRecommendationsCacheAndPush()
        pushState(forceArtwork: true)
    }

    // MARK: - Outbound Sync

    private func handleTrackChanged(_ track: Track?) {
        guard let track else {
            lastEncodedArtworkTrackID = nil
            cachedCompressedArtworkData = nil
            pushState(forceArtwork: true)
            return
        }
        if lastEncodedArtworkTrackID != track.id {
            cachedCompressedArtworkData = nil
        }
        pushState(forceArtwork: true)
        prepareWatchArtworkIfNeeded(for: track)
    }

    /// Pushes the latest player + DSP state snapshot to Apple Watch via `applicationContext` and live messaging.
    func pushState(forceArtwork: Bool = false, explicitElapsed: TimeInterval? = nil) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload = buildStatePayload(explicitElapsed: explicitElapsed)
        guard let stateData = try? encoder.encode(payload) else { return }

        var packet: [String: Any] = [
            WatchBridgeKeys.stateData: stateData
        ]

        if let track = (playerVM ?? PlayerViewModel.shared)?.currentTrack {
            if cachedCompressedArtworkData == nil || lastEncodedArtworkTrackID != track.id {
                prepareWatchArtworkIfNeeded(for: track)
            }
            if (forceArtwork || lastEncodedArtworkTrackID == track.id),
               let artData = cachedCompressedArtworkData,
               lastEncodedArtworkTrackID == track.id {
                packet[WatchBridgeKeys.artworkData] = artData
                packet[WatchBridgeKeys.artworkTrackID] = track.id.uuidString
            }
        } else {
            packet[WatchBridgeKeys.artworkTrackID] = ""
        }

        try? session.updateApplicationContext(packet)

        if session.isReachable {
            session.sendMessage(packet, replyHandler: nil, errorHandler: nil)
        }
        lastStatePushDate = Date()
    }

    private func scheduleCatalogPush() {
        pendingCatalogPushTask?.cancel()
        pendingCatalogPushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.pushCatalogIfReachable()
        }
    }

    private func refreshRecommendationsCacheAndPush() {
        guard let library = (libraryVM ?? LibraryViewModel.shared),
              SettingsManager.shared.trackStatisticsEnabled,
              !library.tracks.isEmpty else {
            cachedRecommendations = []
            scheduleCatalogPush()
            return
        }
        let tracks = library.tracks
        let favIDs = Set((playerVM ?? PlayerViewModel.shared)?.favorites.map(\.id) ?? [])
        Task { [weak self] in
            let result = await RecommendationService.shared.buildAll(
                from: tracks,
                favoriteTrackIDs: favIDs,
                sectionLimit: 10,
                mixedLimit: 40
            )
            await MainActor.run {
                self?.cachedRecommendations = result.mixed.map(\.track)
                self?.scheduleCatalogPush()
            }
        }
    }

    private func pushCatalogIfReachable() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        let catalog = await buildCatalogPayload()
        guard let catalogData = try? encoder.encode(catalog) else { return }
        session.sendMessage([WatchBridgeKeys.catalogData: catalogData], replyHandler: nil, errorHandler: nil)
    }

    private func scheduleLibraryIndexSync() {
        pendingLibrarySyncTask?.cancel()
        pendingLibrarySyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            guard WCSession.isSupported() else { return }
            let session = WCSession.default
            guard session.activationState == .activated, session.isReachable else { return }
            if let inlineData = self.prepareLibraryIndexTransfer(watchRevision: self.lastSentLibraryRevision) {
                session.sendMessage([WatchBridgeKeys.libraryIndexCompressed: inlineData], replyHandler: nil, errorHandler: nil)
            }
        }
    }

    // MARK: - Payload Builders

    private func buildStatePayload(explicitElapsed: TimeInterval? = nil) -> WatchPlayerStatePayload {
        let pvm = playerVM ?? PlayerViewModel.shared
        let settings = SettingsManager.shared
        let eqPresets = EQPresetManager.shared
        let eqManager = EqualizerManager.shared

        let track = pvm?.currentTrack
        let duration = max(pvm?.duration ?? track?.duration ?? 0, 0)
        let elapsed = max(0, min(explicitElapsed ?? pvm?.currentTime ?? 0, duration > 0 ? duration : .greatestFiniteMagnitude))
        let isPlaying = pvm?.isPlaying ?? false
        let now = Date().timeIntervalSince1970
        let playbackStart = isPlaying ? (now - elapsed) : 0

        let audioFormat: String = {
            guard let track else { return "" }
            let ext = track.url.pathExtension.uppercased()
            return ext.isEmpty ? "AUDIO" : ext
        }()

        let activePresetName: String = {
            guard eqManager.isEnabled else { return "Flat" }
            if let activeID = eqPresets.activePresetID,
               let preset = eqPresets.presets.first(where: { $0.id == activeID }) {
                return preset.name
            }
            return "Custom"
        }()

        let transitionMode: String = {
            if settings.crossfadeEnabled { return "crossfade" }
            if settings.gaplessEnabled { return "gapless" }
            return "off"
        }()

        return WatchPlayerStatePayload(
            trackID: track?.id.uuidString,
            title: track.map { $0.title.isEmpty ? $0.fileName : $0.title } ?? "",
            artist: track?.artist ?? "",
            album: track?.album ?? "",
            audioFormat: audioFormat,
            isPlaying: isPlaying,
            playbackStartTimestamp: playbackStart,
            elapsedTime: elapsed,
            duration: duration,
            volume: Double(pvm?.volume ?? 0.5),
            isFavorite: track.map { pvm?.isFavorite($0) ?? false } ?? false,
            shuffleMode: pvm?.shuffleMode ?? false,
            repeatMode: pvm?.repeatMode.rawValue ?? "off",
            eqEnabled: eqManager.isEnabled,
            activeEQPresetID: eqPresets.activePresetID?.uuidString,
            activeEQPresetName: activePresetName,
            eqPresets: eqPresets.presets.map { WatchEQPresetDTO(id: $0.id.uuidString, name: $0.name) },
            spatialEnabled: settings.spatialAudioEnabled,
            transitionMode: transitionMode,
            rgMode: settings.rgMode,
            autoVolumeLevelingEnabled: settings.autoVolumeLevelingEnabled,
            accentHex: IOSThemeManager.shared.accentHex,
            appLanguage: settings.language,
            updatedAt: now,
            artworkVersion: track?.id.uuidString
        )
    }

    private func buildCatalogPayload() async -> WatchCatalogPayload {
        let pvm = playerVM ?? PlayerViewModel.shared
        let lvm = libraryVM ?? LibraryViewModel.shared
        let smartVM = SmartPlaylistViewModel.shared

        let favoriteIDs = Set(pvm?.favorites.map(\.id) ?? [])

        // Build queue DTOs (prefer explicit Up Next queue; fall back to current playback list starting at current track)
        var queueDTOs: [WatchTrackDTO] = []
        if let pvm, !pvm.queue.isEmpty {
            queueDTOs = pvm.queue.prefix(50).map { item in
                WatchTrackDTO(
                    id: "q:\(item.id.uuidString)",
                    title: item.track.title.isEmpty ? item.track.fileName : item.track.title,
                    artist: item.track.artist,
                    album: item.track.album,
                    duration: item.track.duration,
                    isFavorite: favoriteIDs.contains(item.track.id)
                )
            }
        } else if let pvm, !pvm.playerTracks.isEmpty {
            let startIdx: Int
            if let current = pvm.currentTrack,
               let idx = pvm.playerTracks.firstIndex(where: { $0.id == current.id }) {
                startIdx = idx
            } else {
                startIdx = 0
            }
            let tail = Array(pvm.playerTracks[startIdx...])
            let head = startIdx > 0 ? Array(pvm.playerTracks[..<startIdx]) : []
            let rotated = (tail + head).prefix(50)
            queueDTOs = rotated.map { track in
                WatchTrackDTO(
                    id: "t:\(track.id.uuidString)",
                    title: track.title.isEmpty ? track.fileName : track.title,
                    artist: track.artist,
                    album: track.album,
                    duration: track.duration,
                    isFavorite: favoriteIDs.contains(track.id)
                )
            }
        }

        let favDTOs: [WatchTrackDTO] = (pvm?.availableFavorites ?? []).prefix(50).map { track in
            makeTrackDTO(track, favoriteIDs: favoriteIDs)
        }

        let playlistDTOs: [WatchCollectionDTO] = (lvm?.playlists ?? []).map { pl in
            WatchCollectionDTO(
                id: pl.name,
                name: pl.name,
                trackCount: pl.tracks.count,
                icon: "music.note.list",
                isSmart: false
            )
        }

        let favKeys = SmartPlaylistEngine.buildFavoriteKeySet(from: pvm?.favorites ?? [])
        let libraryTracks = lvm?.tracks ?? []
        let smartDTOs: [WatchCollectionDTO] = smartVM.playlists.map { sp in
            let count = smartVM.tracks(for: sp, library: libraryTracks, favoriteURLs: favKeys, useCache: true).count
            return WatchCollectionDTO(
                id: sp.id.uuidString,
                name: sp.name,
                trackCount: count,
                icon: sp.icon.isEmpty ? "sparkles" : sp.icon,
                isSmart: true
            )
        }

        if cachedRecommendations.isEmpty,
           SettingsManager.shared.trackStatisticsEnabled,
           !libraryTracks.isEmpty {
            let res = await RecommendationService.shared.buildAll(
                from: libraryTracks,
                favoriteTrackIDs: favoriteIDs,
                sectionLimit: 10,
                mixedLimit: 40
            )
            cachedRecommendations = res.mixed.map(\.track)
        }

        let recDTOs = cachedRecommendations.prefix(40).map { makeTrackDTO($0, favoriteIDs: favoriteIDs) }

        return WatchCatalogPayload(
            queue: queueDTOs,
            favorites: favDTOs,
            playlists: playlistDTOs,
            smartPlaylists: smartDTOs,
            recommendations: recDTOs
        )
    }

    private func makeTrackDTO(_ track: Track, favoriteIDs: Set<UUID>) -> WatchTrackDTO {
        WatchTrackDTO(
            id: track.id.uuidString,
            title: track.title.isEmpty ? track.fileName : track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            isFavorite: favoriteIDs.contains(track.id)
        )
    }

    private func buildLibraryIndexPayload() -> WatchLibraryIndexPayload {
        let pvm = playerVM ?? PlayerViewModel.shared
        let lvm = libraryVM ?? LibraryViewModel.shared
        let tracks = lvm?.tracks ?? []
        let favoriteIDs = Set(pvm?.favorites.map(\.id) ?? [])

        var hash: UInt64 = 14695981039346656037
        @inline(__always) func mix(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1099511628211
            }
            hash ^= 0xFF
            hash = hash &* 1099511628211
        }

        let dtos: [WatchLibraryTrackDTO] = tracks.map { track in
            let title = track.title.isEmpty ? track.fileName : track.title
            let genre = track.genre ?? ""
            let isFav = favoriteIDs.contains(track.id)
            mix(track.id.uuidString)
            mix(title)
            mix(track.artist)
            mix(track.album)
            mix(genre)
            mix(isFav ? "1" : "0")
            return WatchLibraryTrackDTO(
                id: track.id.uuidString,
                title: title,
                artist: track.artist,
                album: track.album,
                genre: genre,
                duration: track.duration,
                trackNumber: track.trackNumber,
                isFavorite: isFav
            )
        }

        let revision = "\(dtos.count)-\(String(hash, radix: 16))"
        return WatchLibraryIndexPayload(
            revision: revision,
            updatedAt: Date().timeIntervalSince1970,
            tracks: dtos
        )
    }

    /// Compresses and delivers the full library tag index only if its revision differs from the Watch cache.
    /// Returns inline LZFSE bytes for immediate `replyHandler` delivery when <= 45 KB; otherwise schedules background `transferFile`.
    private func prepareLibraryIndexTransfer(watchRevision: String?) -> Data? {
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        guard session.activationState == .activated else { return nil }

        let index = buildLibraryIndexPayload()
        if let watchRevision, !watchRevision.isEmpty, watchRevision == index.revision {
            lastSentLibraryRevision = index.revision
            return nil
        }

        guard let rawJSON = try? encoder.encode(index),
              let compressed = try? (rawJSON as NSData).compressed(using: .lzfse) as Data else {
            return nil
        }

        lastSentLibraryRevision = index.revision
        if compressed.count <= 45_000 {
            return compressed
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch_library_\(UUID().uuidString).lzfse")
        do {
            try compressed.write(to: tempURL, options: .atomic)
            session.transferFile(tempURL, metadata: [
                "kind": WatchBridgeKeys.libraryFileKind,
                "revision": index.revision
            ])
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
        }
        return nil
    }

    private func libraryPool(scopeType: String, groupValue: String, from tracks: [Track]) -> [Track] {
        let trackTitle: (Track) -> String = { $0.title.isEmpty ? $0.fileName : $0.title }
        switch scopeType {
        case "album":
            return tracks
                .filter { $0.album == groupValue }
                .sorted {
                    let n1 = $0.trackNumber ?? Int.max
                    let n2 = $1.trackNumber ?? Int.max
                    if n1 != n2 { return n1 < n2 }
                    return trackTitle($0).localizedCaseInsensitiveCompare(trackTitle($1)) == .orderedAscending
                }
        case "artist":
            return tracks
                .filter { $0.artist == groupValue }
                .sorted {
                    let aCmp = $0.album.localizedCaseInsensitiveCompare($1.album)
                    if aCmp != .orderedSame { return aCmp == .orderedAscending }
                    let n1 = $0.trackNumber ?? Int.max
                    let n2 = $1.trackNumber ?? Int.max
                    if n1 != n2 { return n1 < n2 }
                    return trackTitle($0).localizedCaseInsensitiveCompare(trackTitle($1)) == .orderedAscending
                }
        case "genre":
            return tracks
                .filter { ($0.genre ?? "") == groupValue }
                .sorted {
                    let arCmp = $0.artist.localizedCaseInsensitiveCompare($1.artist)
                    if arCmp != .orderedSame { return arCmp == .orderedAscending }
                    return trackTitle($0).localizedCaseInsensitiveCompare(trackTitle($1)) == .orderedAscending
                }
        default:
            return tracks.sorted {
                trackTitle($0).localizedCaseInsensitiveCompare(trackTitle($1)) == .orderedAscending
            }
        }
    }

    // MARK: - Watch Artwork Compression

    private func prepareWatchArtworkIfNeeded(for track: Track) {
        let trackID = track.id
        if lastEncodedArtworkTrackID == trackID && cachedCompressedArtworkData != nil {
            return
        }
        if isPreparingArtworkForTrackID == trackID {
            return
        }
        isPreparingArtworkForTrackID = trackID

        let customArtistArt = UserArtworkManager.load(for: .artist(track.artist))
        let trackCopy = track

        Task.detached(priority: .utility) { [weak self] in
            let data = await Self.compressArtworkForWatch(track: trackCopy, customArtistArt: customArtistArt)
            await MainActor.run {
                guard let self else { return }
                if self.isPreparingArtworkForTrackID == trackID {
                    self.isPreparingArtworkForTrackID = nil
                }
                guard (self.playerVM ?? PlayerViewModel.shared)?.currentTrack?.id == trackID else { return }
                self.lastEncodedArtworkTrackID = trackID
                self.cachedCompressedArtworkData = data
                self.pushArtworkToWatch(data: data, trackID: trackID.uuidString)
            }
        }
    }

    private func pushArtworkToWatch(data: Data?, trackID: String) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let statePayload = buildStatePayload()
        guard let stateData = try? encoder.encode(statePayload) else { return }

        var packet: [String: Any] = [
            WatchBridgeKeys.stateData: stateData,
            WatchBridgeKeys.artworkTrackID: trackID
        ]
        if let data {
            packet[WatchBridgeKeys.artworkData] = data
        }

        try? session.updateApplicationContext(packet)
        if session.isReachable {
            session.sendMessage(packet, replyHandler: nil, errorHandler: nil)
        }
    }

    private nonisolated static func resolveValidArtworkURL(_ url: URL) -> URL {
        var candidate = url
        if candidate.fragment != nil {
            var comps = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
            comps?.fragment = nil
            if let stripped = comps?.url {
                candidate = stripped
            }
        }
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let path = candidate.path
        if let r = path.range(of: "/ArtworkCache/") {
            let rel = String(path[r.upperBound...])
            let cand = ImageCache.cacheDirectory().appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: cand.path) {
                return cand
            }
        }
        if let r = path.range(of: "/Documents/") {
            let rel = String(path[r.upperBound...])
            let cand = AppStoragePaths.documentsURL.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: cand.path) {
                return cand
            }
        }
        return candidate
    }

    private nonisolated static func compressArtworkForWatch(
        track: Track,
        customArtistArt: UIImage?,
        dimension: CGFloat = 160,
        quality: CGFloat = 0.52,
        allowSlowEnrichment: Bool = true
    ) async -> Data? {
        var rawImage: UIImage? = nil

        if let thumbURL = track.thumbURL(size: "400") {
            let resolved = resolveValidArtworkURL(thumbURL)
            if FileManager.default.fileExists(atPath: resolved.path),
               let img = UIImage(contentsOfFile: resolved.path) {
                rawImage = img
            }
        }

        if rawImage == nil, let artURL = track.albumArtURL {
            let resolved = resolveValidArtworkURL(artURL)
            if let cached = ImageCache.shared.cachedImage(for: resolved, maxPixelSize: 300) {
                rawImage = cached
            } else if FileManager.default.fileExists(atPath: resolved.path),
                      let img = UIImage(contentsOfFile: resolved.path) {
                rawImage = img
            }
        }

        if rawImage == nil {
            let folder = resolveValidArtworkURL(track.url).deletingLastPathComponent()
            let names = ["cover.jpg", "cover.png", "cover.jpeg", "folder.jpg", "folder.png", "front.jpg", "front.png"]
            for name in names {
                let candidate = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path),
                   let img = UIImage(contentsOfFile: candidate.path) {
                    rawImage = img
                    break
                }
            }
        }

        if rawImage == nil, let userArt = customArtistArt {
            rawImage = userArt
        }

        if rawImage == nil, allowSlowEnrichment, let enrichedURL = await MetadataReader.enrichArtwork(for: track) {
            let resolved = resolveValidArtworkURL(enrichedURL)
            if FileManager.default.fileExists(atPath: resolved.path),
               let img = UIImage(contentsOfFile: resolved.path) {
                rawImage = img
            }
        }

        guard let img = rawImage else { return nil }

        let targetSize = CGSize(width: dimension, height: dimension)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            let src = img.size
            if src.width > 0 && src.height > 0 {
                let scale = max(targetSize.width / src.width, targetSize.height / src.height)
                let drawW = src.width * scale
                let drawH = src.height * scale
                let originX = (targetSize.width - drawW) / 2.0
                let originY = (targetSize.height - drawH) / 2.0
                img.draw(in: CGRect(x: originX, y: originY, width: drawW, height: drawH))
            } else {
                img.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        }

        if let jpeg = rendered.jpegData(compressionQuality: quality), jpeg.count <= 48_000 {
            return jpeg
        }
        return rendered.jpegData(compressionQuality: min(quality, 0.30))
    }

    // MARK: - Inbound Command Execution

    private func handleCommandData(_ data: Data) async -> [String: Data] {
        guard let cmd = try? decoder.decode(WatchCommandPayload.self, from: data),
              let action = WatchCommandPayload.Action(rawValue: cmd.action) else {
            return [:]
        }

        let pvm = playerVM ?? PlayerViewModel.shared
        let lvm = libraryVM ?? LibraryViewModel.shared

        var explicitElapsed: TimeInterval? = nil
        var statusError: String? = nil

        switch action {
        case .togglePlayPause:
            if let pvm {
                if pvm.currentTrack == nil && (lvm?.tracks.isEmpty ?? true) {
                    _ = lvm?.loadWatchedFolders()
                    _ = await lvm?.loadTracksFromCache()
                }
                pvm.togglePlayPause()
                LiveActivityManager.shared.updatePlaybackState(isPlaying: pvm.isPlaying, currentTime: pvm.currentTime)
                if pvm.currentTrack == nil {
                    statusError = "open_iphone_hint"
                }
            } else {
                statusError = "open_iphone_hint"
            }

        case .skipNext:
            pvm?.skipToNextTrack()
            if let pvm {
                LiveActivityManager.shared.updateNowPlaying()
                if pvm.currentTrack != nil {
                    explicitElapsed = 0
                }
            }

        case .skipPrevious:
            pvm?.playPreviousTrack()
            if let pvm {
                LiveActivityManager.shared.updateNowPlaying()
                if pvm.currentTime <= 10 {
                    explicitElapsed = 0
                }
            }

        case .seek:
            if let pvm, let fraction = cmd.doubleArg, pvm.duration > 0 {
                let clamped = min(max(fraction, 0), 1)
                pvm.seek(to: clamped)
                explicitElapsed = clamped * pvm.duration
            }

        case .setVolume:
            if let pvm, let vol = cmd.doubleArg {
                lastWatchVolumeCommandDate = Date()
                let clamped = Float(min(max(vol, 0), 1))
                pvm.volume = clamped
                // Also mirror back state without delay
            }

        case .toggleFavorite:
            if let pvm, let track = pvm.currentTrack {
                pvm.toggleFavorite(track)
                MPRemoteCommandCenter.shared().likeCommand.isActive = pvm.isFavorite(track)
            }

        case .toggleShuffle:
            if let pvm {
                pvm.shuffleMode.toggle()
                pvm.service.clearPreload()
            }

        case .cycleRepeatMode:
            if let pvm {
                switch pvm.repeatMode {
                case .off: pvm.repeatMode = .all
                case .all: pvm.repeatMode = .one
                case .one: pvm.repeatMode = .off
                }
            }

        case .setEqualizerEnabled:
            let enabled = cmd.boolArg ?? !EqualizerManager.shared.isEnabled
            let eq = EqualizerManager.shared
            eq.isEnabled = enabled
            eq.save()
            NotificationCenter.default.post(name: .eqDidChange, object: nil)
            LiveActivityManager.shared.updateNowPlaying()

        case .selectEQPreset:
            if let idStr = cmd.stringArg,
               let presetID = UUID(uuidString: idStr),
               let preset = EQPresetManager.shared.presets.first(where: { $0.id == presetID }) {
                EQPresetManager.shared.applyPreset(preset)
            } else {
                EQPresetManager.shared.activePresetID = nil
                let eq = EqualizerManager.shared
                for i in eq.bands.indices {
                    eq.bands[i].gain = 0
                }
                eq.isEnabled = false
                eq.save()
                NotificationCenter.default.post(name: .eqDidChange, object: nil)
            }
            LiveActivityManager.shared.updateNowPlaying()

        case .toggleSpatialAudio:
            let next = !SettingsManager.shared.spatialAudioEnabled
            SettingsManager.shared.setSpatialAudioEnabled(next)
            LiveActivityManager.shared.updateNowPlaying()

        case .setTransitionMode:
            let mode = cmd.stringArg ?? "off"
            let settings = SettingsManager.shared
            switch mode {
            case "gapless":
                if settings.crossfadeEnabled { settings.setCrossfade(enabled: false) }
                if !settings.gaplessEnabled { settings.setGapless(enabled: true) }
            case "crossfade":
                if settings.gaplessEnabled { settings.setGapless(enabled: false) }
                if !settings.crossfadeEnabled { settings.setCrossfade(enabled: true) }
            default:
                if settings.crossfadeEnabled { settings.setCrossfade(enabled: false) }
                if settings.gaplessEnabled { settings.setGapless(enabled: false) }
            }
            LiveActivityManager.shared.updateNowPlaying()

        case .setReplayGainMode:
            let mode = cmd.stringArg ?? "off"
            SettingsManager.shared.setRGMode(mode)
            pvm?.service.applyCurrentRG()
            LiveActivityManager.shared.updateNowPlaying()

        case .setAutoVolumeLeveling:
            let enabled = cmd.boolArg ?? !SettingsManager.shared.autoVolumeLevelingEnabled
            SettingsManager.shared.setAutoVolumeLevelingEnabled(enabled)
            pvm?.service.applyCurrentRG()
            LiveActivityManager.shared.updateNowPlaying()

        case .playQueueTrack:
            if let pvm, let idStr = cmd.stringArg {
                if idStr.hasPrefix("q:"), let uuid = UUID(uuidString: String(idStr.dropFirst(2))),
                   let item = pvm.queue.first(where: { $0.id == uuid }) {
                    pvm.playNowFromQueue(item)
                    explicitElapsed = 0
                } else {
                    let cleanID = idStr.hasPrefix("t:") ? String(idStr.dropFirst(2)) : idStr
                    if let uuid = UUID(uuidString: cleanID) {
                        if let track = pvm.playerTracks.first(where: { $0.id == uuid }) {
                            let ctx = pvm.activeContextID ?? "library"
                            pvm.startPlayback(track: track, from: pvm.playerTracks, contextID: ctx)
                            explicitElapsed = 0
                        } else if let track = (lvm?.tracks ?? []).first(where: { $0.id == uuid }) {
                            let pool = lvm?.filteredTracks ?? [track]
                            pvm.startPlayback(track: track, from: pool, contextID: "tracks")
                            explicitElapsed = 0
                        }
                    }
                }
            }

        case .playFavorite:
            if let pvm {
                let favs = pvm.availableFavorites
                if !favs.isEmpty {
                    let shouldShuffle = cmd.boolArg ?? false
                    pvm.shuffleMode = shouldShuffle
                    pvm.service.clearPreload()
                    if let idStr = cmd.stringArg,
                       let uuid = UUID(uuidString: idStr),
                       let chosen = favs.first(where: { $0.id == uuid }) {
                        pvm.startPlayback(track: chosen, from: favs, contextID: "favorites")
                    } else if let first = (shouldShuffle ? favs.shuffled().first : favs.first) {
                        pvm.startPlayback(track: first, from: favs, contextID: "favorites")
                    }
                    explicitElapsed = 0
                }
            }

        case .playPlaylist:
            if let pvm, let lvm, let playlistName = cmd.stringArg,
               let pl = lvm.playlists.first(where: { $0.name == playlistName }),
               !pl.tracks.isEmpty {
                let shouldShuffle = cmd.boolArg ?? false
                pvm.shuffleMode = shouldShuffle
                pvm.service.clearPreload()
                if let trackIDStr = cmd.extraArg,
                   let trackUUID = UUID(uuidString: trackIDStr),
                   let chosen = pl.tracks.first(where: { $0.id == trackUUID }) {
                    pvm.startPlayback(track: chosen, from: pl.tracks, contextID: "playlist:\(playlistName)")
                } else if let first = (shouldShuffle ? pl.tracks.shuffled().first : pl.tracks.first) {
                    pvm.startPlayback(track: first, from: pl.tracks, contextID: "playlist:\(playlistName)")
                }
                explicitElapsed = 0
            }

        case .playSmartPlaylist:
            if let pvm, let lvm,
               let idStr = cmd.stringArg,
               let spID = UUID(uuidString: idStr),
               let sp = SmartPlaylistViewModel.shared.playlists.first(where: { $0.id == spID }) {
                let favKeys = SmartPlaylistEngine.buildFavoriteKeySet(from: pvm.favorites)
                let spTracks = SmartPlaylistViewModel.shared.tracks(for: sp, library: lvm.tracks, favoriteURLs: favKeys, useCache: true)
                if !spTracks.isEmpty {
                    let shouldShuffle = cmd.boolArg ?? false
                    pvm.shuffleMode = shouldShuffle
                    pvm.service.clearPreload()
                    if let trackIDStr = cmd.extraArg,
                       let trackUUID = UUID(uuidString: trackIDStr),
                       let chosen = spTracks.first(where: { $0.id == trackUUID }) {
                        pvm.startPlayback(track: chosen, from: spTracks, contextID: "smart:\(sp.id.uuidString)")
                    } else if let first = (shouldShuffle ? spTracks.shuffled().first : spTracks.first) {
                        pvm.startPlayback(track: first, from: spTracks, contextID: "smart:\(sp.id.uuidString)")
                    }
                    explicitElapsed = 0
                }
            }

        case .playRecommendation:
            if let pvm {
                if cachedRecommendations.isEmpty,
                   let lvm,
                   SettingsManager.shared.trackStatisticsEnabled,
                   !lvm.tracks.isEmpty {
                    let favIDs = Set(pvm.favorites.map(\.id))
                    let result = await RecommendationService.shared.buildAll(from: lvm.tracks, favoriteTrackIDs: favIDs, sectionLimit: 10, mixedLimit: 40)
                    cachedRecommendations = result.mixed.map(\.track)
                }
                let recTracks = cachedRecommendations
                if !recTracks.isEmpty {
                    let shouldShuffle = cmd.boolArg ?? false
                    pvm.shuffleMode = shouldShuffle
                    pvm.service.clearPreload()
                    if let idStr = cmd.stringArg,
                       let uuid = UUID(uuidString: idStr),
                       let chosen = recTracks.first(where: { $0.id == uuid }) {
                        pvm.startPlayback(track: chosen, from: recTracks, contextID: "rec_mixed")
                    } else if let first = (shouldShuffle ? recTracks.shuffled().first : recTracks.first) {
                        pvm.startPlayback(track: first, from: recTracks, contextID: "rec_mixed")
                    }
                    explicitElapsed = 0
                }
            }

        case .playLibraryTrack:
            if let pvm, let lvm,
               let idStr = cmd.stringArg,
               let trackUUID = UUID(uuidString: idStr),
               let chosen = lvm.tracks.first(where: { $0.id == trackUUID }) {
                let rawScope = cmd.extraArg ?? "all"
                let scopeType: String
                let groupValue: String
                if rawScope.hasPrefix("album:") {
                    scopeType = "album"
                    groupValue = String(rawScope.dropFirst(6))
                } else if rawScope.hasPrefix("artist:") {
                    scopeType = "artist"
                    groupValue = String(rawScope.dropFirst(7))
                } else if rawScope.hasPrefix("genre:") {
                    scopeType = "genre"
                    groupValue = String(rawScope.dropFirst(6))
                } else {
                    scopeType = "all"
                    groupValue = ""
                }
                let pool = libraryPool(scopeType: scopeType, groupValue: groupValue, from: lvm.tracks)
                if let shouldShuffle = cmd.boolArg {
                    pvm.shuffleMode = shouldShuffle
                    pvm.service.clearPreload()
                }
                pvm.startPlayback(track: chosen, from: pool.isEmpty ? [chosen] : pool, contextID: "watch_lib_\(scopeType)")
                explicitElapsed = 0
            }

        case .playLibraryGroup:
            if let pvm, let lvm {
                let scopeType = cmd.stringArg ?? "all"
                let groupValue = cmd.extraArg ?? ""
                let pool = libraryPool(scopeType: scopeType, groupValue: groupValue, from: lvm.tracks)
                if !pool.isEmpty {
                    let shouldShuffle = cmd.boolArg ?? false
                    pvm.shuffleMode = shouldShuffle
                    pvm.service.clearPreload()
                    if let first = (shouldShuffle ? pool.shuffled().first : pool.first) {
                        pvm.startPlayback(track: first, from: pool, contextID: "watch_lib_\(scopeType)")
                        explicitElapsed = 0
                    }
                }
            }

        case .requestArtworkThumbnail:
            if let lvm,
               let idStr = cmd.stringArg,
               let trackUUID = UUID(uuidString: idStr),
               let track = lvm.tracks.first(where: { $0.id == trackUUID }) {
                let customArt = UserArtworkManager.load(for: .artist(track.artist))
                if let thumbData = await Self.compressArtworkForWatch(
                    track: track,
                    customArtistArt: customArt,
                    dimension: 80,
                    quality: 0.45,
                    allowSlowEnrichment: false
                ),
                   let idData = idStr.data(using: .utf8) {
                    return [
                        WatchBridgeKeys.thumbnailData: thumbData,
                        WatchBridgeKeys.thumbnailTrackID: idData
                    ]
                }
            }
            return [:]

        case .requestLibraryIndex:
            if let inlineData = prepareLibraryIndexTransfer(watchRevision: cmd.stringArg) {
                return [WatchBridgeKeys.libraryIndexCompressed: inlineData]
            }
            return [:]

        case .requestState:
            if let track = pvm?.currentTrack {
                prepareWatchArtworkIfNeeded(for: track)
            }

        case .requestCatalog:
            let catalog = await buildCatalogPayload()
            var response: [String: Data] = [:]
            if let cData = try? encoder.encode(catalog) {
                response[WatchBridgeKeys.catalogData] = cData
            }
            let statePayload = buildStatePayload()
            if let sData = try? encoder.encode(statePayload) {
                response[WatchBridgeKeys.stateData] = sData
            }
            return response

        case .requestCollectionTracks:
            let collectionID = cmd.stringArg ?? ""
            let isSmart = cmd.boolArg ?? false
            let favIDs = Set(pvm?.favorites.map(\.id) ?? [])
            var dtos: [WatchTrackDTO] = []

            if isSmart {
                if let spID = UUID(uuidString: collectionID),
                   let sp = SmartPlaylistViewModel.shared.playlists.first(where: { $0.id == spID }) {
                    let favKeys = SmartPlaylistEngine.buildFavoriteKeySet(from: pvm?.favorites ?? [])
                    let libraryTracks = lvm?.tracks ?? []
                    let spTracks = SmartPlaylistViewModel.shared.tracks(for: sp, library: libraryTracks, favoriteURLs: favKeys, useCache: true)
                    dtos = spTracks.prefix(60).map { makeTrackDTO($0, favoriteIDs: favIDs) }
                }
            } else if let pl = lvm?.playlists.first(where: { $0.name == collectionID }) {
                dtos = pl.tracks.prefix(60).map { makeTrackDTO($0, favoriteIDs: favIDs) }
            }

            let tracksPayload = WatchCollectionTracksPayload(
                collectionID: collectionID,
                isSmart: isSmart,
                tracks: dtos
            )
            if let tData = try? encoder.encode(tracksPayload) {
                return [WatchBridgeKeys.collectionTracksData: tData]
            }
            return [:]
        }

        // Build updated state reply
        var response: [String: Data] = [:]
        let statePayload = buildStatePayload(explicitElapsed: explicitElapsed)
        if let stateData = try? encoder.encode(statePayload) {
            response[WatchBridgeKeys.stateData] = stateData
        }
        if let track = (playerVM ?? PlayerViewModel.shared)?.currentTrack,
           lastEncodedArtworkTrackID == track.id,
           let artData = cachedCompressedArtworkData {
            response[WatchBridgeKeys.artworkData] = artData
        }
        if let statusError, let errData = statusError.data(using: .utf8) {
            response[WatchBridgeKeys.statusError] = errData
        }

        // Also update application context in background
        if action != .setVolume && action != .requestState {
            pushState(explicitElapsed: explicitElapsed)
        }
        return response
    }
}

// MARK: - WCSessionDelegate

extension IOSWatchSessionManager: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.pushState(forceArtwork: true)
            await self.pushCatalogIfReachable()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable {
            Task { @MainActor in
                self.pushState(forceArtwork: true)
                await self.pushCatalogIfReachable()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let commandData = message[WatchBridgeKeys.commandData] as? Data else { return }
        Task { @MainActor in
            _ = await self.handleCommandData(commandData)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard let commandData = message[WatchBridgeKeys.commandData] as? Data else {
            replyHandler([:])
            return
        }
        nonisolated(unsafe) let safeReply = replyHandler
        Task { @MainActor in
            let dataDict = await self.handleCommandData(commandData)
            var response: [String: Any] = [:]
            for (k, v) in dataDict {
                if (k == WatchBridgeKeys.statusError || k == WatchBridgeKeys.thumbnailTrackID),
                   let str = String(data: v, encoding: .utf8) {
                    response[k] = str
                } else {
                    response[k] = v
                }
            }
            if let track = (self.playerVM ?? PlayerViewModel.shared)?.currentTrack {
                response[WatchBridgeKeys.artworkTrackID] = track.id.uuidString
            }
            safeReply(response)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didFinish fileTransfer: WCSessionFileTransfer,
        error: Error?
    ) {
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    }
}
#endif
