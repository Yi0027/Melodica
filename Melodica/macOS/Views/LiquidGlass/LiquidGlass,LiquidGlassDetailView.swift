//
//  LiquidGlass,LiquidGlassDetailView.swift
//  Right-side detail panel showing current track artwork, metadata, synchronized lyrics, and playback queue in Liquid Glass style.
//

#if os(macOS)
import SwiftUI
import AppKit
import Translation

/// Resizable right panel displaying artwork with circular visualizer, track metadata, lyrics, and the playback queue.
@available(macOS 26.0, *)
struct LiquidGlassDetailView: View {
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var selectedTrackID: UUID?
    var onGoToAlbum: ((Track) -> Void)? = nil
    var onGoToArtist: ((String, Track) -> Void)? = nil
    var onGoToGenre: ((String, Track) -> Void)? = nil
    
    @State private var showHeader = true
    @State private var lyrics: [LyricsLine] = []
    @ObservedObject private var translationService = LyricsTranslationService.shared
    @State private var displayLyrics: String?
    @State private var userScrolled = false
    @State private var topFraction: CGFloat = 0.5
    @State private var showQueue = false
    @State private var isHovering = false
    @State private var hideButtonTask: Task<Void, Never>?
    @State private var currentArtwork: Image?
    @State private var previousArtwork: Image?
    @State private var artworkTask: Task<Void, Never>?
    
    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if showQueue {
                    queueView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(NSColor.windowBackgroundColor))
                } else if playerVM.currentTrack == nil {
                    VStack(spacing: 8) {
                        Spacer()

                        Image(systemName: "music.note.list")
                            .font(.system(size: 32, weight: .thin))
                            .foregroundColor(.secondary.opacity(0.5))

                        Text(LocalizedStringKey("open_folder_and_play"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)

                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(NSColor.windowBackgroundColor))
                } else {
                    GeometryReader { geo in
                        VStack(spacing: 0) {
                            if showHeader {
                                headerView
                                    .frame(height: max(geo.size.height * topFraction, 150))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 6)
                                    .clipShape(Rectangle())
                                    .background(Color(NSColor.windowBackgroundColor))
                            }

                            if showHeader, playerVM.currentTrack != nil {
                                LiquidGlassSplitterHandle()
                                    .frame(height: 16)
                                    .frame(maxWidth: .infinity)
                                    .contentShape(Rectangle())
                                    .padding(.vertical, -6)
                                    .background(Color(NSColor.windowBackgroundColor))
                                    .gesture(
                                        DragGesture()
                                            .onChanged { value in
                                                topFraction = min(max(topFraction + value.translation.height / geo.size.height, 0.05), 0.85)
                                            }
                                    )
                            }

                            lyricsView
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(.horizontal, 12)
                                .padding(.top, showHeader ? 6 : 0)
                                .clipShape(Rectangle())
                                .background(Color(NSColor.windowBackgroundColor))
                        }
                    }
                }
            }

            // Button is always on top, with proper hover handling
            if !showQueue {
                VStack {
                    HStack {
                        Spacer()

                        Button(action: {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                showHeader.toggle()
                            }
                        }) {
                            Image(systemName: showHeader ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .padding(5)
                                .macOSLiquidGlass(.controls, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .opacity(isHovering ? 1 : 0) // Smooth show/hide
                        .animation(.easeInOut(duration: 0.2), value: isHovering)
                    }
                    .padding(.horizontal, 15)
                    .padding(.top, 15)

                    Spacer()
                }
                .allowsHitTesting(isHovering) // Allow clicks only when hovering
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onHover { hovering in
            handleHover(hovering)
        }
        .onAppear { updateLyrics() }
        .onChange(of: playerVM.currentTrack) {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                updateLyrics()
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: playerVM.currentTrack?.id)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: playerVM.isPlaying)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ToggleQueue"))) { _ in
            withAnimation(.easeInOut(duration: 0.25)) {
                showQueue.toggle()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lyricsDidAutoTranslate)) { notif in
            if let notifTrack = notif.userInfo?["track"] as? Track,
               let newLyrics = notif.userInfo?["lyrics"] as? [LyricsLine],
               isTrackMatching(current: playerVM.currentTrack, notifTrack: notifTrack) {
                self.lyrics = newLyrics
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .unsyncedLyricsDidAutoTranslate)) { notif in
            if let notifTrack = notif.userInfo?["track"] as? Track,
               let newText = notif.userInfo?["unsyncedLyrics"] as? String,
               isTrackMatching(current: playerVM.currentTrack, notifTrack: notifTrack) {
                self.displayLyrics = newText
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("lrcSettingsChanged"))) { _ in
            updateLyrics()
        }

    }
    
    private func handleHover(_ hovering: Bool) {
        hideButtonTask?.cancel()

        if hovering {
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = true
            }
        } else {
            hideButtonTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    isHovering = false
                }
            }
        }
    }
    
    // MARK: - Queue
    
    private var queueView: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: { withAnimation(.easeInOut(duration: 0.25)) { showQueue = false } }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14))
                        .foregroundColor(.primary)
                }
                .buttonStyle(.plain)
                
                Text(LocalizedStringKey("queue"))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.primary)
                
                Spacer()
                
                if !playerVM.queue.isEmpty {
                    Button(LocalizedStringKey("clear")) {
                        playerVM.clearQueue()
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            
            ZStack {
                LiquidGlassQueueListRepresentable(
                    items: playerVM.queue,
                    currentQueueItemID: playerVM.currentQueueItemID,
                    rowHeight: 44,
                    onPlayNow: { item in playerVM.playNowFromQueue(item) },
                    onRemove: { item in playerVM.removeQueueItem(item) },
                    onMove: { source, dest in
                        playerVM.moveQueueItems(from: source, to: dest)
                    },
                    onInsertExternal: { ids, index in
                        playerVM.insertTracksIntoQueue(ids: ids, at: index)
                    },
                    configure: { cell, item, isCurrent in
                        cell.configure(
                            track: item.track,
                            isCurrent: isCurrent,
                            isPlaying: playerVM.isPlaying,
                            isEven: false,
                            isFavorite: playerVM.isFavorite(item.track),
                            showRating: false,
                            showRemoveButton: true,
                            onFavorite: { playerVM.toggleFavorite(item.track) },
                            onRemove: { playerVM.removeQueueItem(item) }
                        )
                    }
                )

                if playerVM.queue.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "list.bullet")
                            .font(.system(size: 24))
                            .foregroundColor(.secondary.opacity(0.3))
                        Text(LocalizedStringKey("queue_empty"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary.opacity(0.5))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }
        }
    }
    
    // MARK: - Header (Artwork with Rings)
    
    private var headerView: some View {
        GeometryReader { geo in
            let dynamicSize = min(geo.size.width * 0.9, geo.size.height * 0.7, 1000)
            let ringMargin: CGFloat = 36
            let ringSize = dynamicSize + ringMargin * 2
            
            VStack(spacing: 6) {
                Spacer()
                
                if let track = playerVM.currentTrack {
                    ZStack {
                        LiquidGlassCircularVisualizationView(
                            color: Color.accentColor,
                            artworkSize: dynamicSize,
                            baseCornerRadius: 8
                        )
                        .frame(width: ringSize, height: ringSize)
                        .allowsHitTesting(false)
                        
                        artworkImage(for: track.albumArtURL)
                            .frame(width: dynamicSize, height: dynamicSize)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(width: dynamicSize, height: dynamicSize)
                    
                    Text(track.title)
                        .font(.system(size: 13, weight: .bold))
                        .multilineTextAlignment(.center)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    
                    let artistSegments = TrackMetadataHelper.splitArtistSegments(track.artist)
                    if !artistSegments.isEmpty {
                        ClickableMetadataSegmentsRow(
                            segments: artistSegments,
                            font: .system(size: 11),
                            color: .secondary,
                            onSelect: onGoToArtist.map { handler in
                                { artistName in handler(artistName, track) }
                            }
                        )
                    } else {
                        Text(track.artist)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if track.hasKnownAlbum {
                        ClickableMetadataText(
                            text: track.album,
                            font: .system(size: 10),
                            color: .secondary.opacity(0.7),
                            lineLimit: 1,
                            onTap: onGoToAlbum.map { handler in
                                { handler(track) }
                            }
                        )
                    }

                    HStack(spacing: 6) {
                        if let genre = track.genre, !genre.isEmpty {
                            let genreSegments = TrackMetadataHelper.splitGenreSegments(genre)
                            ClickableMetadataSegmentsRow(
                                segments: genreSegments,
                                font: .system(size: 10),
                                color: .secondary,
                                onSelect: onGoToGenre.map { handler in
                                    { genreName in handler(genreName, track) }
                                }
                            )
                        }
                        if let year = track.year {
                            if let genre = track.genre, !genre.isEmpty {
                                Text("•")
                                    .foregroundColor(.secondary.opacity(0.5))
                            }
                            Text(String(year))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .macOSLiquidGlass(.controls, in: RoundedRectangle(cornerRadius: 20))
                    if let rg = track.replayGain {
                        Text("RG: \(String(format: "%.1f", rg)) dB")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                }
                
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
    
    // MARK: - Bottom section (Lyrics)
    
    private var lyricsView: some View {
        Group {
            if let track = playerVM.currentTrack {
                if !lyrics.isEmpty {
                    LiquidGlassLyricsView(
                        lyrics: lyrics,
                        progress: playerVM.progress,
                        userScrolled: $userScrolled,
                        trackId: track.id,
                        onTapLine: { time in
                            let fraction = time / (playerVM.progress.duration > 0 ? playerVM.progress.duration : 1)
                            playerVM.seek(to: fraction)
                        }
                    )
                    .id(track.id)
                } else if let unsynced = displayLyrics, !unsynced.isEmpty {
                    VStack(spacing: 0) {
                        if let unresolved = translationService.unresolvedRequest, unresolved.track.id == track.id {
                            LyricsLanguageDetectionPopupView(request: unresolved, isLiquidGlass: true)
                        }
                        ScrollView {
                            Text(unsynced)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(LocalizedStringKey("no_lyrics"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.5))
                        .frame(maxHeight: .infinity)
                }
            }
        }
    }
    @ViewBuilder
    private func artworkImage(for url: URL?) -> some View {
        ZStack {
            if let previousArtwork {
                previousArtwork
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }

            if let currentArtwork {
                currentArtwork
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            }

            if previousArtwork == nil && currentArtwork == nil {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary.opacity(0.3))
                    )
            }
        }
        .task(id: url) {
            await loadArtwork(url)
        }
    }

    private func loadArtwork(_ url: URL?) async {
        previousArtwork = currentArtwork
        currentArtwork = nil

        guard let url else {
            withAnimation(.easeInOut(duration: 0.3)) {
                previousArtwork = nil
            }
            return
        }

        if Task.isCancelled { return }

        guard let nsImage = NSImage(contentsOf: url) else { return }

        if Task.isCancelled { return }

        let image = Image(nsImage: nsImage)

        withAnimation(.easeInOut(duration: 0.35)) {
            self.currentArtwork = image
            self.previousArtwork = nil
        }
    }
    
    private func isTrackMatching(current: Track?, notifTrack: Track) -> Bool {
        guard let current = current else { return false }
        if current.id == notifTrack.id { return true }
        if current.url == notifTrack.url {
            if current.cueStartTime != nil || notifTrack.cueStartTime != nil {
                return current.cueStartTime == notifTrack.cueStartTime
            }
            return true
        }
        return false
    }

    private func updateLyrics() {
        if LyricsTranslationService.shared.unresolvedRequest?.track.id != playerVM.currentTrack?.id {
            LyricsTranslationService.shared.dismissUnresolved()
        }
        guard let track = playerVM.currentTrack else {
            lyrics = []
            displayLyrics = nil
            return
        }
        
        if let lrcURL = track.lyricsURL {
            let parsed = LyricsParser.parse(lrcURL)
            if !parsed.isEmpty {
                lyrics = LyricsTranslationService.shared.prepareLyrics(for: track, parsed: parsed)
                displayLyrics = nil
                return
            }
        }
        
        if let unsynced = track.unsyncedLyrics, !unsynced.isEmpty {
            lyrics = []
            displayLyrics = LyricsTranslationService.shared.prepareUnsynced(for: track, text: unsynced)
            return
        }
        
        lyrics = []
        displayLyrics = nil
    }
}

// MARK: - Splitter

struct LiquidGlassSplitterHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> LiquidGlassSplitterHandleView {
        let view = LiquidGlassSplitterHandleView()
        view.updateAccentColor(NSColor.controlAccentColor)
        return view
    }
    
    func updateNSView(_ nsView: LiquidGlassSplitterHandleView, context: Context) {
        nsView.updateAccentColor(NSColor.controlAccentColor)
    }
}

final class LiquidGlassSplitterHandleView: NSView {
    private var trackingArea: NSTrackingArea?
    private weak var handleLayer: CALayer?
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayer()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupLayer() {
        layer?.backgroundColor = NSColor.clear.cgColor
        
        let handleLayer = CALayer()
        handleLayer.cornerRadius = 2
        handleLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor
        layer?.addSublayer(handleLayer)
        self.handleLayer = handleLayer
    }
    
    func updateAccentColor(_ color: NSColor) {
        handleLayer?.backgroundColor = color.withAlphaComponent(0.5).cgColor
    }
    
    override func layout() {
        super.layout()
        let inset: CGFloat = 20
        let handleHeight: CGFloat = 2
        let handleY = (bounds.height - handleHeight) / 2
        handleLayer?.frame = CGRect(
            x: inset,
            y: handleY,
            width: bounds.width - inset * 2,
            height: handleHeight
        )
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeAlways,
            .enabledDuringMouseDrag
        ]
        
        let area = NSTrackingArea(
            rect: bounds,
            options: options,
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }
    
    override func mouseEntered(with event: NSEvent) {
        NSCursor.resizeUpDown.push()
    }
    
    override func mouseExited(with event: NSEvent) {
        NSCursor.pop()
    }
    
    override func mouseMoved(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        if bounds.contains(localPoint) {
            NSCursor.resizeUpDown.push()
        }
    }
    
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }
}

#endif
