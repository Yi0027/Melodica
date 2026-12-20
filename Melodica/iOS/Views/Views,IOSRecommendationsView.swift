// Views,IOSRecommendationsView.swift
// Personalized music recommendations view for iOS with Mixed For You carousel and thematic sections.

#if os(iOS)
import SwiftUI

/// Displays personalized track recommendation carousels and collection sections on iOS.
struct IOSRecommendationsView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var isScrolledDown: Bool

    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var sections: [RecommendationSection] = []
    @State private var mixedItems: [RecommendationItem] = []
    @State private var isLoading: Bool = false
    @State private var selectedSection: RecommendationSection? = nil
    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var pushedTarget: IOSCollectionTarget? = nil
    @State private var visibleAnchorIDs: Set<String> = []
    @State private var didRestoreScroll: Bool = false

    private let scrollKey = "recommendations"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Color.clear
                        .frame(height: 1)
                        .id("rec_top")
                        .onAppear {
                            visibleAnchorIDs.insert("rec_top")
                            ScrollPositionManager.shared.save(key: scrollKey, id: "rec_top")
                        }
                        .onDisappear {
                            visibleAnchorIDs.remove("rec_top")
                        }

                    // Top Action Bar
                    if settings.trackStatisticsEnabled {
                        HStack {
                            Spacer()

                            if isLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(theme.accentColor)
                                    .padding(.trailing, 4)
                            } else {
                                Button {
                                    loadRecommendations()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.clockwise")
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(NSLocalizedString("refresh", comment: "Refresh"))
                                            .font(.system(size: 13, weight: .medium))
                                    }
                                    .foregroundColor(theme.accentColor)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(theme.accentColor.opacity(0.12))
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if !settings.trackStatisticsEnabled {
                        disabledStateView
                    } else if isLoading && mixedItems.isEmpty && sections.isEmpty {
                        loadingStateView
                    } else if mixedItems.isEmpty && sections.isEmpty {
                        emptyStateView
                    } else {
                        // 1. Mixed For You Section
                        if !mixedItems.isEmpty {
                            mixedFeedSection
                                .id("rec_mixed")
                                .onAppear {
                                    visibleAnchorIDs.insert("rec_mixed")
                                    ScrollPositionManager.shared.save(key: scrollKey, id: "rec_mixed")
                                }
                                .onDisappear {
                                    visibleAnchorIDs.remove("rec_mixed")
                                }
                        }

                        // 2. Sections List
                        if !sections.isEmpty {
                            sectionsList
                        }
                    }
                }
                .padding(.top, 112)
                .padding(.bottom, 78)
            }
            .refreshable {
                await loadRecommendationsAsync()
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onAppear {
                if settings.trackStatisticsEnabled && sections.isEmpty && mixedItems.isEmpty {
                    loadRecommendations()
                }
                if !didRestoreScroll,
                   let savedID = ScrollPositionManager.shared.get(key: scrollKey),
                   savedID != "rec_top" {
                    didRestoreScroll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        proxy.scrollTo(savedID, anchor: .top)
                    }
                }
            }
            .onChange(of: settings.trackStatisticsEnabled) { _, enabled in
                if enabled {
                    loadRecommendations()
                }
            }
            .onChange(of: libraryVM.tracks.count) { _, _ in
                if settings.trackStatisticsEnabled {
                    loadRecommendations()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .recommendationsDidUpdate)) { _ in
                if settings.trackStatisticsEnabled {
                    loadRecommendations()
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { selectedSection != nil },
                set: { if !$0 { selectedSection = nil } }
            )) {
                if let section = selectedSection {
                    IOSRecommendationSectionDetailView(
                        section: section,
                        libraryVM: libraryVM,
                        playerVM: playerVM
                    )
                }
            }
            .navigationDestination(item: $pushedTarget) { target in
                IOSAlbumDetailView(
                    source: target.source,
                    highlightTrackID: target.highlightTrackID,
                    libraryVM: libraryVM,
                    playerVM: playerVM
                )
                .id(target.id)
            }
            .sheet(item: $editingTrack) { track in
                IOSTagEditorSheet(track: track, libraryVM: libraryVM, playerVM: playerVM)
            }
            .sheet(item: $playlistPickerTrack) { track in
                IOSPlaylistPickerSheet(track: track, libraryVM: libraryVM)
            }
        }
    }

    // MARK: - Mixed Feed Section

    private var mixedFeedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.accentColor)

                Text(NSLocalizedString("rec_mixed", comment: "Mixed for You"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color(uiColor: .label))

                Spacer()

                Button {
                    let tracks = mixedItems.map { $0.track }
                    if let first = tracks.first {
                        playerVM.startPlayback(track: first, from: tracks, contextID: "rec_mixed")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12))
                        Text(NSLocalizedString("play", comment: "Play"))
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(theme.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(theme.accentColor.opacity(0.12))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(mixedItems) { item in
                        mixedItemCard(item: item)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
        }
    }

    private func mixedItemCard(item: RecommendationItem) -> some View {
        Button {
            let tracks = mixedItems.map { $0.track }
            playerVM.startPlayback(track: item.track, from: tracks, contextID: "rec_mixed")
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    let artURL = item.track.thumbURL(size: "400") ?? item.track.thumbURL(size: "84") ?? item.track.albumArtURL
                    IOSArtworkView(
                        artURL: artURL,
                        trackURL: item.track.url,
                        size: 140,
                        cornerRadius: 14
                    )

                    if playerVM.currentTrack?.id == item.track.id && playerVM.isPlaying {
                        ZStack {
                            Circle()
                                .fill(theme.accentColor)
                                .frame(width: 32, height: 32)
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .padding(8)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.track.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                        .lineLimit(1)

                    Text(item.track.artist)
                        .font(.system(size: 12))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)

                    if !item.reason.isEmpty {
                        Text(item.reason)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(theme.accentColor)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                    }
                }
                .frame(width: 140, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            IOSTrackMenuContent(
                track: item.track,
                playerVM: playerVM,
                libraryVM: libraryVM,
                onGoToAlbum: { albumTitle, trackID in
                    openAlbum(named: albumTitle, highlightTrackID: trackID)
                },
                onGoToArtist: { artistName in
                    openArtist(named: artistName)
                },
                onGoToGenre: { genreName in
                    openGenre(named: genreName)
                },
                onEditTags: { t in editingTrack = t },
                onAddToPlaylist: { t in playlistPickerTrack = t },
                onCheckBitrate: { t in IOSBitrateScanCoordinator.shared.enqueue(tracks: [t]) }
            )
        }
    }

    // MARK: - Sections List

    private var sectionsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NSLocalizedString("collections", comment: "Collections"))
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(Color(uiColor: .label))
                .padding(.horizontal, 16)

            let orderedIDs = sections.map { "sec_\($0.id)" }
            VStack(spacing: 10) {
                ForEach(sections) { section in
                    let secID = "sec_\(section.id)"
                    sectionRow(section: section)
                        .id(secID)
                        .onAppear {
                            visibleAnchorIDs.insert(secID)
                            if let first = orderedIDs.first(where: { visibleAnchorIDs.contains($0) }) {
                                ScrollPositionManager.shared.save(key: scrollKey, id: first)
                            }
                        }
                        .onDisappear {
                            visibleAnchorIDs.remove(secID)
                        }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func sectionReason(for section: RecommendationSection) -> String {
        switch section.type {
        case .timeOfDay, .weekday:
            return section.items.first?.reason ?? ""
        default:
            return ""
        }
    }

    private func sectionRow(section: RecommendationSection) -> some View {
        let contextHint = sectionReason(for: section)
        return Button {
            selectedSection = section
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    if let firstTrack = section.items.first?.track {
                        let artURL = firstTrack.thumbURL(size: "400") ?? firstTrack.thumbURL(size: "84") ?? firstTrack.albumArtURL
                        IOSArtworkView(
                            artURL: artURL,
                            trackURL: firstTrack.url,
                            size: 54,
                            cornerRadius: 12
                        )
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(
                                colors: [theme.accentColor.opacity(0.8), theme.accentColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                            .frame(width: 54, height: 54)

                        Image(systemName: section.type.icon)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundColor(.white)
                    }

                    ZStack {
                        Circle()
                            .fill(Color(uiColor: .systemBackground))
                            .frame(width: 22, height: 22)
                        Image(systemName: section.type.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                    }
                    .offset(x: 20, y: 20)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(section.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                        .lineLimit(1)

                    if !contextHint.isEmpty {
                        Text(contextHint)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.accentColor)
                            .lineLimit(1)
                    }

                    let countFormat = NSLocalizedString("tracks_count", comment: "%d tracks")
                    Text(String(format: countFormat, section.items.count))
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: .secondaryLabel))

                    let sampleArtists = Array(Set(section.items.prefix(4).map { $0.track.artist })).joined(separator: ", ")
                    if !sampleArtists.isEmpty {
                        Text(sampleArtists)
                            .font(.system(size: 11))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    let tracks = section.items.map { $0.track }
                    if let first = tracks.first {
                        playerVM.startPlayback(
                            track: first,
                            from: tracks,
                            contextID: "rec_section:\(section.id)"
                        )
                    }
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 28))
                        .foregroundColor(theme.accentColor)
                }
                .buttonStyle(.plain)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(uiColor: .tertiaryLabel))
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - State Views

    private var disabledStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 52))
                .foregroundColor(theme.accentColor.opacity(0.8))
                .padding(.top, 40)

            Text(NSLocalizedString("recommendations", comment: "Recommendations"))
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(Color(uiColor: .label))

            Text(NSLocalizedString("recommendations_hint", comment: ""))
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                settings.setTrackStatisticsEnabled(true)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                    Text(NSLocalizedString("enable_recommendations", comment: "Enable Recommendations"))
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(theme.accentColor)
                .foregroundColor(.white)
                .clipShape(Capsule())
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var loadingStateView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(theme.accentColor)
                .padding(.top, 50)

            Text(LocalizedStringKey("analyzing_listening_habits"))
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: .secondaryLabel))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.note.list")
                .font(.system(size: 48))
                .foregroundColor(Color(uiColor: .secondaryLabel).opacity(0.5))
                .padding(.top, 50)

            Text(NSLocalizedString("no_recommendations_yet", comment: "No recommendations yet"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Color(uiColor: .label))

            Text(NSLocalizedString("listen_to_generate_recommendations", comment: "Listen to music to generate recommendations"))
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    // MARK: - Navigation Helpers

    private func openAlbum(named albumTitle: String, highlightTrackID: UUID? = nil) {
        let clean = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        pushedTarget = IOSCollectionTarget(source: .album(clean), highlightTrackID: highlightTrackID)
    }

    private func openArtist(named artistName: String) {
        let clean = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .artist(clean))
    }

    private func openGenre(named genreName: String) {
        let clean = genreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .genre(clean))
    }

    // MARK: - Loader

    /// Computes personalized recommendations asynchronously from the current library and favorites.
    private func loadRecommendations() {
        guard !isLoading else { return }
        isLoading = true

        let tracks = libraryVM.tracks
        let favoriteIDs = Set(playerVM.favorites.map { $0.id })

        Task {
            let result = await RecommendationService.shared.buildAll(
                from: tracks,
                favoriteTrackIDs: favoriteIDs,
                mixedLimit: 1000
            )
            await MainActor.run {
                self.sections = result.sections
                self.mixedItems = result.mixed
                self.isLoading = false
            }
        }
    }

    /// Refreshes personalized recommendations for pull-to-refresh.
    private func loadRecommendationsAsync() async {
        let tracks = libraryVM.tracks
        let result = await RecommendationService.shared.buildAll(
            from: tracks,
            favoriteTrackIDs: Set(playerVM.favorites.map { $0.id }),
            mixedLimit: 1000
        )
        await MainActor.run {
            self.sections = result.sections
            self.mixedItems = result.mixed
        }
    }
}

// MARK: - Detail View for a Recommendation Section

/// Displays the full track list, swipe actions, multi-select controls, and explanation badges for a selected recommendation category.
struct IOSRecommendationSectionDetailView: View {
    let section: RecommendationSection
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel

    @EnvironmentObject private var multiSelect: IOSMultiSelectController
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var pushedTarget: IOSCollectionTarget? = nil
    @State private var visibleTrackIDs: Set<String> = []
    @State private var didRestoreScroll: Bool = false

    private var contextID: String {
        "rec_section:\(section.id)"
    }

    private var scrollKey: String {
        "rec_section_\(section.id)"
    }

    private var tracks: [Track] {
        section.items.map { $0.track }
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                // Hero Header
                Section {
                    VStack(spacing: 12) {
                        ZStack {
                            if let firstTrack = section.items.first?.track {
                                let artURL = firstTrack.thumbURL(size: "400") ?? firstTrack.thumbURL(size: "84") ?? firstTrack.albumArtURL
                                IOSArtworkView(
                                    artURL: artURL,
                                    trackURL: firstTrack.url,
                                    size: 96,
                                    cornerRadius: 20,
                                    showShadow: true
                                )
                            } else {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(LinearGradient(
                                        colors: [theme.accentColor.opacity(0.85), theme.accentColor],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ))
                                    .frame(width: 96, height: 96)

                                Image(systemName: section.type.icon)
                                    .font(.system(size: 44, weight: .medium))
                                    .foregroundColor(.white)
                            }
                        }

                        Text(section.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(Color(uiColor: .label))
                            .multilineTextAlignment(.center)

                        let countFormat = NSLocalizedString("tracks_count", comment: "%d tracks")
                        Text(String(format: countFormat, tracks.count))
                            .font(.system(size: 14))
                            .foregroundColor(Color(uiColor: .secondaryLabel))

                        HStack(spacing: 12) {
                            Button {
                                if let first = tracks.first {
                                    playerVM.startPlayback(track: first, from: tracks, contextID: contextID)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill")
                                    Text(NSLocalizedString("play", comment: "Play"))
                                }
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.accentColor)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.borderless)
                            .disabled(tracks.isEmpty)

                            Button {
                                if let random = tracks.randomElement() {
                                    let shuffled = tracks.shuffled()
                                    playerVM.startPlayback(track: random, from: shuffled, contextID: contextID)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "shuffle")
                                    Text(LocalizedStringKey("shuffle"))
                                }
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.accentColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.accentColor.opacity(0.12))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.borderless)
                            .disabled(tracks.isEmpty)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }

                // Multi-select header bar
                if multiSelect.isActive {
                    Section {
                        IOSSelectionHeaderBar(
                            selectedCount: multiSelect.selectedIDs.count,
                            totalCount: tracks.count,
                            onToggleSelectAll: {
                                multiSelect.toggleSelectAll()
                            },
                            onDone: {
                                multiSelect.end()
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                // Track List
                Section {
                    let orderedIDs = section.items.map { $0.track.id.uuidString }
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                        let rowID = item.track.id.uuidString
                        VStack(spacing: 0) {
                            IOSTrackRowView(
                                track: item.track,
                                index: index,
                                albumArtist: nil,
                                isAlbumContext: false,
                                contextID: contextID,
                                isSelectionMode: multiSelect.isActive,
                                isSelected: multiSelect.selectedIDs.contains(item.track.id),
                                onToggleSelect: {
                                    multiSelect.toggle(item.track)
                                },
                                playerVM: playerVM,
                                libraryVM: libraryVM,
                                onPlay: {
                                    playerVM.startPlayback(track: item.track, from: tracks, contextID: contextID)
                                },
                                onGoToAlbum: { albumTitle, trackID in
                                    openAlbum(named: albumTitle, highlightTrackID: trackID)
                                },
                                onGoToArtist: { artistName in
                                    openArtist(named: artistName)
                                },
                                onGoToGenre: { genreName in
                                    openGenre(named: genreName)
                                },
                                onEditTags: { t in editingTrack = t },
                                onAddToPlaylist: { t in playlistPickerTrack = t },
                                onCheckBitrate: { t in IOSBitrateScanCoordinator.shared.enqueue(tracks: [t]) }
                            )

                            if !item.reason.isEmpty {
                                HStack {
                                    Text(item.reason)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(theme.accentColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(theme.accentColor.opacity(0.1))
                                        .clipShape(Capsule())
                                    Spacer()
                                }
                                .padding(.leading, 56)
                                .padding(.bottom, 6)
                            }

                            if index < section.items.count - 1 {
                                Rectangle()
                                    .fill(Color(uiColor: .separator).opacity(0.35))
                                    .frame(height: 0.5)
                                    .padding(.leading, 64)
                            }
                        }
                        .id(rowID)
                        .onAppear {
                            visibleTrackIDs.insert(rowID)
                            if let firstVisible = orderedIDs.first(where: { visibleTrackIDs.contains($0) }) {
                                ScrollPositionManager.shared.save(key: scrollKey, id: firstVisible)
                            }
                        }
                        .onDisappear {
                            visibleTrackIDs.remove(rowID)
                            if let firstVisible = orderedIDs.first(where: { visibleTrackIDs.contains($0) }) {
                                ScrollPositionManager.shared.save(key: scrollKey, id: firstVisible)
                            }
                        }
                        .iosTrackSwipeActions(
                            track: item.track,
                            playerVM: playerVM,
                            isSelectionMode: multiSelect.isActive
                        )
                        .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    Color.clear
                        .frame(height: 78)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .reportImmersiveScroll()
            .onAppear {
                if !didRestoreScroll,
                   let savedID = ScrollPositionManager.shared.get(key: scrollKey) {
                    didRestoreScroll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        proxy.scrollTo(savedID, anchor: .top)
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if multiSelect.isActive {
                multiSelect.end()
            }
        }
        .toolbar {
            if !tracks.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            multiSelect.begin(tracks: tracks)
                        } label: {
                            Label(NSLocalizedString("select", comment: "Select"), systemImage: "checkmark.circle")
                        }

                        Button {
                            IOSBitrateScanCoordinator.shared.enqueue(tracks: tracks)
                        } label: {
                            Label(NSLocalizedString("check_bitrate", comment: "Check Bitrate"), systemImage: "waveform.path.ecg")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundColor(theme.accentColor)
                    }
                }
            }
        }
        .navigationDestination(item: $pushedTarget) { target in
            IOSAlbumDetailView(
                source: target.source,
                highlightTrackID: target.highlightTrackID,
                libraryVM: libraryVM,
                playerVM: playerVM
            )
            .id(target.id)
        }
        .sheet(item: $editingTrack) { track in
            IOSTagEditorSheet(track: track, libraryVM: libraryVM, playerVM: playerVM)
        }
        .sheet(item: $playlistPickerTrack) { track in
            IOSPlaylistPickerSheet(track: track, libraryVM: libraryVM)
        }
    }

    private func openAlbum(named albumTitle: String, highlightTrackID: UUID? = nil) {
        let clean = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        pushedTarget = IOSCollectionTarget(source: .album(clean), highlightTrackID: highlightTrackID)
    }

    private func openArtist(named artistName: String) {
        let clean = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .artist(clean))
    }

    private func openGenre(named genreName: String) {
        let clean = genreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .genre(clean))
    }
}
#endif
