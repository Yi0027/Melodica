// Views,IOSRootView.swift
// Main navigation root view for the iOS app hosting library sections, top glass header, and floating mini-player.

#if os(iOS)
import SwiftUI

/// Root container view for the iOS interface managing categories, search, sheets, and session restoration.
struct IOSRootView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject private var theme = IOSThemeManager.shared

    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedCategory: IOSCategory = .albums
    @State private var isSearchExpanded: Bool = false
    @State private var localSearchText: String = ""
    @FocusState private var isSearchFocused: Bool

    @State private var showNowPlaying: Bool = false
    @State private var showSettings: Bool = false
    @State private var showStatistics: Bool = false
    @State private var showScanDetails: Bool = false
    @State private var isScrolledDown: Bool = false
    @State private var requestedAlbumTarget: (title: String, trackID: UUID?)? = nil
    @State private var requestedArtistToOpen: String? = nil
    @State private var requestedGenreToOpen: String? = nil
    @State private var hasCompletedInitialRestore: Bool = false
    @State private var lastAutoRefreshDate: Date = .distantPast
    @State private var showEnrichmentToast: Bool = false
    @State private var enrichmentToastTask: Task<Void, Never>? = nil

    @StateObject private var multiSelect = IOSMultiSelectController()
    @ObservedObject private var scanCoordinator = IOSBitrateScanCoordinator.shared
    @ObservedObject private var clipCoordinator = ClipPlayerCoordinator.shared
    @State private var deferClipPresentationForNowPlaying: Bool = false
    @State private var batchPlaylistTracks: [Track]? = nil
    @State private var batchEditTracks: [Track]? = nil
    @State private var showIdleQueueSheet: Bool = false
    @State private var bottomSafeAreaInset: CGFloat = {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
        return window?.safeAreaInsets.bottom ?? 0
    }()

    private var adaptiveBottomBarPadding: CGFloat {
        if bottomSafeAreaInset > 20 {
            return max(16, bottomSafeAreaInset - 14)
        } else if bottomSafeAreaInset > 0 {
            return max(10, bottomSafeAreaInset - 4)
        } else {
            return 12
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationStack {
                ZStack(alignment: .top) {
                    // Background
                    Color(uiColor: .systemBackground)
                        .ignoresSafeArea()

                    // Library List / Grid (scrolls underneath top header overlay)
                    IOSLibrarySectionView(
                        category: selectedCategory,
                        libraryVM: libraryVM,
                        playerVM: playerVM,
                        isScrolledDown: $isScrolledDown,
                        requestedAlbumTarget: $requestedAlbumTarget,
                        requestedArtistToOpen: $requestedArtistToOpen,
                        requestedGenreToOpen: $requestedGenreToOpen
                    )
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: 36)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 52)
                        }
                        .ignoresSafeArea()
                    }

                    // Glass Header Overlay (Title, Search, and Action buttons floating on top)
                    topGlassHeader
                        .padding(.horizontal, 16)
                        .padding(.top, 0)
                        .padding(.bottom, 2)
                        .immersiveChromeMotion(.top)
                        .background {
                            LinearGradient(
                                colors: [
                                    Color(uiColor: .systemBackground).opacity(0.88),
                                    Color(uiColor: .systemBackground).opacity(0.40),
                                    Color(uiColor: .systemBackground).opacity(0.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .ignoresSafeArea(edges: .top)
                            .allowsHitTesting(false)
                        }
                        .zIndex(20)
                }
                .navigationTitle(selectedCategory.localizedTitle)
                .navigationBarHidden(true)
            }
            .overlay(alignment: .bottom) {
                bottomFloatingBar
                    .frame(maxWidth: 540)
                    .padding(.horizontal, 16)
                    .padding(.bottom, adaptiveBottomBarPadding)
                    .ignoresSafeArea(edges: .bottom)
                    .immersiveChromeMotion(.bottom)
                    .animation(.spring(response: 0.32, dampingFraction: 0.84), value: multiSelect.isActive)
            }
            .environmentObject(multiSelect)
            .allowsHitTesting(!showNowPlaying)
            .accessibilityHidden(showNowPlaying)

            if showEnrichmentToast {
                VStack {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            showEnrichmentToast = false
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.green)
                            Text(NSLocalizedString("scanning_complete", comment: "Scanning complete"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(uiColor: .label))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .liquidGlass(Capsule(), interactive: true)
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)

                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }

            if showNowPlaying {
                IOSNowPlayingView(
                    playerVM: playerVM,
                    libraryVM: libraryVM,
                    onDismiss: {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            showNowPlaying = false
                        }
                    },
                    onInteractiveDismissComplete: {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            showNowPlaying = false
                        }
                    },
                    onGoToAlbum: { albumName, trackID in
                        requestedAlbumTarget = (title: albumName, trackID: trackID)
                        selectedCategory = .albums
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            showNowPlaying = false
                        }
                    },
                    onGoToArtist: { artistName in
                        requestedArtistToOpen = artistName
                        selectedCategory = .artists
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            showNowPlaying = false
                        }
                    },
                    onGoToGenre: { genreName in
                        requestedGenreToOpen = genreName
                        selectedCategory = .genres
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            showNowPlaying = false
                        }
                    }
                )
                .ignoresSafeArea()
                .transition(.move(edge: .bottom))
                .zIndex(100)
            }
        }
        .animation(.spring(response: 0.40, dampingFraction: 0.86), value: showNowPlaying)
        .background {
            GeometryReader { fullGeo in
                Color.clear
                    .onAppear { bottomSafeAreaInset = fullGeo.safeAreaInsets.bottom }
                    .onChange(of: fullGeo.safeAreaInsets.bottom) { _, newValue in
                        bottomSafeAreaInset = newValue
                    }
            }
            .ignoresSafeArea()
        }
        .onChange(of: showNowPlaying) { _, isShown in
            if !isShown {
                if deferClipPresentationForNowPlaying {
                    deferClipPresentationForNowPlaying = false
                }
            }
        }
        .onChange(of: localSearchText) { _, newValue in
            libraryVM.searchText = newValue
        }
        .onChange(of: selectedCategory) { _, _ in
            isScrolledDown = false
            ImmersiveMotionController.shared.resetImmediate()
            if multiSelect.isActive {
                multiSelect.end()
            }
            HapticFeedbackService.shared.selection()
        }
        .onChange(of: clipCoordinator.activePresentation?.id) { _, newID in
            if newID != nil && showNowPlaying {
                deferClipPresentationForNowPlaying = true
                showNowPlaying = false
            }
        }
        .fullScreenCover(item: Binding(
            get: { (showNowPlaying || deferClipPresentationForNowPlaying) ? nil : clipCoordinator.activePresentation },
            set: { clipCoordinator.activePresentation = $0 }
        )) { payload in
            IOSClipPlayerHostView(payload: payload, playerVM: playerVM) {
                clipCoordinator.dismiss()
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }) {
            IOSSettingsView(libraryVM: libraryVM, playerVM: playerVM)
        }
        .sheet(isPresented: $showStatistics) {
            IOSStatisticsView(libraryVM: libraryVM)
        }
        .sheet(isPresented: $showScanDetails) {
            IOSEnrichDetailsView(libraryVM: libraryVM)
        }
        .sheet(isPresented: Binding(
            get: { scanCoordinator.isPresented && !showNowPlaying },
            set: { scanCoordinator.isPresented = $0 }
        )) {
            IOSBitrateCheckSheet(coordinator: scanCoordinator)
        }
        .sheet(isPresented: Binding(
            get: { batchPlaylistTracks != nil },
            set: { if !$0 { batchPlaylistTracks = nil } }
        )) {
            if let tracks = batchPlaylistTracks {
                IOSPlaylistPickerSheet(tracks: tracks, libraryVM: libraryVM)
            }
        }
        .sheet(isPresented: Binding(
            get: { batchEditTracks != nil },
            set: { if !$0 { batchEditTracks = nil } }
        )) {
            if let tracks = batchEditTracks {
                IOSTagEditorContainerSheet(tracks: tracks, libraryVM: libraryVM, playerVM: playerVM)
            }
        }
        .sheet(isPresented: $showIdleQueueSheet) {
            IOSQueueSheet(
                playerVM: playerVM,
                libraryVM: libraryVM,
                onGoToAlbum: { albumName, trackID in
                    showIdleQueueSheet = false
                    requestedAlbumTarget = (title: albumName, trackID: trackID)
                    selectedCategory = .albums
                },
                onGoToArtist: { artistName in
                    showIdleQueueSheet = false
                    requestedArtistToOpen = artistName
                    selectedCategory = .artists
                },
                onGoToGenre: { genreName in
                    showIdleQueueSheet = false
                    requestedGenreToOpen = genreName
                    selectedCategory = .genres
                }
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .enrichmentComplete)) { _ in
            enrichmentToastTask?.cancel()
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                showEnrichmentToast = true
            }
            enrichmentToastTask = Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        showEnrichmentToast = false
                    }
                }
            }
        }
        .alert(
            NSLocalizedString("rating_write_failed_title", comment: ""),
            isPresented: Binding(
                get: { libraryVM.ratingWriteErrorAlert != nil },
                set: { if !$0 { libraryVM.ratingWriteErrorAlert = nil } }
            )
        ) {
            Button(NSLocalizedString("ok", comment: "OK"), role: .cancel) {
                libraryVM.ratingWriteErrorAlert = nil
            }
        } message: {
            Text(libraryVM.ratingWriteErrorAlert ?? "")
        }
        .onChange(of: libraryVM.cueAlbums.isEmpty) { _, isEmpty in
            if isEmpty && selectedCategory == .cue {
                selectedCategory = .albums
            }
        }
        .task {
            MediaKeysHandler.shared.startMonitoring(
                playerVM: playerVM,
                tracks: { libraryVM.filteredTracks },
                playTrack: { track, completion in
                    playerVM.playerTracks = libraryVM.filteredTracks
                    playerVM.play(track, afterFinish: completion)
                },
                stopPlayer: { playerVM.stop() }
            )
            IOSWatchSessionManager.shared.start(playerVM: playerVM, libraryVM: libraryVM)
            await restoreSession()
            lastAutoRefreshDate = Date()
            hasCompletedInitialRestore = true
            IOSWatchSessionManager.shared.pushState(forceArtwork: true)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background || newPhase == .inactive {
                saveSessionSync()
            } else if newPhase == .active {
                playerVM.reconcileSystemPlaybackState()
                if hasCompletedInitialRestore,
                   !libraryVM.isScanning,
                   !libraryVM.isEnriching,
                   Date().timeIntervalSince(lastAutoRefreshDate) > 5 {
                    let hasAutoFolder = libraryVM.watchedFolders.contains {
                        (libraryVM.watchModes[$0.url.path] ?? .auto) == .auto
                    }
                    if hasAutoFolder {
                        lastAutoRefreshDate = Date()
                        libraryVM.checkForNewFiles()
                    }
                }
            }
        }
        .toggleStyle(.haptic)
    }

    /// Restores watched folders, cached tracks, playlists, CUE sheets, and last playback state on startup.
    private func restoreSession() async {
        // 1. ALWAYS restore library watched folders, tracks cache, playlists, and cue albums first
        let _ = libraryVM.loadWatchedFolders()
        let tracksLoaded = await libraryVM.loadTracksFromCache()
        if tracksLoaded && !libraryVM.tracks.isEmpty {
            libraryVM.loadPlaylistsFromCache()
            libraryVM.loadCUEAlbumsFromCache()
        } else {
            // If cache was empty or missing after reboot, scan watched folders to restore library
            libraryVM.checkForNewFiles()
            libraryVM.loadPlaylistsFromCache()
            libraryVM.loadCUEAlbumsFromCache()
        }
        if !libraryVM.tracks.isEmpty || !libraryVM.cueAlbums.isEmpty {
            playerVM.restoreQueue(from: libraryVM.tracks)
            playerVM.restoreFavorites(from: libraryVM.tracks)
        }

        // 2. Only player state restoration depends on saved player_state.json
        guard let state = PlayerStateManager.shared.loadPlayer() else {
            playerVM.finishRestoringState()
            return
        }

        playerVM.repeatMode = PlayerViewModel.RepeatMode(rawValue: state.repeatMode) ?? .off
        playerVM.shuffleMode = state.shuffleMode

        if let savedContextID = state.activeContextID {
            playerVM.activeContextID = savedContextID
            playerVM.activeQueueContextID = savedContextID
        }

        let allCueTracks = libraryVM.cueAlbums.flatMap { $0.makeTracks() }
        if let savedQueuePaths = state.playbackQueuePaths, !savedQueuePaths.isEmpty {
            let restoredTracks = savedQueuePaths.compactMap { path -> Track? in
                let lastComp = URL(fileURLWithPath: path).lastPathComponent
                return libraryVM.tracks.first(where: { $0.smartHash == path || $0.url.path == path || $0.url.lastPathComponent == lastComp })
                    ?? allCueTracks.first(where: { $0.smartHash == path || $0.url.path == path })
            }
            if !restoredTracks.isEmpty {
                playerVM.playerTracks = restoredTracks
            }
        }

        guard let trackPath = state.currentTrackPath else {
            playerVM.finishRestoringState()
            return
        }

        let cueTrackByHash = allCueTracks.first { $0.smartHash == trackPath }

        let foundTrack = cueTrackByHash
            ?? libraryVM.tracks.first { $0.smartHash == trackPath }
            ?? libraryVM.tracks.first { $0.url.path == trackPath }
        let track: Track?

        if let ft = foundTrack {
            track = ft
        } else if let cueStart = state.currentCueStartTime {
            track = allCueTracks.first(where: {
                $0.cueStartTime == cueStart && $0.url.path == trackPath
            }) ?? allCueTracks.first(where: { $0.cueStartTime == cueStart })
        } else {
            let fileName = URL(fileURLWithPath: trackPath).lastPathComponent
            track = libraryVM.tracks.first(where: { $0.url.lastPathComponent == fileName })
        }

        guard let restoredTrack = track else {
            playerVM.finishRestoringState()
            return
        }

        playerVM.setVolumeWithoutUI(state.volume)
        playerVM.playPaused(restoredTrack, at: state.currentTime)
        playerVM.finishRestoringState()
    }

    /// Synchronously persists library, player, DSP effects, and statistics caches when transitioning to background.
    private func saveSessionSync() {
        libraryVM.saveTracksToCacheSync()
        playerVM.saveStateSync()
        TrackStatisticsService.shared.flushSync()
        WaveformCache.shared.flushSync()
        AutoVolumeLevelingService.shared.flushSync()
        AudioEffectsManager.shared.flushPendingSave()
        Task {
            await TrackMetadataCacheService.shared.flush()
        }
    }

    // MARK: - Bottom Bar

    @ViewBuilder
    private var bottomFloatingBar: some View {
        if multiSelect.isActive {
            IOSBatchActionBar(
                selectedTracks: multiSelect.selectedTracks,
                playerVM: playerVM,
                libraryVM: libraryVM,
                onAddToPlaylist: { tracks in
                    batchPlaylistTracks = tracks
                },
                onEditTags: { tracks in
                    batchEditTracks = tracks
                },
                onRemoveFromPlaylist: multiSelect.onRemoveFromPlaylist.map { handler in
                    { tracks in
                        handler(tracks)
                        multiSelect.end()
                    }
                },
                onDone: {
                    multiSelect.end()
                }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            IOSMiniPlayerBar(
                playerVM: playerVM,
                libraryVM: libraryVM,
                onTap: {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                        showNowPlaying = true
                    }
                },
                onPlayFromIdle: {
                    if let first = libraryVM.filteredTracks.first {
                        playerVM.startPlayback(
                            track: first,
                            from: libraryVM.filteredTracks,
                            contextID: "tracks_\(libraryVM.sortField.rawValue)"
                        )
                    } else {
                        playerVM.togglePlayPause()
                    }
                },
                onOpenQueue: {
                    showIdleQueueSheet = true
                },
                onGoToAlbum: { albumName, trackID in
                    requestedAlbumTarget = (title: albumName, trackID: trackID)
                    selectedCategory = .albums
                }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Top Glass Header Overlay

    private var visibleCategories: [IOSCategory] {
        IOSCategory.allCases.filter { cat in
            if cat == .cue && libraryVM.cueAlbums.isEmpty {
                return false
            }
            return true
        }
    }

    @ViewBuilder
    private var topGlassHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            if !isSearchExpanded {
                // Large Title on the left (pure text, no dropdown arrow)
                Text(selectedCategory.localizedTitle)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(Color(uiColor: .label))
                    .padding(.top, 4)
                    .opacity(isScrolledDown ? 0 : 1)
                    .offset(y: isScrolledDown ? -8 : 0)
                    .animation(.spring(response: 0.32, dampingFraction: 0.8), value: isScrolledDown)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .allowsHitTesting(false)

                Spacer(minLength: 8)
            }

            if isSearchExpanded {
                // Expanded Search Header
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color(uiColor: .label))
                            .frame(width: 32, height: 40)

                        TextField(NSLocalizedString("Search songs, albums, artists...", comment: ""), text: $localSearchText)
                            .focused($isSearchFocused)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .font(.system(size: 16))

                        if !localSearchText.isEmpty {
                            Button {
                                localSearchText = ""
                                libraryVM.searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                                    .padding(.trailing, 10)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Spacer().frame(width: 6)
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 40)
                    .frame(maxWidth: .infinity)
                    .liquidGlass(Capsule(), interactive: true)

                    Button(NSLocalizedString("cancel", comment: "Cancel")) {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            isSearchFocused = false
                            isSearchExpanded = false
                            localSearchText = ""
                            libraryVM.searchText = ""
                        }
                    }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(theme.accentColor)
                    .padding(.top, 8)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                .padding(.top, 4)
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .trailing).combined(with: .opacity)
                ))
            } else {
                // Actions column: Search on top, Category/Sorting button UNDER search, Scan progress under category
                VStack(alignment: .trailing, spacing: 8) {
                    // 1. Search Button (on top)
                    Button {
                        localSearchText = libraryVM.searchText
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            isSearchExpanded = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            isSearchFocused = true
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: !libraryVM.searchText.isEmpty ? .bold : .semibold))
                            .foregroundColor(Color(uiColor: .label))
                            .frame(width: 40, height: 40)
                            .liquidGlass(Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())

                    // 2. Category / Sorting Menu Button (directly UNDER search with original category icon)
                    Menu {
                        Section(header: Text(NSLocalizedString("library", comment: "Library"))) {
                            ForEach(visibleCategories) { cat in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        selectedCategory = cat
                                    }
                                } label: {
                                    Label(cat.localizedTitle, systemImage: cat.iconName)
                                }
                            }
                        }

                        Divider()

                        Section {
                            Button {
                                HapticFeedbackService.shared.impact(style: .light)
                                showStatistics = true
                            } label: {
                                Label(NSLocalizedString("Statistics", comment: ""), systemImage: "chart.bar.xaxis")
                            }

                            Button {
                                HapticFeedbackService.shared.impact(style: .light)
                                showSettings = true
                            } label: {
                                Label(NSLocalizedString("Settings", comment: ""), systemImage: "gearshape")
                            }
                        }
                    } label: {
                        Image(systemName: selectedCategory.iconName)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(Color(uiColor: .label))
                            .frame(width: 40, height: 40)
                            .liquidGlass(Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())

                    // 3. Scan / Enrich Progress Indicator directly under Category Menu
                    if libraryVM.isEnriching && libraryVM.enrichProgress.total > 0 {
                        Button {
                            showScanDetails = true
                        } label: {
                            let percent = libraryVM.enrichProgress.total > 0 ?
                                Int((Double(libraryVM.enrichProgress.current) / Double(libraryVM.enrichProgress.total)) * 100) : 0
                            let progressFraction = libraryVM.enrichProgress.total > 0 ?
                                Double(libraryVM.enrichProgress.current) / Double(libraryVM.enrichProgress.total) : 0.0

                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.2), lineWidth: 2.5)
                                    .frame(width: 30, height: 30)

                                Circle()
                                    .trim(from: 0, to: CGFloat(min(max(progressFraction, 0), 1)))
                                    .stroke(theme.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                    .frame(width: 30, height: 30)
                                    .rotationEffect(.degrees(-90))
                                    .animation(.easeInOut(duration: 0.2), value: progressFraction)

                                Text("\(percent)%")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundColor(Color(uiColor: .label))
                            }
                            .frame(width: 40, height: 40)
                            .liquidGlass(Circle(), interactive: true)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                        .transition(.scale.combined(with: .opacity))
                    } else if libraryVM.isScanning {
                        Button {
                            showScanDetails = true
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.accentColor)
                                .frame(width: 40, height: 40)
                                .liquidGlass(Circle(), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                    }

                    // 4. Minimized Bitrate Scan Progress / Completion Pill
                    if (scanCoordinator.session.state == .scanning || scanCoordinator.hasUnreadCompletion) && !scanCoordinator.isPresented {
                        Button {
                            HapticFeedbackService.shared.impact(style: .light)
                            scanCoordinator.isPresented = true
                        } label: {
                            let isDone = scanCoordinator.session.state == .finished
                            let prog = scanCoordinator.overallProgress
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.2), lineWidth: 2.5)
                                    .frame(width: 30, height: 30)

                                Circle()
                                    .trim(from: 0, to: CGFloat(min(max(prog, 0.02), 1)))
                                    .stroke(isDone ? Color.green : theme.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                    .frame(width: 30, height: 30)
                                    .rotationEffect(.degrees(-90))

                                Image(systemName: isDone ? "checkmark" : "waveform.badge.magnifyingglass")
                                    .font(.system(size: isDone ? 12 : 11, weight: .bold))
                                    .foregroundColor(isDone ? .green : Color(uiColor: .label))
                            }
                            .frame(width: 40, height: 40)
                            .liquidGlass(Circle(), interactive: true)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.top, 4)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: isSearchExpanded)
    }
}

private struct IOSClipPlayerHostView: View {
    let payload: ClipPresentationPayload
    let playerVM: PlayerViewModel
    let onClose: () -> Void

    @StateObject private var viewModel: ClipPlayerViewModel

    init(payload: ClipPresentationPayload, playerVM: PlayerViewModel, onClose: @escaping () -> Void) {
        self.payload = payload
        self.playerVM = playerVM
        self.onClose = onClose
        _viewModel = StateObject(wrappedValue: ClipPlayerViewModel(playerVM: playerVM))
    }

    var body: some View {
        ClipPlayerView(viewModel: viewModel, onClose: onClose)
            .onAppear {
                viewModel.load(clips: payload.clips, startTrack: payload.startTrack)
            }
    }
}
#endif
