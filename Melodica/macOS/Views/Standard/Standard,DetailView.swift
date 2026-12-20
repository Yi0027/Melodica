//
//  Standard,DetailView.swift
//  Right-side detail panel showing current track artwork, metadata, synchronized lyrics, and playback queue for the standard macOS theme.
//

#if os(macOS)
import SwiftUI

/// Displays track artwork with circular visualization, metadata badges, lyrics, and the playback queue.
struct DetailView: View {
    let track: Track?
    let lyrics: [LyricsLine]
    let displayLyrics: String?
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var userScrolled: Bool
    let onLyricTap: ((TimeInterval) -> Void)?
    var onGoToAlbum: ((Track) -> Void)? = nil
    var onGoToArtist: ((String, Track) -> Void)? = nil
    var onGoToGenre: ((String, Track) -> Void)? = nil
    
    @State private var showQueue: Bool = false
    @State private var artworkCache: [URL: Image] = [:]
    @State private var previousArtwork: Image?
    @State private var currentArtwork: Image?
    @State private var loadingTask: Task<Void, Never>?
    @ObservedObject private var theme = SettingsManager.shared
    @ObservedObject private var translationService = LyricsTranslationService.shared
    
    var body: some View {
        VStack(spacing: 0) {
            if let track = track {
                if !lyrics.isEmpty && !showQueue {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button(action: { withAnimation(.easeInOut(duration: 0.25)) { showQueue.toggle() } }) {
                                HStack(spacing: 4) {
                                    Image(systemName: showQueue ? "music.note.list" : "list.bullet")
                                        .font(.system(size: 11))
                                    Text(showQueue ? LocalizedStringKey("track") : LocalizedStringKey("queue"))
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundColor(showQueue ? .accent : .textMuted)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.darkSurface)
                                .cornerRadius(14)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        
                        SplitView(
                            topView: trackInfoView(track: track, compact: true)
                                .frame(minHeight: 300)
                                .padding(.horizontal, 24),
                            bottomView: LyricsView(
                                lyrics: lyrics,
                                progress: playerVM.progress,
                                userScrolled: $userScrolled,
                                trackId: track.id,
                                onTapLine: onLyricTap
                            )
                        )
                    }
                    .transition(.opacity)
                } else if showQueue {
                    queueView
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button(action: { withAnimation(.easeInOut(duration: 0.25)) { showQueue.toggle() } }) {
                                HStack(spacing: 4) {
                                    Image(systemName: showQueue ? "music.note.list" : "list.bullet")
                                        .font(.system(size: 11))
                                    Text(showQueue ? LocalizedStringKey("track") : LocalizedStringKey("queue"))
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundColor(showQueue ? .accent : .textMuted)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.darkSurface)
                                .cornerRadius(14)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        
                        SplitView(
                            topView: trackInfoView(track: track, compact: true)
                                .frame(minHeight: 300)
                                .padding(.horizontal, 24),
                            bottomView: Group {
                                if let unsynced = displayLyrics, !unsynced.isEmpty {
                                    unsyncedLyricsView(unsynced)
                                } else {
                                    noLyricsPlaceholder
                                }
                            }
                        )
                    }
                    .transition(.opacity)
                }
            } else {
                emptyState
            }
        }
        .background(Color.darkBg)
        .animation(.easeInOut(duration: 0.25), value: showQueue)
        .animation(.easeInOut(duration: 0.3), value: track?.id)
    }
    
    private func trackInfoView(track: Track, compact: Bool) -> some View {
        GeometryReader { geo in
            let dynamicSize = min(geo.size.width * 0.9, geo.size.height * 0.7, 1000)
            
            VStack(spacing: compact ? 10 : 24) {
                Spacer()
                
                artworkView(url: track.albumArtURL, size: dynamicSize)
                
                VStack(spacing: compact ? 6 : 10) {
                    Text(track.title)
                        .font(.system(size: compact ? 18 : 20, weight: .bold))
                        .foregroundColor(.textMain)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    
                    let artistSegments = TrackMetadataHelper.splitArtistSegments(track.artist)
                    if !artistSegments.isEmpty {
                        ClickableMetadataSegmentsRow(
                            segments: artistSegments,
                            font: .system(size: compact ? 14 : 15),
                            color: .textMuted,
                            onSelect: onGoToArtist.map { handler in
                                { artistName in handler(artistName, track) }
                            }
                        )
                    } else {
                        Text(track.artist)
                            .font(.system(size: compact ? 14 : 15))
                            .foregroundColor(.textMuted)
                            .lineLimit(1)
                    }

                    if track.hasKnownAlbum {
                        ClickableMetadataText(
                            text: track.album,
                            font: .system(size: compact ? 12 : 13),
                            color: .textMuted.opacity(0.7),
                            lineLimit: 1,
                            onTap: onGoToAlbum.map { handler in
                                { handler(track) }
                            }
                        )
                    }
                    
                    tagsRow(track: track)
                        .padding(.top, 2)
                }
                
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
    
    // Load artwork image asynchronously with cancellation support
    private func loadArtwork(for url: URL?) {
        loadingTask?.cancel()
        previousArtwork = currentArtwork
        
        // Clear cache if more than 10 artworks are stored
        if artworkCache.count > 10 {
            artworkCache.removeAll()
        }
        
        guard let url = url else {
            withAnimation(.easeInOut(duration: 0.4)) {
                currentArtwork = nil
            }
            return
        }
        
        if let cachedImage = artworkCache[url] {
            withAnimation(.easeInOut(duration: 0.4)) {
                currentArtwork = cachedImage
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.previousArtwork = nil
            }
            return
        }
        
        loadingTask = Task {
            if let nsImage = NSImage(contentsOf: url) {
                let image = Image(nsImage: nsImage)
                await MainActor.run {
                    self.artworkCache[url] = image
                    withAnimation(.easeInOut(duration: 0.4)) {
                        self.currentArtwork = image
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.previousArtwork = nil
                    }
                }
            } else {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.4)) {
                        self.currentArtwork = nil
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.previousArtwork = nil
                    }
                }
            }
        }
    }
    
    // Dedicated cached artwork view with circular visualizer overlay
    private func artworkView(url: URL?, size: CGFloat) -> some View {
        let ringMargin: CGFloat = 36
        let ringSize = size + ringMargin * 2
        
        return ZStack {
            // 1. Visualizer rings underneath (visible around the edges)
            CircularVisualizationView(
                color: .accent,
                artworkSize: size,
                baseCornerRadius: 12
            )
            .frame(width: ringSize, height: ringSize)
            .allowsHitTesting(false)
            
            // 2. Artwork layers on top of the rings
            Group {
                if let prevArt = previousArtwork {
                    prevArt
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                
                if let currArt = currentArtwork {
                    currArt
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                
                if previousArtwork == nil && currentArtwork == nil {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.darkSurface)
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: size * 0.3))
                                .foregroundColor(.textMuted.opacity(0.3))
                        )
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            
            // 3. Border stroke around artwork
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.3), radius: 15, y: 8)
        .onAppear { loadArtwork(for: url) }
        .onChange(of: url?.absoluteString ?? "") { loadArtwork(for: url) }
    }
    
    private var queueView: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: { withAnimation(.easeInOut(duration: 0.25)) { showQueue = false } }) {
                    ZStack {
                        Color.white.opacity(0.001)
                            .frame(width: 32, height: 28)
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.textMain)
                    }
                }
                .buttonStyle(.plain)
                
                Text(LocalizedStringKey("queue"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.textMain)
                
                Spacer()
                
                if !playerVM.queue.isEmpty {
                    Button(LocalizedStringKey("clear")) {
                        playerVM.clearQueue()
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.textMuted)
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            
            Divider().background(Color.white.opacity(0.1))
            
            ZStack {
                QueueListRepresentable(
                    items: playerVM.queue,
                    currentQueueItemID: playerVM.currentQueueItemID,
                    rowHeight: 40,
                    onPlayNow: { item in playerVM.playNowFromQueue(item) },
                    onRemove: { item in playerVM.removeQueueItem(item) },
                    onMove: { source, dest in
                        playerVM.moveQueueItems(from: source, to: dest)
                    },
                    onInsertExternal: { ids, index in
                        playerVM.insertTracksIntoQueue(ids: ids, at: index)
                    },
                    configure: { cell, item, isCurrent in
                        var state = TrackCellState()
                        state.showTrackNumber = false
                        state.showRating = false
                        state.isCurrent = isCurrent
                        state.isPlaying = playerVM.isPlaying
                        state.isInQueue = true
                        state.showAddButton = true
                        state.addButtonStyle = .remove
                        state.showFavoriteButton = false
                        state.onAdd = { playerVM.removeQueueItem(item) }
                        state.onFavorite = nil
                        cell.configure(with: item.track, state: state)
                    }
                )

                if playerVM.queue.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 32))
                            .foregroundColor(.textMuted.opacity(0.3))
                        Text(LocalizedStringKey("queue_empty"))
                            .font(.system(size: 14))
                            .foregroundColor(.textMuted.opacity(0.5))
                        Text(LocalizedStringKey("add_to_queue_hint"))
                            .font(.system(size: 11))
                            .foregroundColor(.textMuted.opacity(0.35))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }
        }
        .background(Color.darkBg)
          
        }
    
    private func tagsRow(track: Track) -> some View {
        let hasRG = track.replayGain != nil || track.replayGainAlbum != nil
        
        let rgInfo: (label: String, value: Float)? = {
            guard hasRG else { return nil }
            guard SettingsManager.shared.rgMode != "off" else { return ("RG", 0) }
            
            switch SettingsManager.shared.rgMode {
            case "track":
                if let rg = track.replayGain { return ("RG", rg) }
                if let rg = track.replayGainAlbum { return ("RG", rg) }
            case "album":
                if let rg = track.replayGainAlbum { return ("RG Album", rg) }
                if let rg = track.replayGain { return ("RG", rg) }
            default:
                break
            }
            return nil
        }()
        
        return HStack(spacing: 8) {
            if let genre = track.genre, !genre.isEmpty {
                let genreSegments = TrackMetadataHelper.splitGenreSegments(genre)
                ClickableMetadataSegmentsRow(
                    segments: genreSegments,
                    font: .system(size: 11),
                    color: .textMuted.opacity(0.6),
                    onSelect: onGoToGenre.map { handler in
                        { genreName in handler(genreName, track) }
                    }
                )
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.darkSurface).cornerRadius(10)
            }
            if let year = track.year {
                Text(String(year))
                    .font(.system(size: 11))
                    .foregroundColor(.textMuted.opacity(0.6))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.darkSurface).cornerRadius(10)
            }
            if let rg = rgInfo {
                if rg.value == 0 {
                    Text("RG: Off")
                        .font(.system(size: 10))
                        .foregroundColor(.textMuted.opacity(0.5))
                } else {
                    Text("\(rg.label): \(String(format: "%.1f", rg.value)) dB")
                        .font(.system(size: 10))
                        .foregroundColor(.textMuted.opacity(0.5))
                }
            }
        }
    }
    
    private func unsyncedLyricsView(_ text: String) -> some View {
        VStack(spacing: 0) {
            if let unresolved = translationService.unresolvedRequest, unresolved.track.id == track?.id {
                LyricsLanguageDetectionPopupView(request: unresolved, isLiquidGlass: false)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(LocalizedStringKey("lyrics"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.textMuted.opacity(0.5))
                        .padding(.bottom, 8)
                    Text(text)
                        .font(.system(size: 14))
                        .foregroundColor(.textMuted)
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(24)
            }
        }
    }
    
    private var noLyricsPlaceholder: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "text.bubble")
                .font(.system(size: 32))
                .foregroundColor(.textMuted.opacity(0.4))
            Text(LocalizedStringKey("no_lyrics"))
                .font(.system(size: 13))
                .foregroundColor(.textMuted.opacity(0.5))
            Spacer()
        }
    }
    
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.quarternote.3")
                .font(.system(size: 56, weight: .thin))
                .foregroundColor(.textMuted.opacity(0.35))
            Text(LocalizedStringKey("melodica"))
                .font(.system(size: 22, weight: .light))
                .foregroundColor(.textMuted.opacity(0.5))
            Text(LocalizedStringKey("select_track"))
                .font(.system(size: 13))
                .foregroundColor(.textMuted.opacity(0.4))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Custom Draggable Splitter with Accent Color

/// Vertical split container with a draggable divider handle between top and bottom views.
struct SplitView<Top: View, Bottom: View>: View {
    let topView: Top
    let bottomView: Bottom
    
    @State private var topFraction: CGFloat = 0.5
    
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                topView
                    .frame(height: max(geo.size.height * topFraction, 1))
                    .padding(.bottom, 6)
                    .clipShape(Rectangle())
                
                SplitterHandle(accentColor: SettingsManager.shared.accentNSColor)
                    .frame(height: 16)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .padding(.vertical, -6)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let newFraction = topFraction + value.translation.height / geo.size.height
                                topFraction = min(max(newFraction, 0.05), 0.85)
                                NotificationCenter.default.post(name: .splitterDidResize, object: nil)
                            }
                    )
                
                bottomView
                    .frame(maxHeight: .infinity)
                    .padding(.top, 6)
                    .clipShape(Rectangle())
            }
        }
    }
}
// MARK: - Splitter Handle with NSTrackingArea and Dynamic Accent Color

/// `NSViewRepresentable` wrapping `SplitterHandleView` for resize cursor feedback.
struct SplitterHandle: NSViewRepresentable {
    let accentColor: NSColor
    
    func makeNSView(context: Context) -> SplitterHandleView {
        let view = SplitterHandleView()
        view.updateAccentColor(accentColor)
        return view
    }
    
    func updateNSView(_ nsView: SplitterHandleView, context: Context) {
        nsView.updateAccentColor(accentColor)
    }
}

final class SplitterHandleView: NSView {
    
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
        // Initial color — updated via `updateAccentColor`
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
        let handleHeight: CGFloat = 4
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
