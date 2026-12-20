// Views,IOSNowPlayingView.swift
// Full-screen Now Playing modal for iOS with interactive artwork, visualizations, lyrics, and playback controls.

#if os(iOS)
import SwiftUI
import UIKit

/// Full-screen iOS player view featuring dynamic artwork background, waveform scrubber, transport controls, and audio/queue sheets.
struct IOSNowPlayingView: View {
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    var onDismiss: () -> Void
    var onInteractiveDismissComplete: (() -> Void)? = nil
    var onGoToAlbum: ((String, UUID?) -> Void)? = nil
    var onGoToArtist: ((String) -> Void)? = nil
    var onGoToGenre: ((String) -> Void)? = nil

    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var scanCoordinator = IOSBitrateScanCoordinator.shared
    @ObservedObject private var eqManager = EqualizerManager.shared
    @ObservedObject private var effectsManager = AudioEffectsManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var volumeState: PlaybackVolume

    init(
        playerVM: PlayerViewModel,
        libraryVM: LibraryViewModel,
        onDismiss: @escaping () -> Void,
        onInteractiveDismissComplete: (() -> Void)? = nil,
        onGoToAlbum: ((String, UUID?) -> Void)? = nil,
        onGoToArtist: ((String) -> Void)? = nil,
        onGoToGenre: ((String) -> Void)? = nil
    ) {
        self.playerVM = playerVM
        self.libraryVM = libraryVM
        self.onDismiss = onDismiss
        self.onInteractiveDismissComplete = onInteractiveDismissComplete
        self.onGoToAlbum = onGoToAlbum
        self.onGoToArtist = onGoToArtist
        self.onGoToGenre = onGoToGenre
        self._volumeState = ObservedObject(wrappedValue: playerVM.volumeState)
    }

    @State private var showLyrics: Bool = false
    @State private var showAudioSheet: Bool = false
    @State private var showVisualizerSheet: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var showExtraMenuSheet: Bool = false
    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var previousNonZeroVolume: Float = 0.5

    // Drag down to dismiss gesture state
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging: Bool = false
    @State private var isVerticalDismissDrag: Bool? = nil
    @State private var isCompletingDismiss: Bool = false

    var body: some View {
        GeometryReader { geometry in
            let winInsets: UIEdgeInsets = {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
                return window?.safeAreaInsets ?? .zero
            }()
            let safeTop = max(geometry.safeAreaInsets.top, winInsets.top)
            let safeBottom = max(geometry.safeAreaInsets.bottom, winInsets.bottom)
            let availableHeight = geometry.size.height - safeTop - safeBottom
            let cornerRadius: CGFloat = dragOffset > 1 ? min(40, 12 + (dragOffset / 200) * 28) : 0
            let dragProgress = min(1.0, max(0.0, dragOffset / max(1.0, geometry.size.height * 0.65)))

            ZStack {
                Color.black
                    .opacity(0.42 * (1.0 - dragProgress))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                ZStack {
                    // Background dynamic blur & dominant color gradient
                    IOSDynamicArtworkBackground(
                        artURL: playerVM.currentTrack?.albumArtURL,
                        trackURL: playerVM.currentTrack?.url
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showLyrics {
                        if let track = playerVM.currentTrack {
                            IOSLyricsView(
                                track: track,
                                playerVM: playerVM,
                                onDismiss: {
                                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                        showLyrics = false
                                    }
                                }
                            )
                            .padding(.top, safeTop)
                            .padding(.bottom, safeBottom)
                            .transition(.opacity)
                        }
                    } else {
                        let artworkSize = max(
                            120,
                            min(
                                geometry.size.width - 64,
                                availableHeight * (visEngine.mode == .spectrum ? 0.39 : 0.44)
                            )
                        )

                        // Main Content
                        VStack(spacing: 0) {
                            // Top Drag Indicator + Dismiss tap target
                            topBarSection
                                .frame(height: 44)
                                .padding(.top, 4)

                            Spacer(minLength: 8)

                            // Main Artwork + Spectrum (above artwork) + Info Layout
                            VStack(spacing: 22) {
                                VStack(spacing: 10) {
                                    if visEngine.mode == .spectrum {
                                        ZStack(alignment: .bottom) {
                                            Color.clear.frame(height: 38)
                                            IOSSpectrumView()
                                        }
                                        .frame(width: artworkSize, height: 38)
                                        .allowsHitTesting(false)
                                        .transition(.opacity)
                                    }

                                    artworkSection(artworkSize: artworkSize)
                                }

                                // Title, Artist & Actions row
                                titleAndActionsSection
                            }
                            .padding(.horizontal, 28)

                            Spacer(minLength: 16)

                            // Waveform Timeline Scrubber
                            IOSWaveformTimelineView(playerVM: playerVM)
                                .frame(height: 52)
                                .padding(.horizontal, 28)

                            Spacer(minLength: 12)

                            // Playback Controls (Shuffle, Prev, Play/Pause, Next, Repeat)
                            playbackControlsSection
                                .padding(.horizontal, 28)

                            Spacer(minLength: 16)

                            // Volume Slider
                            volumeSliderSection
                                .padding(.horizontal, 32)

                            Spacer(minLength: 16)

                            // Bottom Action Row (Lyrics, Audio/Visualizer Sheet, Queue)
                            bottomActionRow
                                .padding(.horizontal, 36)
                                .padding(.bottom, safeBottom > 0 ? safeBottom : 16)
                        }
                        .padding(.top, safeTop)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .transition(.opacity)
                        .gesture(
                            DragGesture(minimumDistance: 6, coordinateSpace: .global)
                                .onChanged { value in
                                    guard !isCompletingDismiss else { return }
                                    let dx = abs(value.translation.width)
                                    let dy = value.translation.height
                                    if isVerticalDismissDrag == nil {
                                        if dy > 4 && dy >= dx * 0.65 {
                                            isVerticalDismissDrag = true
                                        } else if dx > 18 && dx > abs(dy) * 1.6 {
                                            isVerticalDismissDrag = false
                                        } else {
                                            return
                                        }
                                    }
                                    guard isVerticalDismissDrag == true else { return }
                                    dragOffset = max(0, dy)
                                    isDragging = true
                                }
                                .onEnded { value in
                                    let wasVertical = (isVerticalDismissDrag == true)
                                    isVerticalDismissDrag = nil
                                    isDragging = false
                                    guard wasVertical, !isCompletingDismiss else { return }
                                    let dy = max(0, value.translation.height)
                                    let predicted = value.predictedEndTranslation.height
                                    if dy > 110 || predicted > 240 {
                                        isCompletingDismiss = true
                                        let offscreenY = geometry.size.height + 60
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
                                            dragOffset = offscreenY
                                        }
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                                            if let complete = onInteractiveDismissComplete {
                                                complete()
                                            } else {
                                                onDismiss()
                                            }
                                        }
                                    } else {
                                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                            dragOffset = 0
                                        }
                                    }
                                }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(dragOffset > 1 ? 0.35 : 0), radius: 22, y: -4)
                .offset(y: max(0, dragOffset))
            }
        }
        .onAppear {
            dragOffset = 0
            isCompletingDismiss = false
            isVerticalDismissDrag = nil
            isDragging = false
        }
        .sheet(isPresented: $showAudioSheet) {
            IOSAudioSettingsSheet()
        }
        .sheet(isPresented: $showVisualizerSheet) {
            IOSVisualizerSheet()
        }
        .sheet(isPresented: $showQueueSheet) {
            IOSQueueSheet(
                playerVM: playerVM,
                libraryVM: libraryVM,
                onGoToAlbum: { albumName, trackID in
                    showQueueSheet = false
                    onDismiss()
                    onGoToAlbum?(albumName, trackID)
                },
                onGoToArtist: { artistName in
                    showQueueSheet = false
                    onDismiss()
                    onGoToArtist?(artistName)
                },
                onGoToGenre: { genreName in
                    showQueueSheet = false
                    onDismiss()
                    onGoToGenre?(genreName)
                }
            )
        }
        .sheet(isPresented: $showExtraMenuSheet) {
            extraActionSheet
                .presentationDetents([.fraction(0.35)])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingTrack) { track in
            IOSTagEditorSheet(track: track, libraryVM: libraryVM, playerVM: playerVM)
        }
        .sheet(item: $playlistPickerTrack) { track in
            IOSPlaylistPickerSheet(track: track, libraryVM: libraryVM)
        }
        .sheet(isPresented: $scanCoordinator.isPresented) {
            IOSBitrateCheckSheet(coordinator: scanCoordinator)
        }
    }

    // MARK: - Top Bar Section

    private var topBarSection: some View {
        HStack {
            Spacer()

            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 38, height: 5)
                .frame(width: 80, height: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    HapticFeedbackService.shared.impact(style: .light)
                    onDismiss()
                }

            Spacer()
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Artwork Section

    private func artworkSection(artworkSize: CGFloat) -> some View {
        ZStack {
            if visEngine.mode == .circular {
                IOSCircularVisualizationView(coverSize: artworkSize, cornerRadius: 16)
                    .allowsHitTesting(false)
            }

            IOSArtworkView(
                artURL: playerVM.currentTrack?.albumArtURL,
                trackURL: playerVM.currentTrack?.url,
                size: artworkSize,
                cornerRadius: 16,
                showShadow: true
            )
        }
        .frame(width: artworkSize, height: artworkSize)
        .scaleEffect(playerVM.isPlaying ? 1.0 : 0.84)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: playerVM.isPlaying)
    }

    // MARK: - Title, Artist & Action Buttons Section

    private var titleAndActionsSection: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let track = playerVM.currentTrack {
                    SynchronizedScrollingTrackInfo(
                        title: track.title.isEmpty ? track.fileName : track.title,
                        artist: track.artist.isEmpty ? NSLocalizedString("unknown_artist", comment: "") : track.artist,
                        subtitle: compactMetadataSummary(for: track),
                        titleFont: .system(size: 22, weight: .bold),
                        titleColor: .white,
                        artistFont: .system(size: 17, weight: .medium),
                        artistColor: .white.opacity(0.78),
                        subtitleFont: .system(size: 12, weight: .medium),
                        subtitleColor: .white.opacity(0.62),
                        spacing: 2,
                        subtitleTopPadding: 2
                    )
                } else {
                    Text(NSLocalizedString("not_playing", comment: "Not Playing"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let track = playerVM.currentTrack {
                // Favorite Toggle
                Button {
                    playerVM.toggleFavorite(track)
                } label: {
                    Image(systemName: playerVM.isFavorite(track) ? "star.fill" : "star")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(playerVM.isFavorite(track) ? theme.accentColor : .white.opacity(0.8))
                        .frame(width: 36, height: 36)
                }

                // 3-dots context menu
                Menu {
                    IOSTrackMenuContent(
                        track: track,
                        playerVM: playerVM,
                        libraryVM: libraryVM,
                        onGoToAlbum: { albumName, trackID in
                            onDismiss()
                            onGoToAlbum?(albumName, trackID)
                        },
                        onGoToArtist: { artistName in
                            onDismiss()
                            onGoToArtist?(artistName)
                        },
                        onGoToGenre: { genreName in
                            onDismiss()
                            onGoToGenre?(genreName)
                        },
                        onEditTags: { t in
                            editingTrack = t
                        },
                        onAddToPlaylist: { t in
                            playlistPickerTrack = t
                        },
                        onCheckBitrate: { t in
                            scanCoordinator.enqueue(tracks: [t])
                        }
                    )
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 36, height: 36)
                }
            }
        }
    }

    private func compactMetadataSummary(for track: Track) -> String? {
        var parts: [String] = []
        if track.hasKnownAlbum {
            parts.append(track.album)
        }
        if let year = track.year, year > 0 {
            parts.append("\(year)")
        }
        if let genre = track.genre, !genre.isEmpty {
            parts.append(genre)
        }
        if settings.rgMode != "off" {
            let rg = settings.rgMode == "album"
                ? (track.replayGainAlbum ?? track.replayGain)
                : track.replayGain
            if let rg {
                let sign = rg > 0 ? "+" : ""
                parts.append(String(format: "RG %@%.1f dB", sign, rg))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    // MARK: - Playback Controls Section

    private var playbackControlsSection: some View {
        HStack {
            // Shuffle
            Button {
                playerVM.shuffleMode.toggle()
                playerVM.service.clearPreload()
                HapticFeedbackService.shared.modeToggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(playerVM.shuffleMode ? theme.accentColor : .white.opacity(0.6))
                    .frame(width: 44, height: 44)
            }

            Spacer()

            // Previous
            Button {
                playerVM.playPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white.opacity(playerVM.canGoPrevious ? 1.0 : 0.35))
                    .frame(width: 50, height: 50)
            }
            .disabled(!playerVM.canGoPrevious)

            Spacer()

            // Play / Pause
            Button {
                playerVM.togglePlayPause()
            } label: {
                Image(systemName: playerVM.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 42))
                    .foregroundColor(.white)
                    .frame(width: 68, height: 68)
            }

            Spacer()

            // Next
            Button {
                playerVM.skipToNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.white.opacity(playerVM.canGoNext ? 1.0 : 0.35))
                    .frame(width: 50, height: 50)
            }
            .disabled(!playerVM.canGoNext)

            Spacer()

            // Repeat
            Button {
                cycleRepeatMode()
                HapticFeedbackService.shared.modeToggle()
            } label: {
                Image(systemName: playerVM.repeatMode.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(playerVM.repeatMode.isActive ? theme.accentColor : .white.opacity(0.6))
                    .frame(width: 44, height: 44)
            }
        }
    }

    private func cycleRepeatMode() {
        switch playerVM.repeatMode {
        case .off: playerVM.repeatMode = .all
        case .all: playerVM.repeatMode = .one
        case .one: playerVM.repeatMode = .off
        }
    }

    // MARK: - Volume Slider Section

    private var volumeSliderSection: some View {
        HStack(spacing: 12) {
            Button {
                HapticFeedbackService.shared.selection()
                if volumeState.volume > 0.001 {
                    previousNonZeroVolume = volumeState.volume
                    playerVM.volume = 0
                } else {
                    playerVM.volume = previousNonZeroVolume > 0.01 ? previousNonZeroVolume : 0.5
                }
            } label: {
                Image(systemName: volumeState.iconName(filled: true))
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Slider(
                value: playerVM.volumeBinding,
                in: 0...1,
                onEditingChanged: { isEditing in
                    if !isEditing {
                        HapticFeedbackService.shared.sliderChanged()
                    }
                }
            )
            .tint(.white.opacity(0.85))
            .onChange(of: volumeState.volume) { _, newVal in
                if newVal > 0.01 {
                    previousNonZeroVolume = newVal
                }
            }

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.6))
        }
    }

    // MARK: - Bottom Action Row

    private var hasActiveAudioOrVisualization: Bool {
        visEngine.mode != .off ||
        eqManager.isEnabled ||
        effectsManager.reverbPreset != "off" ||
        effectsManager.delayEnabled ||
        settings.spatialAudioEnabled
    }

    private var bottomActionRow: some View {
        HStack {
            // 1. Lyrics Button
            Button {
                HapticFeedbackService.shared.impact(style: .light)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    showLyrics.toggle()
                }
            } label: {
                Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(showLyrics ? theme.accentColor : .white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }

            Spacer()

            // 2. Extra Sheet Button (Audio Settings & Visualizations)
            Button {
                HapticFeedbackService.shared.impact(style: .light)
                showExtraMenuSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(hasActiveAudioOrVisualization ? theme.accentColor : .white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }

            Spacer()

            // 3. Queue Button
            Button {
                HapticFeedbackService.shared.impact(style: .light)
                showQueueSheet = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(!playerVM.queue.isEmpty ? theme.accentColor : .white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }
        }
    }

    // MARK: - Extra Action Sheet (Audio & Visualizations)

    private var localizedVisualizationModeName: String {
        switch visEngine.mode {
        case .off: return NSLocalizedString("vis_off", comment: "Off")
        case .spectrum: return NSLocalizedString("vis_spectrum", comment: "Spectrum")
        case .waveform: return NSLocalizedString("vis_waveform", comment: "Waveform")
        case .circular: return NSLocalizedString("vis_circular", comment: "Circular")
        }
    }

    private var extraActionSheet: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("now_playing_options", comment: "Now Playing Options"))
                .font(.headline)
                .padding(.top, 16)

            HStack(spacing: 16) {
                // Button 1: Sound Settings
                Button {
                    HapticFeedbackService.shared.impact(style: .light)
                    showExtraMenuSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showAudioSheet = true
                    }
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 28))
                            .foregroundColor(theme.accentColor)
                        Text(NSLocalizedString("audio_settings_title", comment: "Audio Settings"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(NSLocalizedString("eq_and_effects_subtitle", comment: "EQ & Effects"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // Button 2: Visualizations
                Button {
                    HapticFeedbackService.shared.impact(style: .light)
                    showExtraMenuSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showVisualizerSheet = true
                    }
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 28))
                            .foregroundColor(theme.accentColor)
                        Text(NSLocalizedString("visualizations_title", comment: "Visualizations"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(localizedVisualizationModeName)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.horizontal, 20)

            Spacer()
        }
    }
}
#endif
