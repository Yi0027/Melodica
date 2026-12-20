// Views,IOSLyricsView.swift
// Full-screen synchronized and unsynchronized lyrics view for iOS with karaoke word highlighting and auto-translation.

#if os(iOS)
import SwiftUI

/// Renders time-synced LRC or embedded unsynchronized lyrics with distance blur, karaoke fill, and translation support.
struct IOSLyricsView: View {
    let track: Track
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject private var progress: PlaybackProgress
    var onDismiss: () -> Void

    init(track: Track, playerVM: PlayerViewModel, onDismiss: @escaping () -> Void = {}) {
        self.track = track
        self.playerVM = playerVM
        self.progress = playerVM.progress
        self.onDismiss = onDismiss
    }

    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var translationService = LyricsTranslationService.shared

    @State private var lines: [LyricsLine] = []
    @State private var groups: [LyricsGroup] = []
    @State private var lyricsMetadata = LyricsMetadata()
    @State private var useAdvancedMode: Bool = false
    @State private var unsyncedText: String? = nil
    @State private var isLoadingLyrics: Bool = true
    @State private var activeIndex: Int = -1
    @State private var lastActiveIndex: Int = -1
    @State private var isUserScrolling: Bool = false
    @State private var showControls: Bool = true
    @State private var resyncTask: Task<Void, Never>? = nil
    @State private var isProgrammaticScroll: Bool = false
    @State private var isSeekingLock: Bool = false
    @State private var isDraggingSlider: Bool = false
    @State private var sliderFraction: Double = 0
    @State private var scrollToActiveTrigger: Int = 0
    @State private var activeNoteGroupID: UUID? = nil
    @State private var lastProgressSyncTime: TimeInterval = 0
    @State private var lastProgressSyncDate: Date = .now

    private var currentTime: TimeInterval { progress.currentTime }

    private var isSyncedLyrics: Bool {
        !groups.isEmpty
    }

    private var shouldApplyOverlayBlur: Bool {
        guard !isLoadingLyrics else { return false }
        if isSyncedLyrics {
            return isUserScrolling
        } else {
            return unsyncedText != nil && !(unsyncedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // 1. Dynamic Lyrics Content
            if isLoadingLyrics {
                VStack {
                    Spacer()
                    ProgressView()
                        .tint(.white)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !groups.isEmpty {
                lyricsScrollView
            } else if let unsynced = unsyncedText, !unsynced.isEmpty {
                unsyncedLyricsScrollView(unsynced)
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 48))
                        .foregroundColor(.white.opacity(0.4))
                    Text(NSLocalizedString("no_lyrics_available", comment: "No lyrics available"))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 2. Floating Top Header Overlay (Title, Artist, Chevron) with scroll blur
            topHeaderView

            // 3. Translation Detection Banner (Prompt if language could not be auto-detected)
            if let req = translationService.unresolvedRequest, req.track.id == track.id {
                translationPromptBanner(request: req)
            }

            // 4. Floating Bottom Controls & Return to Sync Button
            VStack {
                Spacer()

                // Floating "Return to Sync" Button (only relevant for synced LRC)
                if isUserScrolling && activeIndex >= 0 && !groups.isEmpty {
                    Button {
                        resyncTask?.cancel()
                        resyncTask = nil
                        HapticFeedbackService.shared.impact(style: .medium)
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            isUserScrolling = false
                        }
                        scrollToActiveTrigger += 1
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 14, weight: .semibold))
                            Text(NSLocalizedString("synch", comment: "Sync"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(Color.white.opacity(0.12))
                        .liquidGlass(Capsule(), interactive: true)
                        .overlay(
                            Capsule()
                                .stroke(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(0.35),
                                            Color.white.opacity(0.10)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, showControls ? 14 : 28)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                if showControls {
                    bottomControlsBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Tap area in bottom region to restore controls if hidden
            if !showControls {
                VStack {
                    Spacer()
                    Color.clear
                        .frame(height: 120)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                showControls = true
                            }
                        }
                }
            }
        }
        .task {
            lastProgressSyncTime = progress.currentTime
            lastProgressSyncDate = .now
            await loadLyrics()
        }
        .onChange(of: track.id) { _, _ in
            isUserScrolling = false
            activeNoteGroupID = nil
            resyncTask?.cancel()
            resyncTask = nil
            lastProgressSyncTime = progress.currentTime
            lastProgressSyncDate = .now
            if let pending = translationService.unresolvedRequest, pending.track.id != track.id {
                translationService.dismissUnresolved()
            }
            Task {
                await loadLyrics()
            }
        }
        .onChange(of: progress.currentTime) { _, newTime in
            lastProgressSyncTime = newTime
            lastProgressSyncDate = .now
            updateActiveLine(newTime)
        }
        .onChange(of: playerVM.isPlaying) { _, _ in
            lastProgressSyncTime = progress.currentTime
            lastProgressSyncDate = .now
        }
        .onChange(of: settings.lrcMode) { _, _ in
            refreshGroups()
        }
        .onReceive(NotificationCenter.default.publisher(for: .lyricsDidAutoTranslate)) { note in
            let matchesTrack: Bool = {
                if let translatedTrack = note.userInfo?["track"] as? Track {
                    return translatedTrack.id == track.id || translatedTrack.url == track.url
                }
                if let id = note.object as? UUID {
                    return id == track.id
                }
                return false
            }()
            guard matchesTrack else { return }

            if let updatedLines = (note.userInfo?["lyrics"] as? [LyricsLine]) ?? (note.userInfo?["lines"] as? [LyricsLine]),
               !updatedLines.isEmpty {
                self.lines = updatedLines
                refreshGroups()
            } else {
                let key = LyricsTranslationService.shared.cacheKey(for: track, targetLang: settings.language)
                if let cached = LyricsTranslationService.shared.lrcCache[key] {
                    self.lines = cached
                    refreshGroups()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .unsyncedLyricsDidAutoTranslate)) { note in
            let matchesTrack: Bool = {
                if let translatedTrack = note.userInfo?["track"] as? Track {
                    return translatedTrack.id == track.id || translatedTrack.url == track.url
                }
                if let id = note.object as? UUID {
                    return id == track.id
                }
                return false
            }()
            guard matchesTrack else { return }

            if let updatedText = (note.userInfo?["unsyncedLyrics"] as? String) ?? (note.userInfo?["text"] as? String),
               !updatedText.isEmpty {
                self.unsyncedText = updatedText
            } else {
                let key = LyricsTranslationService.shared.cacheKey(for: track, targetLang: settings.language, prefix: "unsynced")
                if let cached = LyricsTranslationService.shared.unsyncedCache[key] {
                    self.unsyncedText = cached
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("lrcSettingsChanged"))) { _ in
            Task {
                await loadLyrics(showSpinner: false)
            }
        }
        .onDisappear {
            resyncTask?.cancel()
            resyncTask = nil
        }
    }

    // MARK: - Floating Top Header

    private var topHeaderView: some View {
        VStack(spacing: 0) {
            Button {
                HapticFeedbackService.shared.impact(style: .light)
                onDismiss()
            } label: {
                HStack(spacing: 12) {
                    IOSArtworkView(artURL: track.albumArtURL, trackURL: track.url, size: 38, cornerRadius: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title.isEmpty ? track.fileName : track.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(track.artist)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                        .padding(8)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                if shouldApplyOverlayBlur {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .overlay(Color.black.opacity(0.28))
                        .overlay(alignment: .bottom) {
                            Color.white.opacity(0.12)
                                .frame(height: 0.5)
                        }
                } else {
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.55),
                            Color.black.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .animation(.easeInOut(duration: 0.25), value: shouldApplyOverlayBlur)
    }

    // MARK: - Translation Prompt Banner

    private func translationPromptBanner(request: LyricsTranslationService.UnresolvedTranslationRequest) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "character.bubble")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(theme.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey("lrc_detect_failed_title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(LocalizedStringKey("lrc_select_source_prompt"))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(2)
            }

            Spacer()

            Menu {
                ForEach(LyricsTranslationService.availableLanguages) { lang in
                    Button(lang.name) {
                        translationService.translateUnresolved(withSourceLanguage: lang.code)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(LocalizedStringKey("lrc_action_translate"))
                        .font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(theme.accentColor)
                .clipShape(Capsule())
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    translationService.dismissUnresolved()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.7))
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .padding(.horizontal, 20)
        .padding(.top, 60)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Lyrics Scroll View

    private var lyricsScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear.frame(height: 70)

                    if settings.lrcMetadataPosition == "before",
                       LyricsLogicEngine.shouldShowMetadata(
                        lyrics: lines,
                        currentTime: currentTime,
                        userScrolled: isUserScrolling,
                        metadata: lyricsMetadata,
                        settings: settings
                       ) {
                        metadataView
                    }

                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        let isGroupActive = (index == activeIndex)
                        let distance = activeIndex >= 0 ? abs(index - activeIndex) : 1
                        let blurRadius: CGFloat = isUserScrolling ? 0 : (isGroupActive ? 0 : min(6.0, CGFloat(distance) * 1.5))
                        let baseOpacity: Double = isGroupActive ? 1.0 : (isUserScrolling ? 0.85 : (settings.lrcDimInactive ? 0.40 : 0.85))
                        let visibleLines: [LyricsLine] = useAdvancedMode
                            ? LyricsLogicEngine.getVisibleLines(from: group, limit: settings.lrcUnlimitedFields ? 100 : 5, settings: settings)
                            : group.lines
                        let noteLines: [LyricsLine] = (useAdvancedMode && LyricsLogicEngine.isTagEnabled("note", settings: settings))
                            ? group.lines.filter { $0.tag == "note" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            : []

                        lyricsGroupRow(
                            group: group,
                            visibleLines: visibleLines,
                            noteLines: noteLines,
                            isGroupActive: isGroupActive,
                            blurRadius: blurRadius,
                            baseOpacity: baseOpacity
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .offset(y: isGroupActive ? 0 : (index < activeIndex ? -2 : 2))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            seekToGroup(group, index: index)
                        }
                        .id(group.id)
                        .padding(.horizontal, 28)
                        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: activeIndex)
                        .animation(.easeInOut(duration: 0.35), value: isUserScrolling)
                    }

                    if settings.lrcMetadataPosition == "after",
                       LyricsLogicEngine.shouldShowMetadata(
                        lyrics: lines,
                        currentTime: currentTime,
                        userScrolled: isUserScrolling,
                        metadata: lyricsMetadata,
                        settings: settings
                       ) {
                        metadataView
                    }

                    Color.clear.frame(height: 140)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .simultaneousGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { _ in
                        handleUserDidScroll()
                    }
            )
            .onScrollPhaseChange { oldPhase, newPhase in
                if newPhase == .tracking || newPhase == .interacting || newPhase == .decelerating {
                    if !isProgrammaticScroll {
                        handleUserDidScroll()
                    }
                }
            }
            .onChange(of: activeIndex) { _, newIndex in
                guard !isUserScrolling, newIndex >= 0, newIndex < groups.count else { return }
                isProgrammaticScroll = true
                withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
                    proxy.scrollTo(groups[newIndex].id, anchor: .center)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    isProgrammaticScroll = false
                }
            }
            .onChange(of: scrollToActiveTrigger) { _, _ in
                guard activeIndex >= 0, activeIndex < groups.count else { return }
                isProgrammaticScroll = true
                withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
                    proxy.scrollTo(groups[activeIndex].id, anchor: .center)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    isProgrammaticScroll = false
                }
            }
        }
    }

    @ViewBuilder
    private func lyricsGroupRow(
        group: LyricsGroup,
        visibleLines: [LyricsLine],
        noteLines: [LyricsLine],
        isGroupActive: Bool,
        blurRadius: CGFloat,
        baseOpacity: Double
    ) -> some View {
        let pauseTarget = group.pauseUntil ?? group.lines.compactMap(\.pauseUntil).max()

        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if isGroupActive, let pauseUntil = pauseTarget {
                    TimelineView(.animation(paused: !playerVM.isPlaying || isDraggingSlider)) { timeline in
                        let liveTime: TimeInterval = (playerVM.isPlaying && !isDraggingSlider)
                            ? min(
                                progress.duration > 0 ? progress.duration : .greatestFiniteMagnitude,
                                lastProgressSyncTime + max(0, timeline.date.timeIntervalSince(lastProgressSyncDate))
                            )
                            : currentTime
                        if liveTime < pauseUntil {
                            let remaining = max(0.0, pauseUntil - liveTime)
                            HStack(spacing: 6) {
                                Image(systemName: "timer")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(String(format: "♪ %.1fs", remaining))
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                            }
                            .foregroundColor(Color(hex: settings.lrcTagColors["inst"] ?? "#B8B8D0") ?? theme.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Capsule())
                        }
                    }
                }

                ForEach(visibleLines) { line in
                    if line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && line.words.isEmpty {
                        ZStack(alignment: .leading) {
                            Text("♪ ♪ ♪")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundColor(Color.white.opacity(0.35))
                                .opacity(isGroupActive ? 0.0 : 1.0)

                            Text("♪ ♪ ♪")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundColor(Color(hex: settings.lrcActiveColor) ?? theme.accentColor)
                                .opacity(isGroupActive ? 1.0 : 0.0)
                        }
                        .opacity(baseOpacity)
                        .blur(radius: blurRadius)
                        .scaleEffect(isGroupActive ? 1.04 : 0.86, anchor: .leading)
                        .animation(.easeInOut(duration: 0.4), value: isGroupActive)
                        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: isGroupActive)
                    } else if settings.lrcWordHighlight && !line.words.isEmpty {
                        Group {
                            if isGroupActive {
                                TimelineView(.animation(paused: !playerVM.isPlaying || isDraggingSlider)) { timeline in
                                    let liveTime: TimeInterval = (playerVM.isPlaying && !isDraggingSlider)
                                        ? min(
                                            progress.duration > 0 ? progress.duration : .greatestFiniteMagnitude,
                                            lastProgressSyncTime + max(0, timeline.date.timeIntervalSince(lastProgressSyncDate))
                                        )
                                        : currentTime
                                    wordHighlightedLine(for: line, isGroupActive: true, time: liveTime)
                                }
                            } else {
                                wordHighlightedLine(for: line, isGroupActive: false, time: currentTime)
                            }
                        }
                        .opacity(baseOpacity)
                        .blur(radius: blurRadius)
                        .scaleEffect(isGroupActive ? 1.04 : 0.86, anchor: .leading)
                        .multilineTextAlignment(.leading)
                        .animation(.easeInOut(duration: 0.4), value: isGroupActive)
                        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: isGroupActive)
                    } else {
                        let isMain = line.isMain || (line.tag == nil || line.tag == "orig")
                        let font = Font.system(
                            size: isMain ? 26 : 16,
                            weight: isMain ? .bold : .medium,
                            design: .rounded
                        )
                        ZStack(alignment: .leading) {
                            Text(line.text)
                                .font(font)
                                .foregroundColor(lineColor(for: line, isActive: false))
                                .opacity(isGroupActive ? 0.0 : 1.0)
                                .multilineTextAlignment(.leading)

                            Text(line.text)
                                .font(font)
                                .foregroundColor(lineColor(for: line, isActive: true))
                                .opacity(isGroupActive ? 1.0 : 0.0)
                                .multilineTextAlignment(.leading)
                        }
                        .opacity(baseOpacity)
                        .blur(radius: blurRadius)
                        .scaleEffect(isGroupActive ? 1.04 : 0.86, anchor: .leading)
                        .animation(.easeInOut(duration: 0.4), value: isGroupActive)
                        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: isGroupActive)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let firstNote = noteLines.first {
                Button {
                    activeNoteGroupID = (activeNoteGroupID == group.id) ? nil : group.id
                    HapticFeedbackService.shared.selection()
                } label: {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(lineColor(for: firstNote, isActive: isGroupActive))
                        .padding(6)
                }
                .buttonStyle(.plain)
                .opacity(baseOpacity)
                .popover(isPresented: Binding(
                    get: { activeNoteGroupID == group.id },
                    set: { if !$0 && activeNoteGroupID == group.id { activeNoteGroupID = nil } }
                )) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(noteLines) { noteLine in
                            Text(noteLine.text)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: 280, alignment: .leading)
                    .presentationCompactAdaptation(.popover)
                }
            }
        }
    }

    // MARK: - Word-by-Word Karaoke Highlighting

    private func wordHighlightedLine(for line: LyricsLine, isGroupActive: Bool, time: TimeInterval) -> some View {
        let isMain = line.isMain || (line.tag == nil || line.tag == "orig")
        let activeClr = lineColor(for: line, isActive: true)
        let inactiveClr = lineColor(for: line, isActive: false)

        return WordFlowLayout(spacing: 0, lineSpacing: 4) {
            ForEach(line.words) { word in
                KaraokeWordItemView(
                    word: word,
                    currentTime: time,
                    isMain: isMain,
                    isGroupActive: isGroupActive,
                    activeColor: activeClr,
                    inactiveColor: inactiveClr
                )
            }
        }
    }

    // MARK: - Unsynchronized Lyrics Scroll View

    private func unsyncedLyricsScrollView(_ text: String) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Color.clear.frame(height: 70)

                Text(text)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundColor(Color.white.opacity(0.88))
                    .lineSpacing(10)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28)

                Color.clear.frame(height: 140)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollPhaseChange { oldPhase, newPhase in
            if newPhase == .tracking || newPhase == .interacting || newPhase == .decelerating {
                handleUserDidScroll()
            }
        }
    }

    // MARK: - Metadata View

    private var metadataView: some View {
        let metaLines = LyricsLogicEngine.metadataLines(metadata: lyricsMetadata, settings: settings)
        return Group {
            if !metaLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(metaLines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundColor(Color(hex: settings.lrcMetadataColor) ?? Color.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Tag Colors & Styling

    private func defaultTagColor(for tag: String) -> Color {
        switch tag {
        case "orig":
            return .white
        case "trans":
            return Color(hex: "#FFB8A8") ?? Color(uiColor: .systemCyan)
        case "ja", "en", "ko", "zh", "ru", "uk", "fr", "de", "es", "it", "pt":
            return Color(hex: "#CCCCCC") ?? Color.white.opacity(0.85)
        case "ja-rom", "ja-furi", "ja-hira", "ko-rom", "zh-pinyin", "zh-bpmf", "ru-lat":
            return Color(hex: "#A8C8E8") ?? Color(uiColor: .systemYellow)
        case "inst":
            return Color(hex: "#B8B8D0") ?? Color.white.opacity(0.6)
        case "bg":
            return Color(hex: "#C8C0A0") ?? Color.white.opacity(0.7)
        case "rap":
            return Color(hex: "#FFB888") ?? Color(uiColor: .systemPink)
        case "chord":
            return Color(hex: "#98D898") ?? Color(uiColor: .systemTeal)
        case "note":
            return Color(hex: "#D0C0E8") ?? Color(uiColor: .systemPurple)
        case "lit":
            return Color(hex: "#FFE0A0") ?? Color(uiColor: .systemYellow)
        default:
            return .white
        }
    }

    /// Resolves the active or inactive display color for a lyrics line according to its tag.
    private func lineColor(for line: LyricsLine, isActive: Bool) -> Color {
        let activeHexColor = Color(hex: settings.lrcActiveColor) ?? .white
        let inactiveHexColor = Color(hex: settings.lrcInactiveColor) ?? Color.white.opacity(0.45)
        let dimmedOpacity: Double = settings.lrcDimInactive ? 0.45 : 0.85

        guard let tag = line.tag, !tag.isEmpty else {
            return isActive ? activeHexColor : (settings.lrcDimInactive ? inactiveHexColor : Color.white.opacity(0.85))
        }

        if tag == "orig" {
            if settings.lrcOrigOverride, let hex = settings.lrcTagColors["orig"], let custom = Color(hex: hex) {
                return isActive ? custom : custom.opacity(dimmedOpacity)
            }
            return isActive ? activeHexColor : (settings.lrcDimInactive ? inactiveHexColor : Color.white.opacity(0.85))
        }

        if let hex = settings.lrcTagColors[tag], let customColor = Color(hex: hex) {
            return isActive ? customColor : customColor.opacity(dimmedOpacity)
        }

        let fallback = defaultTagColor(for: tag)
        return isActive ? fallback : fallback.opacity(dimmedOpacity)
    }

    // MARK: - Scroll Handling

    private func handleUserDidScroll() {
        if !isUserScrolling {
            withAnimation(.easeInOut(duration: 0.25)) {
                isUserScrolling = true
                showControls = true
            }
        }

        resyncTask?.cancel()
        resyncTask = nil
    }

    // MARK: - Bottom Controls Bar

    private var bottomControlsBar: some View {
        VStack(spacing: 12) {
            // Seek progress bar
            Slider(
                value: Binding(
                    get: {
                        if isDraggingSlider {
                            return sliderFraction
                        }
                        return progress.duration > 0 ? currentTime / progress.duration : 0
                    },
                    set: { newFraction in
                        sliderFraction = newFraction
                    }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    isDraggingSlider = editing
                    if !editing {
                        HapticFeedbackService.shared.impact(style: .medium)
                        playerVM.seek(to: sliderFraction)
                    }
                }
            )
            .tint(.white)
            .padding(.horizontal, 28)

            // Playback controls (Skip Back, Play/Pause, Skip Fwd)
            HStack(spacing: 48) {
                Button {
                    playerVM.playPreviousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 24))
                        .foregroundColor(.white)
                }

                Button {
                    playerVM.togglePlayPause()
                } label: {
                    Image(systemName: playerVM.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.white)
                        .frame(width: 56, height: 56)
                }

                Button {
                    playerVM.skipToNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 24))
                        .foregroundColor(.white)
                }
            }
            .padding(.bottom, 20)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                if shouldApplyOverlayBlur {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .overlay(Color.black.opacity(0.30))
                        .overlay(alignment: .top) {
                            Color.white.opacity(0.12)
                                .frame(height: 0.5)
                        }
                } else {
                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.65)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .animation(.easeInOut(duration: 0.25), value: shouldApplyOverlayBlur)
    }

    // MARK: - Helpers

    /// Updates the currently highlighted lyrics group index for the playback timestamp.
    private func updateActiveLine(_ time: TimeInterval) {
        guard !isSeekingLock else { return }
        guard !groups.isEmpty else { return }

        var foundIndex = -1
        for (i, group) in groups.enumerated() {
            if time >= group.time {
                foundIndex = i
            } else {
                break
            }
        }

        if foundIndex < 0 && !groups.isEmpty {
            foundIndex = 0
        }

        if foundIndex != activeIndex {
            if lastActiveIndex != -1 && foundIndex != lastActiveIndex && !isUserScrolling {
                withAnimation(.easeInOut(duration: 0.35)) {
                    showControls = false
                }
            }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                lastActiveIndex = activeIndex
                activeIndex = foundIndex
            }
        }
    }

    /// Seeks audio playback to the tapped lyrics group timestamp.
    private func seekToGroup(_ group: LyricsGroup, index: Int) {
        guard progress.duration > 0 else { return }
        HapticFeedbackService.shared.selection()

        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            activeIndex = index
            lastActiveIndex = index
            isUserScrolling = false
            showControls = true
        }

        isSeekingLock = true
        resyncTask?.cancel()
        resyncTask = nil

        let fraction = min(max(group.time / progress.duration, 0.0), 1.0)
        playerVM.seek(to: fraction)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            isSeekingLock = false
        }
    }

    /// Rebuilds visible timestamp groups after lyrics or tag settings change.
    private func refreshGroups() {
        let useAdv = LyricsLogicEngine.shouldUseAdvancedMode(lyrics: lines, settings: settings)
        self.useAdvancedMode = useAdv

        if useAdv {
            let built = LyricsLogicEngine.buildGroups(from: lines, settings: settings)
            self.groups = built.groups
        } else {
            let includeTrans = LyricsLogicEngine.isTagEnabled("trans", settings: settings)
            var simpleGroups: [LyricsGroup] = []
            var i = 0
            while i < lines.count {
                let line = lines[i]
                if line.tag == "trans" {
                    i += 1
                    continue
                }
                var pairedLines = [line]
                if includeTrans && (i + 1) < lines.count && lines[i + 1].tag == "trans" {
                    pairedLines.append(lines[i + 1])
                    i += 1
                }
                let nextTime: TimeInterval? = (i + 1) < lines.count ? lines[i + 1].time : nil
                let isInstrumental = pairedLines.allSatisfy {
                    $0.tag == "inst" || ($0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.words.isEmpty)
                }
                simpleGroups.append(LyricsGroup(
                    time: line.time,
                    lines: pairedLines,
                    pauseUntil: isInstrumental ? (line.pauseUntil ?? nextTime) : line.pauseUntil
                ))
                i += 1
            }
            self.groups = simpleGroups
        }
        updateActiveLine(currentTime)
    }

    /// Loads synchronized LRC or embedded unsynchronized lyrics and triggers auto-translation if configured.
    private func loadLyrics(showSpinner: Bool = true) async {
        if showSpinner && lines.isEmpty && unsyncedText == nil {
            isLoadingLyrics = true
        }
        defer { isLoadingLyrics = false }

        // 1. Try dedicated .lrc file if present (simple LRC also loads when lrcMode == "off")
        var parsed: [LyricsLine] = []
        var parsedMeta = LyricsMetadata()
        if let url = track.lyricsURL {
            let res = LyricsParser.parseWithMetadata(url)
            parsed = res.lines
            parsedMeta = res.metadata
        }

        if parsed.isEmpty, let found = LyricsParser.findLyrics(for: track.url) {
            let res = LyricsParser.parseWithMetadata(found)
            parsed = res.lines
            parsedMeta = res.metadata
        }

        self.lyricsMetadata = parsedMeta
        LyricsParser.lastMetadata = parsedMeta

        if !parsed.isEmpty {
            let prepared = LyricsTranslationService.shared.prepareLyrics(for: track, parsed: parsed)
            self.lines = prepared
            self.unsyncedText = nil
            refreshGroups()
            return
        }

        // 2. Check unsynchronized lyrics stored directly on track
        if let unsynced = track.unsyncedLyrics, !unsynced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let prepared = LyricsTranslationService.shared.prepareUnsynced(for: track, text: unsynced)
            self.lines = []
            self.unsyncedText = prepared
            refreshGroups()
            return
        }

        self.lines = []
        self.unsyncedText = nil
        refreshGroups()
    }
}

// MARK: - Karaoke Word Item View

/// Renders an individual word with progressive left-to-right karaoke fill based on playback time.
struct KaraokeWordItemView: View {
    let word: LyricsWord
    let currentTime: TimeInterval
    let isMain: Bool
    let isGroupActive: Bool
    let activeColor: Color
    let inactiveColor: Color

    private var fillProgress: CGFloat {
        guard isGroupActive else { return 0 }
        let start = word.time
        let end = word.endTime ?? (start + 0.3)
        if currentTime >= end { return 1.0 }
        if currentTime <= start { return 0.0 }
        let dur = max(0.01, end - start)
        return CGFloat(min(max((currentTime - start) / dur, 0.0), 1.0))
    }

    var body: some View {
        let font = Font.system(
            size: isMain ? 26 : 16,
            weight: isMain ? .bold : .medium,
            design: .rounded
        )

        ZStack(alignment: .leading) {
            Text(word.text)
                .font(font)
                .foregroundColor(inactiveColor)

            if fillProgress > 0 {
                Text(word.text)
                    .font(font)
                    .foregroundColor(activeColor)
                    .mask(
                        GeometryReader { geo in
                            Rectangle()
                                .frame(width: geo.size.width * fillProgress, alignment: .leading)
                        }
                    )
            }
        }
    }
}

// MARK: - Word Flow Layout

/// Custom wrapping flow layout for word-by-word karaoke lyrics rendering.
struct WordFlowLayout: Layout {
    var spacing: CGFloat = 0
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 0
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
#endif
