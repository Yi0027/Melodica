// Services,WatchSessionClient.swift
// Manages WatchConnectivity session, local artwork cache, optimistic UI state, and App Group sync for Watch widgets.

import Foundation
import SwiftUI
import UIKit
import Combine
import WatchConnectivity
import WatchKit
import WidgetKit

/// Observable watchOS client synchronizing playback, library catalog, artwork, and DSP controls with the paired iPhone.
@MainActor
final class WatchSessionClient: NSObject, ObservableObject {
    static let shared = WatchSessionClient()

    @Published var state: WatchPlayerStatePayload = .empty
    @Published var artworkImage: UIImage? = nil
    @Published var catalog: WatchCatalogPayload = .empty
    @Published var collectionTracks: [String: [WatchTrackDTO]] = [:]
    @Published var isLoadingCatalog: Bool = false
    @Published var loadingCollectionID: String? = nil
    @Published var isReachable: Bool = false
    @Published var isCompanionAppInstalled: Bool = true
    @Published var statusBannerKey: String? = nil
    @Published var isVolumeOverlayVisible: Bool = false
    @Published var libraryTracks: [WatchLibraryTrackDTO] = []
    @Published var libraryRevision: String = ""
    @Published var isLoadingLibraryIndex: Bool = false
    @Published var showLibraryArtwork: Bool {
        didSet {
            UserDefaults.standard.set(showLibraryArtwork, forKey: Self.showArtworkDefaultsKey)
            if !showLibraryArtwork {
                clearThumbnailCache()
            }
        }
    }
    @Published var thumbnailImages: [String: UIImage] = [:]

    private var cachedArtworkTrackID: String? = nil
    private var inFlightThumbnailIDs = Set<String>()
    private var thumbnailOrder: [String] = []
    private var lastCrownSendDate: Date = .distantPast
    private var crownThrottleTask: Task<Void, Never>?
    private var pendingCrownVolume: Double?
    private var suppressVolumeUpdateUntil: Date = .distantPast
    private var volumeOverlayHideTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?
    private var isFirstVolumeChangeHandled = false

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private static let showArtworkDefaultsKey = "watch_show_library_artwork"
    private static let maxCachedThumbnails = 120

    private static let isWatchWidgetsEnabled = true

    private override init() {
        self.showLibraryArtwork = UserDefaults.standard.bool(forKey: Self.showArtworkDefaultsKey)
        super.init()
        loadCachedWidgetSnapshot()
        loadCachedLibraryIndex()
        activate()
    }

    /// Parses the synced iPhone theme accent color hex string into a SwiftUI Color.
    var accentColor: Color {
        Self.colorFromHex(state.accentHex) ?? Color(red: 0.98, green: 0.176, blue: 0.282)
    }

    /// Returns the locale synchronized from the paired iPhone settings, falling back to the system locale.
    var appLocale: Locale {
        state.appLanguage.isEmpty ? .current : Locale(identifier: state.appLanguage)
    }

    /// Resolves a localized string using the iPhone-synced language bundle so dynamic text stays in sync with `.environment(\.locale)`.
    func localized(_ key: String) -> String {
        let lang = state.appLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lang.isEmpty else {
            return Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        }

        let baseCode = lang.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        let candidates = [lang, lang.replacingOccurrences(of: "_", with: "-"), baseCode].compactMap { $0 }

        for candidate in candidates {
            if let path = Bundle.main.path(forResource: candidate, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle.localizedString(forKey: key, value: nil, table: nil)
            }
        }
        return Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    private func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        isReachable = session.isReachable
    }

    // MARK: - Requests & Sync

    func refreshAll() {
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.requestState.rawValue), silentIfUnreachable: true)
        requestCatalog()
        requestLibraryIndex()
    }

    func requestLibraryIndex(force: Bool = false) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        isLoadingLibraryIndex = true
        let cmd = WatchCommandPayload(
            action: WatchCommandPayload.Action.requestLibraryIndex.rawValue,
            stringArg: force ? "" : libraryRevision
        )
        sendCommand(cmd, silentIfUnreachable: !force) { [weak self] in
            self?.isLoadingLibraryIndex = false
        }
    }

    func requestCatalog() {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        isLoadingCatalog = true
        let cmd = WatchCommandPayload(action: WatchCommandPayload.Action.requestCatalog.rawValue)
        sendCommand(cmd, silentIfUnreachable: true) { [weak self] in
            self?.isLoadingCatalog = false
        }
    }

    func collectionCacheKey(id: String, isSmart: Bool) -> String {
        "\(isSmart ? "smart" : "pl"):\(id)"
    }

    func requestCollectionTracks(_ collection: WatchCollectionDTO) {
        let key = collectionCacheKey(id: collection.id, isSmart: collection.isSmart)
        loadingCollectionID = key
        let cmd = WatchCommandPayload(
            action: WatchCommandPayload.Action.requestCollectionTracks.rawValue,
            stringArg: collection.id,
            boolArg: collection.isSmart
        )
        sendCommand(cmd, silentIfUnreachable: false) { [weak self] in
            if self?.loadingCollectionID == key {
                self?.loadingCollectionID = nil
            }
        }
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        WKInterfaceDevice.current().play(.click)
        if state.hasTrack {
            let now = Date().timeIntervalSince1970
            if state.isPlaying {
                state.elapsedTime = state.liveElapsedTime()
                state.playbackStartTimestamp = 0
                state.isPlaying = false
            } else {
                state.playbackStartTimestamp = now - state.elapsedTime
                state.isPlaying = true
            }
            persistWidgetSnapshot()
        }
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.togglePlayPause.rawValue))
    }

    func skipNext() {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.skipNext.rawValue))
    }

    func skipPrevious() {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.skipPrevious.rawValue))
    }

    func seek(toFraction fraction: Double) {
        let clamped = min(max(fraction, 0), 1)
        if state.duration > 0 {
            let newElapsed = clamped * state.duration
            state.elapsedTime = newElapsed
            state.playbackStartTimestamp = state.isPlaying ? (Date().timeIntervalSince1970 - newElapsed) : 0
            persistWidgetSnapshot()
        }
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.seek.rawValue, doubleArg: clamped))
    }

    func setVolumeFromCrown(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        guard abs(clamped - state.volume) > 0.002 || !isFirstVolumeChangeHandled else { return }
        isFirstVolumeChangeHandled = true

        state.volume = clamped
        suppressVolumeUpdateUntil = Date().addingTimeInterval(0.4)
        showVolumeHUD()

        let now = Date()
        if now.timeIntervalSince(lastCrownSendDate) >= 0.06 {
            lastCrownSendDate = now
            crownThrottleTask?.cancel()
            crownThrottleTask = nil
            pendingCrownVolume = nil
            sendVolumeImmediately(clamped)
        } else {
            pendingCrownVolume = clamped
            if crownThrottleTask == nil {
                crownThrottleTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 65_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.crownThrottleTask = nil
                    if let target = self.pendingCrownVolume {
                        self.pendingCrownVolume = nil
                        self.lastCrownSendDate = Date()
                        self.sendVolumeImmediately(target)
                    }
                }
            }
        }
    }

    private func sendVolumeImmediately(_ value: Double) {
        sendCommand(
            WatchCommandPayload(action: WatchCommandPayload.Action.setVolume.rawValue, doubleArg: value),
            silentIfUnreachable: true
        )
    }

    private func showVolumeHUD() {
        isVolumeOverlayVisible = true
        volumeOverlayHideTask?.cancel()
        volumeOverlayHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard !Task.isCancelled else { return }
            self?.isVolumeOverlayVisible = false
        }
    }

    func toggleFavorite() {
        WKInterfaceDevice.current().play(.click)
        state.isFavorite.toggle()
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.toggleFavorite.rawValue))
    }

    func toggleShuffle() {
        WKInterfaceDevice.current().play(.click)
        state.shuffleMode.toggle()
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.toggleShuffle.rawValue))
    }

    func cycleRepeatMode() {
        WKInterfaceDevice.current().play(.click)
        switch state.repeatMode {
        case "off": state.repeatMode = "all"
        case "all": state.repeatMode = "one"
        default: state.repeatMode = "off"
        }
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.cycleRepeatMode.rawValue))
    }

    // MARK: - Library Playback

    func playQueueTrack(id: String) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.playQueueTrack.rawValue, stringArg: id))
    }

    func playFavorite(id: String? = nil, shuffle: Bool = false) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.playFavorite.rawValue, stringArg: id, boolArg: shuffle))
    }

    func playPlaylist(name: String, trackID: String? = nil, shuffle: Bool = false) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(
            action: WatchCommandPayload.Action.playPlaylist.rawValue,
            stringArg: name,
            boolArg: shuffle,
            extraArg: trackID
        ))
    }

    func playSmartPlaylist(id: String, trackID: String? = nil, shuffle: Bool = false) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(
            action: WatchCommandPayload.Action.playSmartPlaylist.rawValue,
            stringArg: id,
            boolArg: shuffle,
            extraArg: trackID
        ))
    }

    func playRecommendation(id: String? = nil, shuffle: Bool = false) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.playRecommendation.rawValue, stringArg: id, boolArg: shuffle))
    }

    func playLibraryTrack(id: String, scope: String = "all", shuffle: Bool? = nil) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(
            action: WatchCommandPayload.Action.playLibraryTrack.rawValue,
            stringArg: id,
            boolArg: shuffle,
            extraArg: scope
        ))
    }

    func playLibraryGroup(groupType: String, name: String, shuffle: Bool = false) {
        WKInterfaceDevice.current().play(.click)
        sendCommand(WatchCommandPayload(
            action: WatchCommandPayload.Action.playLibraryGroup.rawValue,
            stringArg: groupType,
            boolArg: shuffle,
            extraArg: name
        ))
    }

    // MARK: - Audio DSP Controls

    func setEqualizerEnabled(_ enabled: Bool) {
        WKInterfaceDevice.current().play(.click)
        state.eqEnabled = enabled
        if !enabled {
            state.activeEQPresetName = "Flat"
        } else if let id = state.activeEQPresetID,
                  let match = state.eqPresets.first(where: { $0.id == id }) {
            state.activeEQPresetName = match.name
        } else {
            state.activeEQPresetName = "Custom"
        }
        persistWidgetSnapshot()
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.setEqualizerEnabled.rawValue, boolArg: enabled))
    }

    func selectEQPreset(id: String?) {
        WKInterfaceDevice.current().play(.click)
        state.activeEQPresetID = id
        if let id, let match = state.eqPresets.first(where: { $0.id == id }) {
            state.activeEQPresetName = match.name
            state.eqEnabled = true
        } else {
            state.activeEQPresetName = "Flat"
            state.eqEnabled = false
        }
        persistWidgetSnapshot()
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.selectEQPreset.rawValue, stringArg: id))
    }

    func toggleSpatialAudio() {
        WKInterfaceDevice.current().play(.click)
        state.spatialEnabled.toggle()
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.toggleSpatialAudio.rawValue))
    }

    func setTransitionMode(_ mode: String) {
        WKInterfaceDevice.current().play(.click)
        state.transitionMode = mode
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.setTransitionMode.rawValue, stringArg: mode))
    }

    func setReplayGainMode(_ mode: String) {
        WKInterfaceDevice.current().play(.click)
        state.rgMode = mode
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.setReplayGainMode.rawValue, stringArg: mode))
    }

    func setAutoVolumeLeveling(_ enabled: Bool) {
        WKInterfaceDevice.current().play(.click)
        state.autoVolumeLevelingEnabled = enabled
        sendCommand(WatchCommandPayload(action: WatchCommandPayload.Action.setAutoVolumeLeveling.rawValue, boolArg: enabled))
    }

    // MARK: - Transport & Decoding

    private nonisolated struct WatchPacketData: Sendable {
        let stateData: Data?
        let artworkData: Data?
        let artworkTrackID: String?
        let catalogData: Data?
        let collectionTracksData: Data?
        let libraryIndexCompressed: Data?
        let thumbnailData: Data?
        let thumbnailTrackID: String?
        let statusError: String?
    }

    private func sendCommand(
        _ command: WatchCommandPayload,
        silentIfUnreachable: Bool = false,
        onComplete: (@MainActor @Sendable () -> Void)? = nil
    ) {
        guard WCSession.isSupported() else {
            onComplete?()
            return
        }
        let session = WCSession.default
        guard session.activationState == .activated else {
            onComplete?()
            return
        }
        guard session.isReachable else {
            isReachable = false
            if !silentIfUnreachable {
                showTemporaryBanner("watch_open_iphone_hint")
            }
            onComplete?()
            return
        }

        guard let cmdData = try? encoder.encode(command) else {
            onComplete?()
            return
        }

        Self.sendCommandData(
            cmdData,
            client: self,
            silentIfUnreachable: silentIfUnreachable,
            onComplete: onComplete
        )
    }

    private nonisolated static func sendCommandData(
        _ cmdData: Data,
        client: WatchSessionClient,
        silentIfUnreachable: Bool,
        onComplete: (@MainActor @Sendable () -> Void)?
    ) {
        WCSession.default.sendMessage([WatchBridgeKeys.commandData: cmdData]) { [weak client] reply in
            let packet = WatchPacketData(
                stateData: reply[WatchBridgeKeys.stateData] as? Data,
                artworkData: reply[WatchBridgeKeys.artworkData] as? Data,
                artworkTrackID: reply[WatchBridgeKeys.artworkTrackID] as? String,
                catalogData: reply[WatchBridgeKeys.catalogData] as? Data,
                collectionTracksData: reply[WatchBridgeKeys.collectionTracksData] as? Data,
                libraryIndexCompressed: reply[WatchBridgeKeys.libraryIndexCompressed] as? Data,
                thumbnailData: reply[WatchBridgeKeys.thumbnailData] as? Data,
                thumbnailTrackID: reply[WatchBridgeKeys.thumbnailTrackID] as? String,
                statusError: reply[WatchBridgeKeys.statusError] as? String
            )

            Task { @MainActor [weak client] in
                client?.processPacket(
                    stateData: packet.stateData,
                    artworkData: packet.artworkData,
                    artworkTrackID: packet.artworkTrackID,
                    catalogData: packet.catalogData,
                    collectionTracksData: packet.collectionTracksData,
                    libraryIndexCompressed: packet.libraryIndexCompressed,
                    thumbnailData: packet.thumbnailData,
                    thumbnailTrackID: packet.thumbnailTrackID,
                    statusError: packet.statusError
                )
                onComplete?()
            }
        } errorHandler: { [weak client] _ in
            Task { @MainActor [weak client] in
                if !silentIfUnreachable {
                    client?.showTemporaryBanner("watch_open_iphone_hint")
                }
                onComplete?()
            }
        }
    }

    private func processPacket(
        stateData: Data? = nil,
        artworkData: Data? = nil,
        artworkTrackID: String? = nil,
        catalogData: Data? = nil,
        collectionTracksData: Data? = nil,
        libraryIndexCompressed: Data? = nil,
        thumbnailData: Data? = nil,
        thumbnailTrackID: String? = nil,
        statusError: String? = nil
    ) {
        var didChangeWidgetData = false

        if let statusError, !statusError.isEmpty {
            showTemporaryBanner("watch_open_iphone_hint")
        }

        if let stateData, let decoded = try? decoder.decode(WatchPlayerStatePayload.self, from: stateData) {
            var next = decoded
            if Date() < suppressVolumeUpdateUntil {
                next.volume = state.volume
            }

            let trackChanged = (next.trackID != state.trackID)
            let significantChanged = trackChanged
                || next.isPlaying != state.isPlaying
                || abs(next.playbackStartTimestamp - state.playbackStartTimestamp) > 0.5
                || next.activeEQPresetName != state.activeEQPresetName

            if trackChanged && artworkData == nil {
                artworkImage = nil
                cachedArtworkTrackID = nil
            }

            state = next
            if significantChanged {
                didChangeWidgetData = true
            }
        }

        if let artworkData, !artworkData.isEmpty, let img = UIImage(data: artworkData) {
            let targetID = artworkTrackID ?? state.trackID
            if targetID == state.trackID || targetID == nil {
                artworkImage = img
                cachedArtworkTrackID = targetID
                saveWidgetArtwork(artworkData)
                didChangeWidgetData = true
            }
        } else if let artworkTrackID, artworkTrackID.isEmpty, state.trackID == nil {
            artworkImage = nil
            cachedArtworkTrackID = nil
            removeWidgetArtwork()
            didChangeWidgetData = true
        }

        if let catalogData, let decodedCatalog = try? decoder.decode(WatchCatalogPayload.self, from: catalogData) {
            catalog = decodedCatalog
            isLoadingCatalog = false
        }

        if let collectionTracksData,
           let decodedTracks = try? decoder.decode(WatchCollectionTracksPayload.self, from: collectionTracksData) {
            let key = collectionCacheKey(id: decodedTracks.collectionID, isSmart: decodedTracks.isSmart)
            collectionTracks[key] = decodedTracks.tracks
            if loadingCollectionID == key {
                loadingCollectionID = nil
            }
        }

        if let libraryIndexCompressed {
            applyCompressedLibraryIndex(libraryIndexCompressed, saveToDisk: true)
        }

        if let thumbnailData, !thumbnailData.isEmpty,
           let thumbnailTrackID, !thumbnailTrackID.isEmpty,
           let thumbImg = UIImage(data: thumbnailData) {
            storeThumbnail(thumbImg, rawData: thumbnailData, trackID: thumbnailTrackID)
        }

        if didChangeWidgetData {
            persistWidgetSnapshot()
        }
    }

    private func showTemporaryBanner(_ key: String) {
        statusBannerKey = key
        bannerClearTask?.cancel()
        bannerClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.statusBannerKey = nil
        }
    }

    // MARK: - App Group Cache for Watch Widgets

    private var widgetDefaults: UserDefaults {
        guard Self.isWatchWidgetsEnabled else { return .standard }
        return UserDefaults(suiteName: WatchBridgeKeys.watchAppGroup) ?? .standard
    }

    private var widgetContainerURL: URL? {
        guard Self.isWatchWidgetsEnabled else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WatchBridgeKeys.watchAppGroup)
    }

    private func loadCachedWidgetSnapshot() {
        if let data = widgetDefaults.data(forKey: WatchBridgeKeys.widgetStateDefaultsKey),
           let decoded = try? decoder.decode(WatchPlayerStatePayload.self, from: data) {
            state = decoded
        }
        if state.hasTrack, let container = widgetContainerURL {
            let artURL = container.appendingPathComponent(WatchBridgeKeys.widgetArtworkFileName)
            if let data = try? Data(contentsOf: artURL), let img = UIImage(data: data) {
                artworkImage = img
                cachedArtworkTrackID = state.trackID
            }
        }
    }

    private func persistWidgetSnapshot() {
        if let encoded = try? encoder.encode(state) {
            widgetDefaults.set(encoded, forKey: WatchBridgeKeys.widgetStateDefaultsKey)
        }
        if Self.isWatchWidgetsEnabled {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func saveWidgetArtwork(_ data: Data) {
        guard let container = widgetContainerURL else { return }
        let artURL = container.appendingPathComponent(WatchBridgeKeys.widgetArtworkFileName)
        try? data.write(to: artURL, options: .atomicWrite)
    }

    private func removeWidgetArtwork() {
        guard let container = widgetContainerURL else { return }
        let artURL = container.appendingPathComponent(WatchBridgeKeys.widgetArtworkFileName)
        try? FileManager.default.removeItem(at: artURL)
    }

    // MARK: - Local Library Index & Thumbnail LRU Cache

    private nonisolated static var libraryIndexCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("watch_library_index.lzfse")
    }

    private nonisolated static var thumbnailDirectoryURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("WatchThumbnails", isDirectory: true)
    }

    private nonisolated static func thumbnailFileURL(for trackID: String) -> URL? {
        let safeID = trackID.replacingOccurrences(of: "/", with: "_")
        return thumbnailDirectoryURL?.appendingPathComponent("\(safeID).jpg")
    }

    private nonisolated static func decompressAndDecodeLibraryIndex(_ compressedData: Data) -> WatchLibraryIndexPayload? {
        guard let rawJSON = try? (compressedData as NSData).decompressed(using: .lzfse) as Data else {
            return nil
        }
        return try? JSONDecoder().decode(WatchLibraryIndexPayload.self, from: rawJSON)
    }

    private func loadCachedLibraryIndex() {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let url = Self.libraryIndexCacheURL,
                  let compressed = try? Data(contentsOf: url),
                  let payload = Self.decompressAndDecodeLibraryIndex(compressed) else {
                return
            }
            await MainActor.run { [weak self] in
                guard let self, self.libraryTracks.isEmpty else { return }
                self.libraryTracks = payload.tracks
                self.libraryRevision = payload.revision
            }
        }
    }

    private func applyCompressedLibraryIndex(_ compressedData: Data, saveToDisk: Bool) {
        isLoadingLibraryIndex = false
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let payload = Self.decompressAndDecodeLibraryIndex(compressedData) else { return }
            if saveToDisk, let url = Self.libraryIndexCacheURL {
                try? compressedData.write(to: url, options: .atomicWrite)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.libraryTracks = payload.tracks
                self.libraryRevision = payload.revision
                self.isLoadingLibraryIndex = false
            }
        }
    }

    func requestThumbnailIfNeeded(for trackID: String) {
        guard showLibraryArtwork, !trackID.isEmpty else { return }
        if thumbnailImages[trackID] != nil || inFlightThumbnailIDs.contains(trackID) {
            return
        }
        inFlightThumbnailIDs.insert(trackID)

        Task.detached(priority: .utility) { [weak self] in
            var cachedData: Data? = nil
            if let fileURL = Self.thumbnailFileURL(for: trackID),
               FileManager.default.fileExists(atPath: fileURL.path) {
                cachedData = try? Data(contentsOf: fileURL)
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                if let cachedData, self.showLibraryArtwork, let img = UIImage(data: cachedData) {
                    self.recordThumbnailInMemory(img, trackID: trackID)
                    self.inFlightThumbnailIDs.remove(trackID)
                    return
                }
                guard self.showLibraryArtwork, self.isReachable else {
                    self.inFlightThumbnailIDs.remove(trackID)
                    return
                }
                let cmd = WatchCommandPayload(
                    action: WatchCommandPayload.Action.requestArtworkThumbnail.rawValue,
                    stringArg: trackID
                )
                self.sendCommand(cmd, silentIfUnreachable: true) { [weak self] in
                    self?.inFlightThumbnailIDs.remove(trackID)
                }
            }
        }
    }

    private func storeThumbnail(_ image: UIImage, rawData: Data, trackID: String) {
        inFlightThumbnailIDs.remove(trackID)
        guard showLibraryArtwork else { return }
        recordThumbnailInMemory(image, trackID: trackID)

        let maxFiles = Self.maxCachedThumbnails
        Task.detached(priority: .utility) {
            guard let dir = Self.thumbnailDirectoryURL,
                  let fileURL = Self.thumbnailFileURL(for: trackID) else {
                return
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? rawData.write(to: fileURL, options: .atomicWrite)
            Self.pruneThumbnailDiskCacheIfNeeded(in: dir, maxFiles: maxFiles)
        }
    }

    private func recordThumbnailInMemory(_ image: UIImage, trackID: String) {
        thumbnailImages[trackID] = image
        thumbnailOrder.removeAll(where: { $0 == trackID })
        thumbnailOrder.append(trackID)
        while thumbnailOrder.count > Self.maxCachedThumbnails {
            let evicted = thumbnailOrder.removeFirst()
            thumbnailImages.removeValue(forKey: evicted)
        }
    }

    func clearThumbnailCache() {
        thumbnailImages.removeAll()
        thumbnailOrder.removeAll()
        inFlightThumbnailIDs.removeAll()
        Task.detached(priority: .utility) {
            if let dir = Self.thumbnailDirectoryURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private nonisolated static func pruneThumbnailDiskCacheIfNeeded(in dir: URL, maxFiles: Int) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ), urls.count > maxFiles else {
            return
        }
        let sorted = urls.sorted { lhs, rhs in
            let d1 = (try? lhs.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            let d2 = (try? rhs.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return d1 < d2
        }
        let excess = urls.count - maxFiles
        for url in sorted.prefix(excess) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Helpers

    nonisolated static func colorFromHex(_ hexString: String) -> Color? {
        let hex = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&int) else { return nil }
        let r, g, b, a: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255.0
            g = Double((int >> 16) & 0xFF) / 255.0
            b = Double((int >> 8) & 0xFF) / 255.0
            a = Double(int & 0xFF) / 255.0
        default:
            return nil
        }
        return Color(red: r, green: g, blue: b, opacity: a)
    }
}

// MARK: - WCSessionDelegate

extension WatchSessionClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        let installed = session.isCompanionAppInstalled
        let ctxState = session.receivedApplicationContext[WatchBridgeKeys.stateData] as? Data
        let ctxArt = session.receivedApplicationContext[WatchBridgeKeys.artworkData] as? Data
        let ctxArtID = session.receivedApplicationContext[WatchBridgeKeys.artworkTrackID] as? String

        Task { @MainActor in
            self.isReachable = reachable
            self.isCompanionAppInstalled = installed
            self.processPacket(
                stateData: ctxState,
                artworkData: ctxArt,
                artworkTrackID: ctxArtID,
                catalogData: nil,
                collectionTracksData: nil,
                statusError: nil
            )
            if activationState == .activated && reachable {
                self.refreshAll()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if reachable {
                self.refreshAll()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let stateData = applicationContext[WatchBridgeKeys.stateData] as? Data
        let artData = applicationContext[WatchBridgeKeys.artworkData] as? Data
        let artID = applicationContext[WatchBridgeKeys.artworkTrackID] as? String

        Task { @MainActor in
            self.processPacket(
                stateData: stateData,
                artworkData: artData,
                artworkTrackID: artID,
                catalogData: nil,
                collectionTracksData: nil,
                statusError: nil
            )
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let stateData = message[WatchBridgeKeys.stateData] as? Data
        let artData = message[WatchBridgeKeys.artworkData] as? Data
        let artID = message[WatchBridgeKeys.artworkTrackID] as? String
        let catData = message[WatchBridgeKeys.catalogData] as? Data
        let colData = message[WatchBridgeKeys.collectionTracksData] as? Data
        let libCompressed = message[WatchBridgeKeys.libraryIndexCompressed] as? Data
        let thumbData = message[WatchBridgeKeys.thumbnailData] as? Data
        let thumbTrackID = message[WatchBridgeKeys.thumbnailTrackID] as? String

        Task { @MainActor in
            self.processPacket(
                stateData: stateData,
                artworkData: artData,
                artworkTrackID: artID,
                catalogData: catData,
                collectionTracksData: colData,
                libraryIndexCompressed: libCompressed,
                thumbnailData: thumbData,
                thumbnailTrackID: thumbTrackID,
                statusError: nil
            )
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        let kind = file.metadata?["kind"] as? String
        guard kind == nil || kind == WatchBridgeKeys.libraryFileKind else { return }
        // Read file contents synchronously before returning from delegate, as WatchConnectivity deletes temporary files immediately.
        guard let compressedData = try? Data(contentsOf: file.fileURL) else { return }
        Task { @MainActor in
            self.applyCompressedLibraryIndex(compressedData, saveToDisk: true)
        }
    }
}
