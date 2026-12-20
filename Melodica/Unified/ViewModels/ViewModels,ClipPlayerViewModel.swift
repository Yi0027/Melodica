// ViewModels,ClipPlayerViewModel.swift
// Manages AVPlayer music video playback, clip queue navigation, LRC/SRT/VTT/embedded subtitles, and dual audio synchronization.

import AVFoundation
import Combine
import Foundation

#if os(iOS)
import AVFAudio
#endif

/// ViewModel coordinating music video playback, subtitle overlays, and optional AudioPlayerService DSP audio sync.
@MainActor
final class ClipPlayerViewModel: ObservableObject {

    // MARK: - Published State

    @Published var clips: [Track] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    var isScrubbing: Bool = false

    @Published var videoVolume: Float = 1.0
    @Published var isMuted: Bool = false
    @Published var audioSource: ClipAudioSource
    @Published var audioOffset: TimeInterval = 0
    @Published var repeatOne: Bool
    @Published var videoFillMode: Bool = false

    @Published var availableSubtitles: [ClipSubtitleSelection] = [.off]
    @Published var activeSubtitle: ClipSubtitleSelection = .off
    @Published var currentPrimarySubtitle: String? = nil
    @Published var currentSecondarySubtitle: String? = nil
    @Published var errorMessage: String? = nil

    let player = AVPlayer()

    var currentTrack: Track? {
        clips.indices.contains(currentIndex) ? clips[currentIndex] : nil
    }

    var canGoPrevious: Bool {
        currentIndex > 0 || currentTime > 3.0
    }

    var canGoNext: Bool {
        currentIndex + 1 < clips.count
    }

    var effectiveVolume: Float {
        get {
            switch audioSource {
            case .videoFile: return isMuted ? 0 : videoVolume
            case .originalTrack: return isMuted ? 0 : playerVM.volume
            }
        }
        set {
            let clamped = min(max(newValue, 0), 1)
            if clamped > 0 && isMuted {
                isMuted = false
            }
            switch audioSource {
            case .videoFile:
                guard abs(videoVolume - clamped) >= 0.002 else { return }
                videoVolume = clamped
                player.volume = clamped
                player.isMuted = isMuted
            case .originalTrack:
                guard abs(playerVM.volume - clamped) >= 0.002 else { return }
                savedPreMuteMainVolume = clamped
                playerVM.volume = clamped
            }
        }
    }

    // MARK: - Private Dependencies & Observers

    private let playerVM: PlayerViewModel
    private let clipManager = ClipManager.shared
    private let settings = SettingsManager.shared

    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var timeObserverToken: Any?
    nonisolated(unsafe) private var endObserverToken: (any NSObjectProtocol)?
    nonisolated(unsafe) private var itemStatusObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var playerRateObservation: NSKeyValueObservation?

    private var loadGeneration = 0
    private var activeSecurityScopedVideoURL: URL?
    private var isCleanedUp = false

    // Audio engine synchronization & coalesced video seeking
    private var isSyncingAudioEngine = false
    private var audioEngineEventGraceUntil: Date = .distantPast
    private var lastDriftCorrectionTime: Date = .distantPast
    private var isAudioPausedForBounds = false
    private var didReachAudioEndForCurrentTrack = false
    private var didDriveMainPlayer = false
    private var savedPreMuteMainVolume: Float? = nil
    private var isVideoSeekInFlight = false
    private var pendingVideoSeek: (time: TimeInterval, precise: Bool)? = nil

    // Subtitle data for current clip
    private var lrcLines: [LyricsLine] = []
    private var lrcGroups: [LyricsGroup] = []
    private var sidecarSubtitleLines: [LyricsLine] = []
    private var legibleGroup: AVMediaSelectionGroup? = nil
    private var legibleOptions: [AVMediaSelectionOption] = []

    // MARK: - Init & Deinit

    init(playerVM: PlayerViewModel) {
        self.playerVM = playerVM
        self.audioSource = clipManager.globalAudioSource
        self.repeatOne = clipManager.globalRepeatOne

        player.actionAtItemEnd = .pause
        setupPlayerObservers()
        setupExternalAudioObservers()
    }

    deinit {
        if let token = endObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
        itemStatusObservation?.invalidate()
        playerRateObservation?.invalidate()
    }

    // MARK: - Queue & Clip Loading

    func load(clips: [Track], startTrack: Track) {
        isCleanedUp = false
        let validClips = clips.filter { $0.hasVideo }
        self.clips = validClips.isEmpty && startTrack.hasVideo ? [startTrack] : validClips

        if let idx = self.clips.firstIndex(where: { $0.id == startTrack.id }) {
            currentIndex = idx
        } else if let idx = self.clips.firstIndex(where: { $0.url.path == startTrack.url.path }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }

        loadCurrentClip(autoplay: true)
    }

    func selectClip(at index: Int) {
        guard clips.indices.contains(index), index != currentIndex else { return }
        currentIndex = index
        loadCurrentClip(autoplay: true)
    }

    // MARK: - Transport Controls

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard currentTrack != nil else { return }
        if duration > 0 && currentTime >= duration - 0.15 {
            seek(to: 0)
        }

        configureIOSAudioSessionIfNeeded()
        isPlaying = true

        switch audioSource {
        case .videoFile:
            pauseMainAudioIfPlaying()
            #if os(macOS)
            playerVM.service.releaseExclusiveAccessImmediately()
            #endif
            player.isMuted = isMuted
            player.volume = videoVolume
            player.play()
        case .originalTrack:
            player.isMuted = true
            syncOriginalAudioEngine(at: currentTime, shouldPlay: true)
            player.play()
        }
    }

    func pause() {
        isPlaying = false
        player.pause()
        if audioSource == .originalTrack {
            pauseMainAudioIfPlaying()
        }
    }

    func nextClip() {
        guard canGoNext else { return }
        currentIndex += 1
        loadCurrentClip(autoplay: true)
    }

    func previousClip() {
        if currentTime > 3.0 {
            seek(to: 0)
            if !isPlaying {
                play()
            }
            return
        }
        guard currentIndex > 0 else {
            seek(to: 0)
            return
        }
        currentIndex -= 1
        loadCurrentClip(autoplay: true)
    }

    func seek(to targetTime: TimeInterval) {
        let maxDur = max(duration, 0)
        let clamped = maxDur > 0 ? min(max(targetTime, 0), maxDur) : max(targetTime, 0)

        currentTime = clamped
        didReachAudioEndForCurrentTrack = false
        audioEngineEventGraceUntil = Date().addingTimeInterval(0.65)
        lastDriftCorrectionTime = Date()

        performVideoSeek(to: clamped, precise: true)

        if audioSource == .originalTrack {
            syncOriginalAudioEngine(at: clamped, shouldPlay: isPlaying)
        }
        updateActiveSubtitle(at: clamped)
    }

    private func performVideoSeek(to time: TimeInterval, precise: Bool) {
        guard let item = player.currentItem else { return }

        guard item.status == .readyToPlay else {
            pendingVideoSeek = (max(0, time), precise)
            return
        }

        let itemDur = item.duration.seconds
        let validDur = (itemDur.isFinite && itemDur > 0) ? itemDur : duration
        let upperLimit = validDur > 0.1 ? max(0, validDur - 0.05) : 0
        let clamped = upperLimit > 0 ? min(max(time, 0), upperLimit) : max(time, 0)

        if isVideoSeekInFlight {
            pendingVideoSeek = (clamped, precise)
            return
        }

        isVideoSeekInFlight = true
        let seekGen = loadGeneration
        let tol: CMTime = precise ? .zero : CMTime(seconds: 0.05, preferredTimescale: 600)
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)

        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleVideoSeekCompleted(expectedGeneration: seekGen)
            }
        }
    }

    private func handleVideoSeekCompleted(expectedGeneration: Int) {
        guard expectedGeneration == loadGeneration else { return }
        isVideoSeekInFlight = false
        guard !isCleanedUp else {
            pendingVideoSeek = nil
            return
        }
        if let next = pendingVideoSeek {
            pendingVideoSeek = nil
            performVideoSeek(to: next.time, precise: next.precise)
        }
    }

    func toggleRepeatOne() {
        repeatOne.toggle()
        clipManager.globalRepeatOne = repeatOne
    }

    func toggleVideoFillMode() {
        videoFillMode.toggle()
    }

    func toggleMute() {
        isMuted.toggle()
        switch audioSource {
        case .videoFile:
            player.isMuted = isMuted
        case .originalTrack:
            if isMuted {
                savedPreMuteMainVolume = playerVM.volume
                playerVM.volume = 0
            } else {
                if let restored = savedPreMuteMainVolume {
                    playerVM.volume = restored
                    savedPreMuteMainVolume = nil
                }
            }
        }
    }

    // MARK: - Audio Source & Sync Offset

    func setAudioSource(_ newSource: ClipAudioSource) {
        guard audioSource != newSource else { return }

        // Restore main player volume if muted while in originalTrack mode
        if audioSource == .originalTrack, isMuted, let restored = savedPreMuteMainVolume {
            playerVM.volume = restored
            savedPreMuteMainVolume = nil
        }

        audioSource = newSource
        clipManager.globalAudioSource = newSource
        didReachAudioEndForCurrentTrack = false
        isAudioPausedForBounds = false

        switch newSource {
        case .videoFile:
            pauseMainAudioIfPlaying()
            #if os(macOS)
            playerVM.service.releaseExclusiveAccessImmediately()
            #endif
            configureIOSAudioSessionIfNeeded()
            player.isMuted = isMuted
            player.volume = videoVolume
        case .originalTrack:
            if isMuted {
                savedPreMuteMainVolume = playerVM.volume
                playerVM.volume = 0
            }
            player.isMuted = true
            syncOriginalAudioEngine(at: currentTime, shouldPlay: isPlaying)
        }
    }

    func adjustAudioOffset(by delta: TimeInterval) {
        setAudioOffset(audioOffset + delta)
    }

    func setAudioOffset(_ newOffset: TimeInterval) {
        guard let track = currentTrack else { return }
        clipManager.setAudioOffset(newOffset, for: track)
        audioOffset = clipManager.audioOffset(for: track)
        didReachAudioEndForCurrentTrack = false

        if audioSource == .originalTrack {
            syncOriginalAudioEngine(at: currentTime, shouldPlay: isPlaying)
        }
        updateActiveSubtitle(at: currentTime)
    }

    func resetAudioOffset() {
        setAudioOffset(0)
    }

    // MARK: - Subtitles

    func selectSubtitle(_ selection: ClipSubtitleSelection) {
        activeSubtitle = selection

        if let kind = selection.kind {
            clipManager.globalSubtitlesEnabled = true
            clipManager.globalPreferredSubtitleKind = kind
        } else {
            clipManager.globalSubtitlesEnabled = false
        }

        applySubtitleSelectionToPlayerItem(selection)
        updateActiveSubtitle(at: currentTime)
    }

    func toggleSubtitles() {
        if activeSubtitle != .off {
            selectSubtitle(.off)
        } else {
            let preferred = resolvePreferredSubtitle(from: availableSubtitles, subtitlesEnabled: true)
            selectSubtitle(preferred)
        }
    }

    // MARK: - Cleanup & Teardown

    func stopAndCleanup() {
        guard !isCleanedUp else { return }
        isCleanedUp = true
        loadGeneration += 1
        isVideoSeekInFlight = false
        pendingVideoSeek = nil

        isPlaying = false
        player.pause()
        player.replaceCurrentItem(with: nil)

        if let restored = savedPreMuteMainVolume {
            playerVM.volume = restored
            savedPreMuteMainVolume = nil
        }

        if audioSource == .originalTrack || didDriveMainPlayer {
            pauseMainAudioIfPlaying()
        }

        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let token = endObserverToken {
            NotificationCenter.default.removeObserver(token)
            endObserverToken = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        playerRateObservation?.invalidate()
        playerRateObservation = nil

        releaseSecurityScope()
    }

    // MARK: - Private Clip Loading

    private func loadCurrentClip(autoplay: Bool) {
        guard let track = currentTrack, let videoURL = track.videoURL else {
            errorMessage = NSLocalizedString("clip_load_error", comment: "Unable to play video file")
            return
        }

        loadGeneration += 1
        let gen = loadGeneration

        errorMessage = nil
        currentTime = 0
        duration = track.duration
        currentPrimarySubtitle = nil
        currentSecondarySubtitle = nil
        lrcLines = []
        lrcGroups = []
        sidecarSubtitleLines = []
        legibleGroup = nil
        legibleOptions = []
        availableSubtitles = [.off]
        activeSubtitle = .off
        didReachAudioEndForCurrentTrack = false
        isAudioPausedForBounds = false
        isVideoSeekInFlight = false
        pendingVideoSeek = nil

        audioOffset = clipManager.audioOffset(for: track)

        // Stop active item cleanly before releasing old security scope
        player.pause()
        if let token = endObserverToken {
            NotificationCenter.default.removeObserver(token)
            endObserverToken = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil

        releaseSecurityScope()
        if SecurityScopeManager.shared.startAccessing(videoURL) {
            activeSecurityScopedVideoURL = videoURL
        }

        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            errorMessage = NSLocalizedString("clip_load_error", comment: "Unable to play video file")
            isPlaying = false
            return
        }

        let readableVideoURL = MediaFormatDetector.preferredReadableURL(for: videoURL)
        let asset = AVURLAsset(url: readableVideoURL)
        let item = AVPlayerItem(asset: asset)

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            let sec = observedItem.duration.seconds
            let errText = observedItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == gen else { return }
                switch status {
                case .readyToPlay:
                    if sec.isFinite && sec > 0 {
                        self.duration = sec
                    }
                    if let pending = self.pendingVideoSeek {
                        self.pendingVideoSeek = nil
                        self.performVideoSeek(to: pending.time, precise: pending.precise)
                    }
                case .failed:
                    self.errorMessage = errText ?? NSLocalizedString("clip_load_error", comment: "Unable to play video file")
                    self.isPlaying = false
                default:
                    break
                }
            }
        }

        endObserverToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleItemDidEnd()
            }
        }

        player.replaceCurrentItem(with: item)

        // Pre-apply audio configuration immediately
        if audioSource == .videoFile {
            pauseMainAudioIfPlaying()
            #if os(macOS)
            if autoplay {
                playerVM.service.releaseExclusiveAccessImmediately()
            }
            #endif
            configureIOSAudioSessionIfNeeded()
            player.isMuted = isMuted
            player.volume = videoVolume
        } else {
            player.isMuted = true
            syncOriginalAudioEngine(at: 0, shouldPlay: autoplay)
        }

        if autoplay {
            isPlaying = true
            player.play()
        } else {
            isPlaying = false
        }

        // Load duration, legible embedded subtitles, LRC, and SRT/VTT sidecars asynchronously
        let trackURL = track.url
        let trackLyricsURL = track.lyricsURL
        Task { [weak self] in
            let parsedSidecars = await Task.detached(priority: .userInitiated) { () -> (lrc: [LyricsLine], sidecar: [LyricsLine]) in
                let lrcURL = trackLyricsURL ?? LyricsParser.findLyrics(for: trackURL)
                let lrc = lrcURL.map { LyricsParser.parseLinesOnly($0) } ?? []
                let subURL = LyricsParser.findVideoSubtitles(for: videoURL)
                let sidecar = subURL.map { LyricsParser.parseSubtitleFile($0) } ?? []
                return (lrc, sidecar)
            }.value

            let assetDuration = try? await asset.load(.duration)
            let loadedLegibleGroup = try? await asset.loadMediaSelectionGroup(for: .legible)

            guard let self, self.loadGeneration == gen, !self.isCleanedUp else { return }

            if let dur = assetDuration?.seconds, dur.isFinite && dur > 0 {
                self.duration = dur
            }

            self.lrcLines = parsedSidecars.lrc
            self.lrcGroups = parsedSidecars.lrc.isEmpty
                ? []
                : LyricsLogicEngine.buildGroups(from: parsedSidecars.lrc, settings: self.settings).groups
            self.sidecarSubtitleLines = parsedSidecars.sidecar
            self.legibleGroup = loadedLegibleGroup
            self.legibleOptions = loadedLegibleGroup?.options ?? []

            var options: [ClipSubtitleSelection] = [.off]
            if !self.lrcGroups.isEmpty {
                options.append(.trackLRC)
            }
            if !self.sidecarSubtitleLines.isEmpty {
                options.append(.videoSidecar)
            }
            for (idx, opt) in self.legibleOptions.enumerated() {
                let title = opt.displayName.isEmpty
                    ? "\(NSLocalizedString("clip_subtitles_embedded", comment: "Embedded")) \(idx + 1)"
                    : opt.displayName
                options.append(.embedded(index: idx, title: title))
            }

            self.availableSubtitles = options
            let initial = self.resolvePreferredSubtitle(
                from: options,
                subtitlesEnabled: self.clipManager.globalSubtitlesEnabled
            )
            self.activeSubtitle = initial
            self.applySubtitleSelectionToPlayerItem(initial)
            self.updateActiveSubtitle(at: self.currentTime)
        }
    }

    private func releaseSecurityScope() {
        if let scoped = activeSecurityScopedVideoURL {
            SecurityScopeManager.shared.stopAccessing(scoped)
            activeSecurityScopedVideoURL = nil
        }
    }

    // MARK: - Observers & End Handling

    private func setupPlayerObservers() {
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.08, preferredTimescale: 600),
            queue: .main
        ) { [weak self] cmTime in
            let seconds = cmTime.seconds
            Task { @MainActor [weak self] in
                self?.handlePeriodicTimeUpdate(seconds)
            }
        }

        playerRateObservation = player.observe(\.rate, options: [.new]) { [weak self] observedPlayer, _ in
            let rate = observedPlayer.rate
            Task { @MainActor [weak self] in
                guard let self, !self.isCleanedUp else { return }
                if rate == 0 && self.isPlaying && self.player.currentItem != nil {
                    // Distinguish natural buffer stall vs external pause (e.g., system interruption or audio route change)
                    if self.player.timeControlStatus == .paused {
                        let dur = self.duration
                        if dur <= 0 || self.currentTime < dur - 0.2 {
                            self.isPlaying = false
                            if self.audioSource == .originalTrack {
                                self.pauseMainAudioIfPlaying()
                            }
                        }
                    }
                }
            }
        }
    }

    private func setupExternalAudioObservers() {
        playerVM.$isPlaying
            .sink { [weak self] mainPlaying in
                guard let self, !self.isCleanedUp, !self.isSyncingAudioEngine else { return }
                guard Date() >= self.audioEngineEventGraceUntil else { return }

                switch self.audioSource {
                case .videoFile:
                    // Avoid overlapping audio if user resumes playback from main window or Mini Player
                    if mainPlaying && self.isPlaying {
                        self.pause()
                    }
                case .originalTrack:
                    if !mainPlaying && self.isPlaying && !self.isAudioPausedForBounds && !self.didReachAudioEndForCurrentTrack {
                        self.isPlaying = false
                        self.player.pause()
                    }
                }
            }
            .store(in: &cancellables)

        playerVM.$currentTrack
            .sink { [weak self] newTrack in
                guard let self, !self.isCleanedUp, !self.isSyncingAudioEngine else { return }
                guard Date() >= self.audioEngineEventGraceUntil else { return }

                if self.audioSource == .originalTrack,
                   let activeTrack = self.currentTrack,
                   self.playerVM.isPlaying,
                   newTrack?.id != activeTrack.id {
                    self.isPlaying = false
                    self.player.pause()
                }
            }
            .store(in: &cancellables)
    }

    private func handlePeriodicTimeUpdate(_ seconds: TimeInterval) {
        guard !isCleanedUp, seconds.isFinite else { return }
        if !isScrubbing {
            let next = max(0, seconds)
            if abs(next - currentTime) >= 0.04 {
                currentTime = next
            }
        }
        updateActiveSubtitle(at: currentTime)

        if audioSource == .originalTrack && isPlaying && !isScrubbing {
            enforceDriftSync(videoTime: currentTime)
        }
    }

    private func handleItemDidEnd() {
        guard !isCleanedUp else { return }
        if repeatOne {
            seek(to: 0)
            play()
        } else if canGoNext {
            currentIndex += 1
            loadCurrentClip(autoplay: true)
        } else {
            isPlaying = false
            if audioSource == .originalTrack {
                pauseMainAudioIfPlaying()
            }
        }
    }

    // MARK: - Dual Audio Synchronization

    private func configureIOSAudioSessionIfNeeded() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.allowBluetoothA2DP])
        try? session.setActive(true)
        #endif
    }

    private func pauseMainAudioIfPlaying() {
        performAudioEngineSync {
            if playerVM.isPlaying {
                playerVM.pauseFromRemote()
            } else {
                playerVM.service.pause()
            }
        }
    }

    private func syncOriginalAudioEngine(at videoTime: TimeInterval, shouldPlay: Bool) {
        guard let track = currentTrack else { return }
        let targetAudioTime = videoTime + audioOffset
        let maxAudioTime = track.duration > 0 ? track.duration : TimeInterval.greatestFiniteMagnitude

        if targetAudioTime < 0 || targetAudioTime >= maxAudioTime - 0.05 {
            isAudioPausedForBounds = true
            if targetAudioTime >= maxAudioTime - 0.05 {
                didReachAudioEndForCurrentTrack = true
            }
            pauseMainAudioIfPlaying()
            return
        }

        isAudioPausedForBounds = false
        didReachAudioEndForCurrentTrack = false

        performAudioEngineSync {
            if playerVM.currentTrack?.id != track.id {
                didDriveMainPlayer = true
                playerVM.service.clearPreload()
                if shouldPlay {
                    playerVM.play(track, at: targetAudioTime, afterFinish: {})
                } else {
                    playerVM.playPaused(track, at: targetAudioTime)
                }
            } else {
                didDriveMainPlayer = true
                playerVM.service.seek(to: targetAudioTime)
                if shouldPlay && !playerVM.isPlaying {
                    playerVM.service.resume()
                    playerVM.isPlaying = true
                } else if !shouldPlay && playerVM.isPlaying {
                    playerVM.pauseFromRemote()
                }
            }
        }
    }

    private func enforceDriftSync(videoTime: TimeInterval) {
        guard let track = currentTrack else { return }
        let expectedAudioTime = videoTime + audioOffset
        let maxAudioTime = track.duration > 0 ? track.duration : TimeInterval.greatestFiniteMagnitude

        if expectedAudioTime < 0 {
            if !isAudioPausedForBounds {
                isAudioPausedForBounds = true
                pauseMainAudioIfPlaying()
            }
            return
        }

        if expectedAudioTime >= maxAudioTime - 0.05 {
            if !isAudioPausedForBounds {
                isAudioPausedForBounds = true
                didReachAudioEndForCurrentTrack = true
                pauseMainAudioIfPlaying()
            }
            return
        }

        guard !didReachAudioEndForCurrentTrack else { return }
        isAudioPausedForBounds = false

        if playerVM.currentTrack?.id != track.id || !playerVM.isPlaying {
            syncOriginalAudioEngine(at: videoTime, shouldPlay: true)
            return
        }

        guard player.currentItem?.status == .readyToPlay,
              !isVideoSeekInFlight,
              Date() >= audioEngineEventGraceUntil,
              Date().timeIntervalSince(lastDriftCorrectionTime) > 2.0 else {
            return
        }

        let itemDur = player.currentItem?.duration.seconds ?? 0
        let videoDur = (itemDur.isFinite && itemDur > 0) ? itemDur : duration
        let actualAudioTime = playerVM.service.currentTime
        let drift = abs(actualAudioTime - expectedAudioTime)
        if drift > 0.35 {
            let correctedVideoTime = max(0, actualAudioTime - audioOffset)
            if videoDur <= 0 || correctedVideoTime < max(0, videoDur - 0.15) {
                lastDriftCorrectionTime = Date()
                performVideoSeek(to: correctedVideoTime, precise: false)
            }
        }
    }

    private func performAudioEngineSync(_ work: () -> Void) {
        isSyncingAudioEngine = true
        audioEngineEventGraceUntil = Date().addingTimeInterval(0.65)
        work()
        isSyncingAudioEngine = false
    }

    // MARK: - Subtitles Resolution

    private func resolvePreferredSubtitle(
        from options: [ClipSubtitleSelection],
        subtitlesEnabled: Bool
    ) -> ClipSubtitleSelection {
        guard subtitlesEnabled else { return .off }

        let preferredKind = clipManager.globalPreferredSubtitleKind
        if let exact = options.first(where: { $0.kind == preferredKind }) {
            return exact
        }
        return options.first(where: { $0 != .off }) ?? .off
    }

    private func applySubtitleSelectionToPlayerItem(_ selection: ClipSubtitleSelection) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if case .embedded(let idx, _) = selection, legibleOptions.indices.contains(idx) {
            item.select(legibleOptions[idx], in: group)
        } else {
            item.select(nil, in: group)
        }
    }

    private func updateActiveSubtitle(at videoTime: TimeInterval) {
        switch activeSubtitle {
        case .off, .embedded:
            if currentPrimarySubtitle != nil { currentPrimarySubtitle = nil }
            if currentSecondarySubtitle != nil { currentSecondarySubtitle = nil }

        case .trackLRC:
            let lrcTime = max(0, videoTime + audioOffset)
            let (primary, secondary) = resolveLRCSubtitle(at: lrcTime)
            if currentPrimarySubtitle != primary { currentPrimarySubtitle = primary }
            if currentSecondarySubtitle != secondary { currentSecondarySubtitle = secondary }

        case .videoSidecar:
            let (primary, secondary) = resolveSidecarSubtitle(at: videoTime)
            if currentPrimarySubtitle != primary { currentPrimarySubtitle = primary }
            if currentSecondarySubtitle != secondary { currentSecondarySubtitle = secondary }
        }
    }

    private func resolveLRCSubtitle(at time: TimeInterval) -> (String?, String?) {
        guard !lrcGroups.isEmpty else { return (nil, nil) }

        var lo = 0
        var hi = lrcGroups.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lrcGroups[mid].time <= time {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        let idx = lo - 1
        guard idx >= 0 else { return (nil, nil) }

        let group = lrcGroups[idx]
        if let pauseUntil = group.pauseUntil, time < pauseUntil {
            let hasLyrics = group.lines.contains {
                $0.tag != "inst" && $0.tag != "note" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !hasLyrics {
                return (nil, nil)
            }
        }

        let visible = LyricsLogicEngine.getVisibleLines(from: group, limit: 4, settings: settings)
            .filter {
                $0.tag != "inst" && $0.tag != "note" &&
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }

        guard let first = visible.first else { return (nil, nil) }

        // Hide caption after explicit endTime if provided (e.g. last line with word timings)
        let explicitEnds = visible.compactMap { line -> TimeInterval? in
            line.words.compactMap(\.endTime).max() ?? line.endTime
        }
        if let maxEnd = explicitEnds.max(), time > maxEnd {
            return (nil, nil)
        }

        let secondary = visible.count > 1 ? visible[1].text : nil
        return (first.text, secondary)
    }

    private func resolveSidecarSubtitle(at time: TimeInterval) -> (String?, String?) {
        guard !sidecarSubtitleLines.isEmpty else { return (nil, nil) }

        // Pick the last cue spanning `time`
        guard let match = sidecarSubtitleLines.last(where: { line in
            line.time <= time && (line.endTime ?? .infinity) >= time
        }) else {
            return (nil, nil)
        }

        let lines = match.text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let primary = lines.first else { return (nil, nil) }
        let secondary = lines.count > 1 ? lines.dropFirst().joined(separator: "\n") : nil
        return (primary, secondary)
    }
}
