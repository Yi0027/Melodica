// Views,IOSAlbumDetailView.swift
// Live-updating detail view for albums, playlists, artists, genres, and CUE sheets on iOS.

#if os(iOS)
import SwiftUI

/// Identifies a live library collection without freezing tracks in a static snapshot.
enum IOSCollectionSource: Hashable {
    case album(String)
    case playlist(String)
    case artist(String)
    case genre(String)
    case cue(URL)
}

/// Navigation payload carrying a live collection source and an optional track to scroll to and highlight.
struct IOSCollectionTarget: Identifiable, Hashable {
    let id = UUID()
    let source: IOSCollectionSource
    var highlightTrackID: UUID? = nil
}

/// Displays a live collection header, searchable tracklist, swipe actions, and scroll-to-track highlight on iOS.
struct IOSAlbumDetailView: View {
    let source: IOSCollectionSource
    var highlightTrackID: UUID? = nil
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel

    @EnvironmentObject private var multiSelect: IOSMultiSelectController
    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @FocusState private var isSearchFocused: Bool
    @State private var isUserDragging: Bool = false
    @State private var lastSearchToggleTime: Date = .distantPast
    @State private var activeHighlightID: UUID? = nil
    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var pushedTarget: IOSCollectionTarget? = nil
    @State private var showDeletePlaylistAlert: Bool = false

    // MARK: - Live Collection Resolution

    private var resolvedAlbumGroup: (album: String, artist: String, tracks: [Track], artURL: URL?)? {
        guard case .album(let name) = source else { return nil }
        return libraryVM.albumGroups.first {
            $0.album.localizedCaseInsensitiveCompare(name) == .orderedSame
        } ?? libraryVM.albumGroups.first {
            $0.album.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.album)
        }
    }

    private var resolvedPlaylistIndex: Int? {
        guard case .playlist(let name) = source else { return nil }
        return libraryVM.playlists.firstIndex(where: { $0.name == name })
    }

    private var resolvedArtistGroup: (artist: String, tracks: [Track], artURL: URL?)? {
        guard case .artist(let name) = source else { return nil }
        return TrackMetadataHelper.findArtistGroup(named: name, libraryVM: libraryVM)
    }

    private var resolvedGenreGroup: (genre: String, tracks: [Track], artURL: URL?)? {
        guard case .genre(let name) = source else { return nil }
        return TrackMetadataHelper.findGenreGroup(named: name, libraryVM: libraryVM)
    }

    private var resolvedCueAlbum: CUEAlbum? {
        guard case .cue(let fileURL) = source else { return nil }
        return libraryVM.cueAlbums.first { $0.file == fileURL }
    }

    private var title: String {
        switch source {
        case .album(let name): return resolvedAlbumGroup?.album ?? name
        case .playlist(let name):
            if let idx = resolvedPlaylistIndex { return libraryVM.playlists[idx].name }
            return name
        case .artist(let name): return resolvedArtistGroup?.artist ?? name
        case .genre(let name): return resolvedGenreGroup?.genre ?? name
        case .cue(let url): return resolvedCueAlbum?.title ?? url.deletingPathExtension().lastPathComponent
        }
    }

    private var subtitle: String {
        switch source {
        case .album:
            return resolvedAlbumGroup?.artist ?? ""
        case .cue:
            return resolvedCueAlbum?.performer ?? ""
        case .playlist, .artist, .genre:
            return String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), tracks.count)
        }
    }

    private var tracks: [Track] {
        switch source {
        case .album: return resolvedAlbumGroup?.tracks ?? []
        case .playlist:
            if let idx = resolvedPlaylistIndex { return libraryVM.playlists[idx].tracks }
            return []
        case .artist: return resolvedArtistGroup?.tracks ?? []
        case .genre: return resolvedGenreGroup?.tracks ?? []
        case .cue: return resolvedCueAlbum?.makeTracks() ?? []
        }
    }

    private var displayedTracks: [Track] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            $0.album.lowercased().contains(q) ||
            ($0.genre ?? "").lowercased().contains(q)
        }
    }

    private var artURL: URL? {
        switch source {
        case .album:
            return resolvedAlbumGroup?.artURL
        case .playlist(let name):
            return UserArtworkManager.imageURL(for: .playlist(name)) ?? tracks.first?.albumArtURL
        case .artist(let name):
            return UserArtworkManager.imageURL(for: .artist(title)) ?? resolvedArtistGroup?.artURL
                ?? UserArtworkManager.imageURL(for: .artist(name))
        case .genre(let name):
            return UserArtworkManager.imageURL(for: .genre(title)) ?? resolvedGenreGroup?.artURL
                ?? UserArtworkManager.imageURL(for: .genre(name))
        case .cue:
            return resolvedCueAlbum?.albumArtURL
        }
    }

    private var isAlbumContext: Bool {
        switch source {
        case .album, .cue: return true
        case .playlist, .artist, .genre: return false
        }
    }

    private var contextID: String {
        switch source {
        case .album: return "album:\(title)"
        case .playlist: return "playlist:\(title)"
        case .artist: return "artist:\(title)"
        case .genre: return "genre:\(title)"
        case .cue(let url): return "cue:\(url.path)"
        }
    }

    private var playlistName: String? {
        if case .playlist(let name) = source { return name }
        return nil
    }

    private var hasClickableArtists: Bool {
        switch source {
        case .album, .cue: return !subtitle.isEmpty
        case .playlist, .artist, .genre: return false
        }
    }

    private var yearString: String? {
        if let y = tracks.compactMap({ $0.year }).first, y > 0 {
            return "\(y)"
        }
        return nil
    }

    private var genreString: String? {
        guard case .album = source else {
            if case .cue = source {
                return tracks.compactMap({ $0.genre }).first(where: { !$0.isEmpty })
            }
            return nil
        }
        return tracks.compactMap({ $0.genre }).first(where: { !$0.isEmpty })
    }

    private var replayGainString: String? {
        if let rg = tracks.compactMap({ $0.replayGainAlbum ?? $0.replayGain }).first {
            let sign = rg > 0 ? "+" : ""
            return "RG \(sign)\(String(format: "%.1f", rg)) dB"
        }
        return nil
    }

    private var footerTrackCountAndDuration: String {
        let count = displayedTracks.count
        guard count > 0 else { return "" }

        let countString: String
        let isRu = settings.language.hasPrefix("ru")
        if isRu {
            let mod10 = count % 10
            let mod100 = count % 100
            if mod10 == 1 && mod100 != 11 {
                countString = "\(count) трек"
            } else if mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20) {
                countString = "\(count) трека"
            } else {
                countString = "\(count) треков"
            }
        } else if count == 1 && settings.language.hasPrefix("en") {
            countString = "1 track"
        } else {
            countString = String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), count)
        }

        let totalSeconds = displayedTracks.reduce(0.0) { $0 + $1.duration }
        let hours = Int(totalSeconds) / 3600
        let minutes = (Int(totalSeconds) % 3600) / 60

        let durationString: String
        if hours > 0 {
            durationString = isRu ? "\(hours) ч \(minutes) мин" : "\(hours) hr \(minutes) min"
        } else {
            durationString = isRu ? "\(minutes) мин" : "\(minutes) min"
        }

        return "\(countString) • \(durationString)"
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            IOSDynamicArtworkBackground(artURL: artURL, trackURL: tracks.first?.url)
                .ignoresSafeArea()

            ScrollViewReader { proxy in
                List {
                    if isSearchVisible {
                        Section {
                            albumSearchBar
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    }

                    // Header Hero Section
                    Section {
                        headerSection
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 10, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    // Multi-select header bar when active
                    if multiSelect.isActive {
                        Section {
                            IOSSelectionHeaderBar(
                                selectedCount: multiSelect.selectedIDs.count,
                                totalCount: displayedTracks.count,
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

                    // Tracks List Section
                    if displayedTracks.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: searchText.isEmpty ? "music.note" : "magnifyingglass")
                                    .font(.system(size: 32))
                                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                                Text(searchText.isEmpty
                                     ? NSLocalizedString("no_tracks_available", comment: "No tracks available")
                                     : NSLocalizedString("search_no_results", comment: "No results found"))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        Section {
                            ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { index, track in
                                VStack(spacing: 0) {
                                    IOSTrackRowView(
                                        track: track,
                                        index: index,
                                        albumArtist: isAlbumContext ? subtitle : nil,
                                        isAlbumContext: isAlbumContext,
                                        contextID: contextID,
                                        isHighlighted: activeHighlightID == track.id,
                                        isSelectionMode: multiSelect.isActive,
                                        isSelected: multiSelect.selectedIDs.contains(track.id),
                                        onToggleSelect: {
                                            multiSelect.toggle(track)
                                        },
                                        playerVM: playerVM,
                                        libraryVM: libraryVM,
                                        onPlay: {
                                            playerVM.startPlayback(track: track, from: displayedTracks, contextID: contextID)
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
                                        onEditTags: { t in
                                            editingTrack = t
                                        },
                                        onAddToPlaylist: { t in
                                            playlistPickerTrack = t
                                        },
                                        onRemoveFromPlaylist: playlistName.map { plName in
                                            { t in
                                                libraryVM.removeTracks([t], fromPlaylistNamed: plName)
                                            }
                                        },
                                        onCheckBitrate: { t in
                                            IOSBitrateScanCoordinator.shared.enqueue(tracks: [t])
                                        }
                                    )

                                    if index < displayedTracks.count - 1 {
                                        Rectangle()
                                            .fill(Color(uiColor: .separator).opacity(0.35))
                                            .frame(height: 0.5)
                                            .padding(.leading, isAlbumContext ? 36 : 64)
                                    }
                                }
                                .id(track.id)
                                .iosTrackSwipeActions(
                                    track: track,
                                    playerVM: playerVM,
                                    isSelectionMode: multiSelect.isActive,
                                    onRemoveFromPlaylist: playlistName.map { plName in
                                        {
                                            libraryVM.removeTracks([track], fromPlaylistNamed: plName)
                                        }
                                    }
                                )
                                .listRowInsets(EdgeInsets(top: 1, leading: 12, bottom: 1, trailing: 12))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                            }
                        }

                        if isAlbumContext && tracks.contains(where: { $0.hasVideo }) {
                            Section {
                                AlbumClipsCarouselView(tracks: tracks, playerVM: playerVM, style: .ios)
                                    .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 8, trailing: 0))
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                            }
                        }

                        Section {
                            Group {
                                if !footerTrackCountAndDuration.isEmpty {
                                    Text(footerTrackCountAndDuration)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, 16)
                                        .padding(.bottom, 82)
                                } else {
                                    Color.clear.frame(height: 82)
                                }
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .reportImmersiveScroll()
                .onScrollPhaseChange { _, newPhase in
                    isUserDragging = (newPhase == .interacting)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, topOffset in
                    guard isUserDragging else { return }
                    let now = Date()
                    guard now.timeIntervalSince(lastSearchToggleTime) > 0.35 else { return }

                    if !isSearchVisible && topOffset < -36 {
                        lastSearchToggleTime = now
                        HapticFeedbackService.shared.impact(style: .light)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            isSearchVisible = true
                        }
                    } else if isSearchVisible && searchText.isEmpty && topOffset > 18 {
                        lastSearchToggleTime = now
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            isSearchFocused = false
                            isSearchVisible = false
                        }
                    }
                }
                .onAppear {
                    if let targetID = highlightTrackID {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                            withAnimation(.easeIn(duration: 0.2)) {
                                activeHighlightID = targetID
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                withAnimation(.easeOut(duration: 0.5)) {
                                    if activeHighlightID == targetID {
                                        activeHighlightID = nil
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 44)
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: displayedTracks.map(\.id)) { _, _ in
            if multiSelect.isActive {
                multiSelect.updateAvailableTracks(displayedTracks)
            }
        }
        .onChange(of: source) { _, _ in
            searchText = ""
            isSearchFocused = false
            isSearchVisible = false
        }
        .onDisappear {
            searchText = ""
            isSearchFocused = false
            isSearchVisible = false
            if multiSelect.isActive {
                multiSelect.end()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 0, height: 0)
            }

            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        playCollection(shuffle: false, repeatAll: false)
                    } label: {
                        Label(playCollectionLabel, systemImage: "play.fill")
                    }

                    Button {
                        playerVM.addToQueue(displayedTracks)
                        HapticFeedbackService.shared.impact(style: .light)
                    } label: {
                        Label(addCollectionToQueueLabel, systemImage: "text.badge.plus")
                    }

                    Button {
                        for t in displayedTracks where !playerVM.isFavorite(t) {
                            playerVM.toggleFavorite(t)
                        }
                    } label: {
                        Label(NSLocalizedString("favorite_all_tracks", comment: "Favorite All Tracks"), systemImage: "star")
                    }

                    Divider()

                    Button {
                        if multiSelect.isActive {
                            multiSelect.end()
                        } else {
                            multiSelect.begin(
                                tracks: displayedTracks,
                                onRemoveFromPlaylist: playlistName.map { plName in
                                    { toRemove in
                                        libraryVM.removeTracks(toRemove, fromPlaylistNamed: plName)
                                    }
                                }
                            )
                        }
                    } label: {
                        Label(
                            multiSelect.isActive
                                ? NSLocalizedString("done", comment: "Done")
                                : NSLocalizedString("select_tracks", comment: "Select Tracks"),
                            systemImage: "checkmark.circle"
                        )
                    }
                    .disabled(displayedTracks.isEmpty)

                    Button {
                        IOSBitrateScanCoordinator.shared.enqueue(tracks: displayedTracks)
                    } label: {
                        Label(NSLocalizedString("check_bitrate", comment: "Check Bitrate"), systemImage: "waveform.badge.magnifyingglass")
                    }
                    .disabled(displayedTracks.isEmpty)

                    if playlistName != nil {
                        Divider()
                        Button(role: .destructive) {
                            showDeletePlaylistAlert = true
                        } label: {
                            Label(NSLocalizedString("delete_playlist", comment: "Delete Playlist"), systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                }
            }
        }
        .alert(NSLocalizedString("delete_playlist", comment: "Delete Playlist"), isPresented: $showDeletePlaylistAlert) {
            Button(NSLocalizedString("delete", comment: "Delete"), role: .destructive) {
                if let idx = resolvedPlaylistIndex {
                    libraryVM.removePlaylist(at: idx)
                    dismiss()
                }
            }
            Button(NSLocalizedString("cancel", comment: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(format: NSLocalizedString("delete_playlist_confirm", comment: "Delete \"%@\"?"), title))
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

    // MARK: - Search Bar

    private var albumSearchBar: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .padding(.leading, 4)

                TextField(NSLocalizedString("search_tracks_placeholder", comment: "Search tracks..."), text: $searchText)
                    .focused($isSearchFocused)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(size: 16))

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .frame(maxWidth: .infinity)
            .liquidGlass(Capsule(), interactive: true)

            Button(NSLocalizedString("cancel", comment: "Cancel")) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    searchText = ""
                    isSearchFocused = false
                    isSearchVisible = false
                }
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(theme.accentColor)
            .buttonStyle(.plain)
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        VStack(spacing: 18) {
            IOSArtworkView(
                artURL: artURL,
                trackURL: tracks.first?.url,
                size: 230,
                cornerRadius: 14,
                showShadow: true
            )

            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                    .foregroundColor(Color(uiColor: .label))
                    .padding(.horizontal, 24)

                if !subtitle.isEmpty {
                    if hasClickableArtists {
                        let artistSegments = TrackMetadataHelper.splitArtistSegments(subtitle)
                        HStack(spacing: 0) {
                            ForEach(artistSegments) { segment in
                                if segment.isClickable {
                                    Button {
                                        openArtist(named: segment.value)
                                    } label: {
                                        Text(segment.text)
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundColor(theme.accentColor)
                                    }
                                    .buttonStyle(.borderless)
                                } else {
                                    Text(segment.text)
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                }
                            }
                        }
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    } else {
                        Text(subtitle)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(Color(uiColor: .secondaryLabel))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }

                let showGenre = genreString != nil
                let showYear = yearString != nil
                let showRG = replayGainString != nil
                if showGenre || showYear || showRG {
                    HStack(spacing: 6) {
                        if let genre = genreString {
                            let genreSegments = TrackMetadataHelper.splitGenreSegments(genre)
                            HStack(spacing: 0) {
                                ForEach(genreSegments) { segment in
                                    if segment.isClickable {
                                        Button {
                                            openGenre(named: segment.value)
                                        } label: {
                                            Text(segment.text)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(Color(uiColor: .label))
                                        }
                                        .buttonStyle(.borderless)
                                    } else {
                                        Text(segment.text)
                                            .font(.system(size: 13, weight: .regular))
                                            .foregroundColor(Color(uiColor: .secondaryLabel))
                                    }
                                }
                            }
                            if showYear || showRG { Text("•") }
                        }
                        if let year = yearString {
                            Text(year)
                            if showRG { Text("•") }
                        }
                        if let rgString = replayGainString {
                            Text(rgString)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(uiColor: .tertiarySystemFill))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .padding(.top, 2)
                }
            }

            HStack(spacing: 14) {
                Button {
                    playCollection(shuffle: true, repeatAll: false)
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                        .frame(width: 52, height: 52)
                        .background(Color(uiColor: .secondarySystemFill))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(LocalizedStringKey("shuffle")))

                Button {
                    playCollection(shuffle: false, repeatAll: false)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .bold))
                        Text(LocalizedStringKey("play"))
                            .font(.system(size: 17, weight: .bold))
                    }
                    .foregroundColor(Color(uiColor: .systemBackground))
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Color(uiColor: .label))
                    .clipShape(Capsule())
                    .contentShape(Capsule())
                    .shadow(color: Color.black.opacity(0.20), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(.borderless)

                Button {
                    playCollection(shuffle: false, repeatAll: true)
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                        .frame(width: 52, height: 52)
                        .background(Color(uiColor: .secondarySystemFill))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(LocalizedStringKey("repeat_mode_all")))
            }
            .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers

    private var playCollectionLabel: String {
        switch source {
        case .album, .cue: return NSLocalizedString("play_album", comment: "Play Album")
        case .playlist: return NSLocalizedString("play_playlist", comment: "Play Playlist")
        case .artist: return NSLocalizedString("play_artist", comment: "Play Artist")
        case .genre: return NSLocalizedString("play_genre", comment: "Play Genre")
        }
    }

    private var addCollectionToQueueLabel: String {
        switch source {
        case .album, .cue: return NSLocalizedString("add_album_to_queue", comment: "Add Album to Queue")
        case .playlist: return NSLocalizedString("add_playlist_to_queue", comment: "Add Playlist to Queue")
        case .artist: return NSLocalizedString("add_artist_to_queue", comment: "Add Artist to Queue")
        case .genre: return NSLocalizedString("add_genre_to_queue", comment: "Add Genre to Queue")
        }
    }

    private func openAlbum(named albumTitle: String, highlightTrackID: UUID? = nil) {
        let clean = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if case .album(let current) = source,
           current.localizedCaseInsensitiveCompare(clean) == .orderedSame {
            return
        }
        pushedTarget = IOSCollectionTarget(source: .album(clean), highlightTrackID: highlightTrackID)
    }

    private func openArtist(named artistName: String) {
        let clean = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if case .artist = source, clean.localizedCaseInsensitiveCompare(title) == .orderedSame { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .artist(clean))
    }

    private func openGenre(named genreName: String) {
        let clean = genreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if case .genre = source, clean.localizedCaseInsensitiveCompare(title) == .orderedSame { return }
        HapticFeedbackService.shared.selection()
        pushedTarget = IOSCollectionTarget(source: .genre(clean))
    }

    private func playCollection(shuffle: Bool, repeatAll: Bool) {
        let pool = displayedTracks
        guard let first = (shuffle ? pool.shuffled().first : pool.first) else { return }
        HapticFeedbackService.shared.playPause()
        playerVM.shuffleMode = shuffle
        playerVM.service.clearPreload()
        if repeatAll {
            playerVM.repeatMode = .all
        }
        playerVM.startPlayback(track: first, from: pool, contextID: contextID)
    }
}
#endif
