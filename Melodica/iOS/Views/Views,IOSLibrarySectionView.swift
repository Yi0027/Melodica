// Views,IOSLibrarySectionView.swift
// Apple Music-styled media library sections (Albums, Tracks, Playlists, Smart Playlists, Recommendations, CUE, Artists, Genres, Favorites).

#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Enumerates the top-level library browsing categories available on iOS.
enum IOSCategory: String, CaseIterable, Identifiable {
    case albums = "Albums"
    case tracks = "Tracks"
    case playlists = "Playlists"
    case smartPlaylists = "Smart Playlists"
    case recommendations = "Recommendations"
    case cue = "CUE"
    case artists = "Artists"
    case genres = "Genres"
    case favorites = "Favorites"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .albums: return NSLocalizedString("albums", comment: "Albums")
        case .tracks: return NSLocalizedString("tracks", comment: "Tracks")
        case .playlists: return NSLocalizedString("playlists", comment: "Playlists")
        case .smartPlaylists: return NSLocalizedString("smart_playlists", comment: "Smart Playlists")
        case .recommendations: return NSLocalizedString("recommendations", comment: "Recommendations")
        case .cue: return NSLocalizedString("cue_sheets", comment: "CUE Sheets")
        case .artists: return NSLocalizedString("artists", comment: "Artists")
        case .genres: return NSLocalizedString("genres", comment: "Genres")
        case .favorites: return NSLocalizedString("favorites", comment: "Favorites")
        }
    }

    var iconName: String {
        switch self {
        case .albums: return "square.stack"
        case .tracks: return "music.note"
        case .playlists: return "music.note.list"
        case .smartPlaylists: return "sparkles.rectangle.stack"
        case .recommendations: return "sparkles"
        case .cue: return "opticaldisc"
        case .artists: return "music.mic"
        case .genres: return "guitars"
        case .favorites: return "star"
        }
    }
}

/// Renders the active iOS library category view and manages navigation to live collections and modal sheets.
struct IOSLibrarySectionView: View {
    let category: IOSCategory
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var isScrolledDown: Bool
    @Binding var requestedAlbumTarget: (title: String, trackID: UUID?)?
    @Binding var requestedArtistToOpen: String?
    @Binding var requestedGenreToOpen: String?

    init(
        category: IOSCategory,
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel,
        isScrolledDown: Binding<Bool> = .constant(false),
        requestedAlbumTarget: Binding<(title: String, trackID: UUID?)?> = .constant(nil),
        requestedArtistToOpen: Binding<String?> = .constant(nil),
        requestedGenreToOpen: Binding<String?> = .constant(nil)
    ) {
        self.category = category
        self.libraryVM = libraryVM
        self.playerVM = playerVM
        self._isScrolledDown = isScrolledDown
        self._requestedAlbumTarget = requestedAlbumTarget
        self._requestedArtistToOpen = requestedArtistToOpen
        self._requestedGenreToOpen = requestedGenreToOpen
    }

    @EnvironmentObject private var multiSelect: IOSMultiSelectController
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var settings = SettingsManager.shared

    @State private var selectedTarget: IOSCollectionTarget? = nil
    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var playlistToDelete: String? = nil
    @State private var selectedArtworkType: UserArtworkManager.ArtworkType? = nil
    @State private var showPresetPicker: Bool = false
    @State private var showArtworkPhotoPicker: Bool = false
    @State private var selectedArtworkPhotoItem: PhotosPickerItem? = nil
    @State private var showArtworkFilePicker: Bool = false
    @State private var artworkVersion: Int = 0
    @State private var visibleItemIDs: [String: Set<String>] = [:]
    @State private var restoredKeys: Set<String> = []

    private var gridColumns: [GridItem] {
        IOSGridLayoutHelper.columns(for: settings.albumGridSize, sizeClass: horizontalSizeClass)
    }

    private var availableTrackSortFields: [Track.SortField] {
        let hasRated = libraryVM.tracks.contains { ($0.rating ?? 0) > 0 }
        var fields: [Track.SortField] = [.title, .artist, .album, .genre, .year]
        if hasRated { fields.append(.rating) }
        fields.append(.duration)
        return fields
    }

    private var filteredPlaylists: [(name: String, tracks: [Track])] {
        let q = libraryVM.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return libraryVM.playlists }
        return libraryVM.playlists.filter { pl in
            pl.name.lowercased().contains(q) ||
            pl.tracks.contains {
                $0.title.lowercased().contains(q) ||
                $0.artist.lowercased().contains(q) ||
                $0.album.lowercased().contains(q)
            }
        }
    }

    private var filteredCueAlbums: [CUEAlbum] {
        let q = libraryVM.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return libraryVM.cueAlbums }
        return libraryVM.cueAlbums.filter { cue in
            cue.title.lowercased().contains(q) ||
            cue.performer.lowercased().contains(q) ||
            cue.tracks.contains { $0.title.lowercased().contains(q) }
        }
    }

    private var filteredFavorites: [Track] {
        let base = playerVM.availableFavorites
        let q = libraryVM.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            $0.album.lowercased().contains(q)
        }
    }

    var body: some View {
        Group {
            switch category {
            case .albums:
                albumsGridView
            case .tracks:
                tracksListView
            case .playlists:
                playlistsView
            case .smartPlaylists:
                IOSSmartPlaylistsSectionView(
                    libraryVM: libraryVM,
                    playerVM: playerVM,
                    isScrolledDown: $isScrolledDown
                )
            case .recommendations:
                IOSRecommendationsView(
                    libraryVM: libraryVM,
                    playerVM: playerVM,
                    isScrolledDown: $isScrolledDown
                )
            case .cue:
                cueSheetsView
            case .artists:
                artistsView
            case .genres:
                genresView
            case .favorites:
                favoritesView
            }
        }
        .onChange(of: requestedAlbumTarget?.title) { _, _ in
            guard let target = requestedAlbumTarget, !target.title.isEmpty else { return }
            openAlbum(named: target.title, highlightTrackID: target.trackID)
            requestedAlbumTarget = nil
        }
        .onChange(of: requestedArtistToOpen) { _, artistTitle in
            guard let title = artistTitle, !title.isEmpty else { return }
            openArtist(named: title)
            requestedArtistToOpen = nil
        }
        .onChange(of: requestedGenreToOpen) { _, genreTitle in
            guard let title = genreTitle, !title.isEmpty else { return }
            openGenre(named: title)
            requestedGenreToOpen = nil
        }
        .onChange(of: libraryVM.filteredTracks.map(\.id)) { _, _ in
            if multiSelect.isActive && category == .tracks {
                multiSelect.updateAvailableTracks(libraryVM.filteredTracks)
            }
        }
        .onChange(of: filteredFavorites.map(\.id)) { _, _ in
            if multiSelect.isActive && category == .favorites {
                multiSelect.updateAvailableTracks(filteredFavorites)
            }
        }
        .onChange(of: selectedTarget) { _, _ in
            ImmersiveMotionController.shared.resetImmediate()
        }
        .navigationDestination(item: $selectedTarget) { target in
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
        .sheet(isPresented: $showPresetPicker) {
            if let type = selectedArtworkType {
                IOSArtworkPresetPickerSheet(type: type) {
                    artworkVersion += 1
                }
            }
        }
        .photosPicker(isPresented: $showArtworkPhotoPicker, selection: $selectedArtworkPhotoItem, matching: .images)
        .onChange(of: selectedArtworkPhotoItem) { _, item in
            Task {
                if let item = item,
                   let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data),
                   let type = selectedArtworkType {
                    await MainActor.run {
                        UserArtworkManager.save(img, for: type)
                        ImageCache.shared.clearMemory()
                        artworkVersion += 1
                        selectedArtworkPhotoItem = nil
                    }
                }
            }
        }
        .fileImporter(isPresented: $showArtworkFilePicker, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let accessed = SecurityScopeManager.shared.startAccessing(url)
                defer { if accessed { SecurityScopeManager.shared.stopAccessing(url) } }
                if let data = try? Data(contentsOf: url),
                   let img = UIImage(data: data),
                   let type = selectedArtworkType {
                    UserArtworkManager.save(img, for: type)
                    ImageCache.shared.clearMemory()
                    artworkVersion += 1
                }
            case .failure:
                break
            }
        }
        .alert(NSLocalizedString("delete_playlist", comment: "Delete Playlist"), isPresented: Binding(
            get: { playlistToDelete != nil },
            set: { if !$0 { playlistToDelete = nil } }
        )) {
            Button(NSLocalizedString("delete", comment: "Delete"), role: .destructive) {
                if let name = playlistToDelete,
                   let idx = libraryVM.playlists.firstIndex(where: { $0.name == name }) {
                    libraryVM.removePlaylist(at: idx)
                }
                playlistToDelete = nil
            }
            Button(NSLocalizedString("cancel", comment: "Cancel"), role: .cancel) {
                playlistToDelete = nil
            }
        } message: {
            Text(String(format: NSLocalizedString("delete_playlist_confirm", comment: "Delete \"%@\"?"), playlistToDelete ?? ""))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("UserArtworkDidChange"))) { _ in
            artworkVersion += 1
        }
    }

    // MARK: - Scrollable Pill Header Bars

    private var tracksControlPills: some View {
        Group {
            if multiSelect.isActive {
                IOSSelectionHeaderBar(
                    selectedCount: multiSelect.selectedIDs.count,
                    totalCount: libraryVM.filteredTracks.count,
                    onToggleSelectAll: { multiSelect.toggleSelectAll() },
                    onDone: { multiSelect.end() }
                )
            } else {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(availableTrackSortFields, id: \.self) { field in
                            Button {
                                HapticFeedbackService.shared.selection()
                                libraryVM.sortField = field
                            } label: {
                                if libraryVM.sortField == field {
                                    Label(NSLocalizedString(field.localizedKey, comment: ""), systemImage: "checkmark")
                                } else {
                                    Text(LocalizedStringKey(field.localizedKey))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.accentColor)
                            Text(LocalizedStringKey(activeTrackSortField.localizedKey))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(uiColor: .label))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .liquidGlass(Capsule(), interactive: true)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)
                    .tint(theme.accentColor)

                    Button {
                        HapticFeedbackService.shared.selection()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            libraryVM.sortAscending.toggle()
                        }
                    } label: {
                        Image(systemName: libraryVM.sortAscending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(theme.accentColor)
                            .frame(width: 32, height: 30)
                            .liquidGlass(Capsule(), interactive: true)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.borderless)

                    Spacer(minLength: 4)

                    if !libraryVM.filteredTracks.isEmpty {
                        Button {
                            multiSelect.begin(tracks: libraryVM.filteredTracks)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.accentColor)
                                Text(NSLocalizedString("select", comment: "Select"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .label))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .liquidGlass(Capsule(), interactive: true)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.trailing, 54)
    }

    private var activeTrackSortField: Track.SortField {
        availableTrackSortFields.contains(libraryVM.sortField) ? libraryVM.sortField : .album
    }

    private var albumsControlPills: some View {
        HStack(spacing: 8) {
            Button {
                HapticFeedbackService.shared.selection()
                withAnimation(.easeInOut(duration: 0.2)) {
                    libraryVM.sortAscending.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: libraryVM.sortAscending ? "arrow.up" : "arrow.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(theme.accentColor)
                    Text(libraryVM.sortAscending
                         ? NSLocalizedString("sort_ascending", comment: "A → Z")
                         : NSLocalizedString("sort_descending", comment: "Z → A"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .liquidGlass(Capsule(), interactive: true)
                .contentShape(Capsule())
            }
            .buttonStyle(.borderless)

            Spacer()
        }
        .padding(.trailing, 54)
    }

    private var favoritesControlPills: some View {
        Group {
            if multiSelect.isActive {
                IOSSelectionHeaderBar(
                    selectedCount: multiSelect.selectedIDs.count,
                    totalCount: filteredFavorites.count,
                    onToggleSelectAll: { multiSelect.toggleSelectAll() },
                    onDone: { multiSelect.end() }
                )
            } else {
                HStack {
                    Spacer()
                    if !filteredFavorites.isEmpty {
                        Button {
                            multiSelect.begin(tracks: filteredFavorites)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.accentColor)
                                Text(NSLocalizedString("select", comment: "Select"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .label))
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .liquidGlass(Capsule(), interactive: true)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.trailing, 54)
    }

    // MARK: - Albums Grid

    private var albumsGridView: some View {
        let scrollKey = "ios_albums_grid"
        let orderedIDs = libraryVM.albumGroups.map { "\($0.album)|\($0.artist)" }

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear
                        .frame(height: 1)
                        .id("top_\(scrollKey)")

                    albumsControlPills

                    if libraryVM.albumGroups.isEmpty {
                        emptyStateView(
                            icon: libraryVM.searchText.isEmpty ? "square.stack" : "magnifyingglass",
                            message: libraryVM.searchText.isEmpty
                                ? NSLocalizedString("no_albums_found", comment: "No albums found")
                                : NSLocalizedString("search_no_results", comment: "No results found")
                        )
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(libraryVM.albumGroups, id: \.album) { group in
                                let itemID = "\(group.album)|\(group.artist)"
                                let thumb = group.tracks.first?.thumbURL(size: "400") ?? group.artURL

                                Button {
                                    selectedTarget = IOSCollectionTarget(source: .album(group.album))
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        GeometryReader { geo in
                                            IOSArtworkView(
                                                artURL: thumb,
                                                trackURL: group.tracks.first?.url,
                                                size: geo.size.width,
                                                cornerRadius: 10,
                                                showShadow: true
                                            )
                                        }
                                        .aspectRatio(1, contentMode: .fit)

                                        Text(group.album)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(Color(uiColor: .label))
                                            .lineLimit(1)

                                        Text(group.artist)
                                            .font(.system(size: 13))
                                            .foregroundColor(Color(uiColor: .secondaryLabel))
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(itemID)
                                .onScrollVisibilityChange { visible in
                                    updateVisibility(id: itemID, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 56)
                .padding(.bottom, 78)
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_\(scrollKey)", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    private func openAlbum(named title: String, highlightTrackID: UUID? = nil) {
        if let group = libraryVM.albumGroups.first(where: {
            $0.album.localizedCaseInsensitiveCompare(title) == .orderedSame
        }) {
            selectedTarget = IOSCollectionTarget(source: .album(group.album), highlightTrackID: highlightTrackID)
            return
        }
        if let current = playerVM.currentTrack, !current.album.isEmpty,
           let group = libraryVM.albumGroups.first(where: {
               $0.album.localizedCaseInsensitiveCompare(current.album) == .orderedSame
           }) {
            selectedTarget = IOSCollectionTarget(source: .album(group.album), highlightTrackID: highlightTrackID)
            return
        }
        if let group = libraryVM.albumGroups.first(where: {
            $0.album.localizedCaseInsensitiveContains(title) || title.localizedCaseInsensitiveContains($0.album)
        }) {
            selectedTarget = IOSCollectionTarget(source: .album(group.album), highlightTrackID: highlightTrackID)
        }
    }

    private func openArtist(named title: String) {
        if let group = TrackMetadataHelper.findArtistGroup(named: title, libraryVM: libraryVM) {
            selectedTarget = IOSCollectionTarget(source: .artist(group.artist))
        }
    }

    private func openGenre(named title: String) {
        if let group = TrackMetadataHelper.findGenreGroup(named: title, libraryVM: libraryVM) {
            selectedTarget = IOSCollectionTarget(source: .genre(group.genre))
        }
    }

    // MARK: - All Tracks List

    private var tracksListView: some View {
        let scrollKey = "ios_tracks_\(libraryVM.sortField.rawValue)_\(libraryVM.sortAscending)"
        let contextID = "tracks_\(libraryVM.sortField.rawValue)"
        let orderedIDs = libraryVM.filteredTracks.map { $0.id.uuidString }

        return ScrollViewReader { proxy in
            List {
                Section {
                    Color.clear
                        .frame(height: 1)
                        .id("top_tracks")
                        .listRowInsets(EdgeInsets(top: 54, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    tracksControlPills
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if libraryVM.filteredTracks.isEmpty {
                    Section {
                        emptyStateView(
                            icon: libraryVM.searchText.isEmpty ? "music.note" : "magnifyingglass",
                            message: libraryVM.searchText.isEmpty
                                ? NSLocalizedString("no_tracks_available", comment: "No tracks available")
                                : NSLocalizedString("search_no_results", comment: "No results found")
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(Array(libraryVM.filteredTracks.enumerated()), id: \.element.id) { index, track in
                            let itemID = track.id.uuidString
                            VStack(spacing: 0) {
                                IOSTrackRowView(
                                    track: track,
                                    index: index,
                                    albumArtist: nil,
                                    isAlbumContext: false,
                                    contextID: contextID,
                                    isSelectionMode: multiSelect.isActive,
                                    isSelected: multiSelect.selectedIDs.contains(track.id),
                                    onToggleSelect: { multiSelect.toggle(track) },
                                    playerVM: playerVM,
                                    libraryVM: libraryVM,
                                    onPlay: {
                                        playerVM.startPlayback(track: track, from: libraryVM.filteredTracks, contextID: contextID)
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
                                    onCheckBitrate: { t in
                                        IOSBitrateScanCoordinator.shared.enqueue(tracks: [t])
                                    }
                                )

                                if index < libraryVM.filteredTracks.count - 1 {
                                    Rectangle()
                                        .fill(Color(uiColor: .separator).opacity(0.35))
                                        .frame(height: 0.5)
                                        .padding(.leading, 64)
                                }
                            }
                            .id(itemID)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: itemID, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }
                            .iosTrackSwipeActions(
                                track: track,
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
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_tracks", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - Playlists

    private var playlistsView: some View {
        let scrollKey = "ios_playlists"
        let items = filteredPlaylists
        let orderedIDs = items.map(\.name)

        return ScrollViewReader { proxy in
            List {
                Section {
                    Color.clear
                        .frame(height: 1)
                        .id("top_playlists")
                        .listRowInsets(EdgeInsets(top: 100, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }

                if items.isEmpty {
                    Section {
                        emptyStateView(
                            icon: libraryVM.searchText.isEmpty ? "music.note.list" : "magnifyingglass",
                            message: libraryVM.searchText.isEmpty
                                ? NSLocalizedString("no_playlists_yet", comment: "No playlists yet")
                                : NSLocalizedString("search_no_results", comment: "No results found")
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(Array(items.enumerated()), id: \.element.name) { index, playlist in
                            let customArt = UserArtworkManager.imageURL(for: .playlist(playlist.name))
                            let firstTrack = playlist.tracks.first
                            let playlistArt = customArt
                                ?? firstTrack?.thumbURL(size: "400")
                                ?? firstTrack?.thumbURL(size: "84")
                                ?? firstTrack?.albumArtURL

                            VStack(spacing: 0) {
                                HStack(spacing: 8) {
                                    Button {
                                        selectedTarget = IOSCollectionTarget(source: .playlist(playlist.name))
                                    } label: {
                                        HStack(spacing: 14) {
                                            IOSArtworkView(
                                                artURL: playlistArt,
                                                trackURL: customArt == nil ? firstTrack?.url : nil,
                                                size: 52,
                                                cornerRadius: 8
                                            )
                                            .id("\(playlist.name)-\(artworkVersion)")

                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(playlist.name)
                                                    .font(.system(size: 16, weight: .semibold))
                                                    .foregroundColor(Color(uiColor: .label))
                                                    .lineLimit(1)

                                                Text(String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), playlist.tracks.count))
                                                    .font(.system(size: 13))
                                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                                            }

                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Menu {
                                        Button {
                                            selectedArtworkType = .playlist(playlist.name)
                                            showPresetPicker = true
                                        } label: {
                                            Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
                                        }

                                        Button {
                                            selectedArtworkType = .playlist(playlist.name)
                                            showArtworkPhotoPicker = true
                                        } label: {
                                            Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                        }

                                        Button {
                                            selectedArtworkType = .playlist(playlist.name)
                                            showArtworkFilePicker = true
                                        } label: {
                                            Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                        }

                                        if UserArtworkManager.load(for: .playlist(playlist.name)) != nil {
                                            Divider()
                                            Button(role: .destructive) {
                                                UserArtworkManager.delete(for: .playlist(playlist.name))
                                                artworkVersion += 1
                                            } label: {
                                                Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "arrow.uturn.backward")
                                            }
                                        }

                                        Divider()
                                        Button(role: .destructive) {
                                            playlistToDelete = playlist.name
                                        } label: {
                                            Label(NSLocalizedString("delete_playlist", comment: "Delete Playlist"), systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(Color(uiColor: .secondaryLabel))
                                            .frame(width: 32, height: 32)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)

                                    Button {
                                        selectedTarget = IOSCollectionTarget(source: .playlist(playlist.name))
                                    } label: {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                                            .frame(width: 20, height: 32)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 6)

                                if index < items.count - 1 {
                                    Rectangle()
                                        .fill(Color(uiColor: .separator).opacity(0.35))
                                        .frame(height: 0.5)
                                        .padding(.leading, 66)
                                }
                            }
                            .id(playlist.name)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: playlist.name, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    playlistToDelete = playlist.name
                                } label: {
                                    Label(NSLocalizedString("delete", comment: "Delete"), systemImage: "trash")
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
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
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_playlists", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - CUE Sheets

    private var cueSheetsView: some View {
        let scrollKey = "ios_cue_grid"
        let items = filteredCueAlbums
        let orderedIDs = items.map { $0.file.path }

        return ScrollViewReader { proxy in
            ScrollView {
                Color.clear
                    .frame(height: 1)
                    .id("top_\(scrollKey)")

                if items.isEmpty {
                    emptyStateView(
                        icon: libraryVM.searchText.isEmpty ? "opticaldisc" : "magnifyingglass",
                        message: libraryVM.searchText.isEmpty
                            ? NSLocalizedString("no_cue_sheets_detected", comment: "No CUE sheets detected")
                            : NSLocalizedString("search_no_results", comment: "No results found")
                    )
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 18) {
                        ForEach(items, id: \.file) { album in
                            let itemID = album.file.path
                            Button {
                                selectedTarget = IOSCollectionTarget(source: .cue(album.file))
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    GeometryReader { geo in
                                        IOSArtworkView(
                                            artURL: album.albumArtURL,
                                            trackURL: album.file,
                                            size: geo.size.width,
                                            cornerRadius: 10,
                                            showShadow: true
                                        )
                                    }
                                    .aspectRatio(1, contentMode: .fit)

                                    Text(album.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(Color(uiColor: .label))
                                        .lineLimit(1)

                                    Text(album.performer)
                                        .font(.system(size: 13))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .id(itemID)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: itemID, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 112)
                    .padding(.bottom, 78)
                }
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_\(scrollKey)", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - Artists

    private var artistsView: some View {
        let scrollKey = "ios_artists"
        let orderedIDs = libraryVM.artistGroups.map(\.artist)

        return ScrollViewReader { proxy in
            ScrollView {
                Color.clear
                    .frame(height: 1)
                    .id("top_\(scrollKey)")

                if libraryVM.artistGroups.isEmpty {
                    emptyStateView(
                        icon: libraryVM.searchText.isEmpty ? "music.mic" : "magnifyingglass",
                        message: libraryVM.searchText.isEmpty
                            ? NSLocalizedString("no_artists_found", comment: "No artists found")
                            : NSLocalizedString("search_no_results", comment: "No results found")
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(libraryVM.artistGroups, id: \.artist) { group in
                            let customArt = UserArtworkManager.imageURL(for: .artist(group.artist))
                            let firstTrack = group.tracks.first
                            let artistArt = customArt
                                ?? firstTrack?.thumbURL(size: "400")
                                ?? firstTrack?.thumbURL(size: "84")
                                ?? firstTrack?.albumArtURL
                                ?? group.artURL

                            HStack(spacing: 8) {
                                Button {
                                    selectedTarget = IOSCollectionTarget(source: .artist(group.artist))
                                } label: {
                                    HStack(spacing: 14) {
                                        IOSArtworkView(
                                            artURL: artistArt,
                                            trackURL: customArt == nil ? firstTrack?.url : nil,
                                            size: 50,
                                            cornerRadius: 25
                                        )
                                        .id("\(group.artist)-\(artworkVersion)")

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(group.artist)
                                                .font(.system(size: 16, weight: .semibold))
                                                .foregroundColor(Color(uiColor: .label))
                                                .lineLimit(1)

                                            Text(String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), group.tracks.count))
                                                .font(.system(size: 13))
                                                .foregroundColor(Color(uiColor: .secondaryLabel))
                                        }

                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)

                                Menu {
                                    Button {
                                        selectedArtworkType = .artist(group.artist)
                                        showPresetPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
                                    }

                                    Button {
                                        selectedArtworkType = .artist(group.artist)
                                        showArtworkPhotoPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                    }

                                    Button {
                                        selectedArtworkType = .artist(group.artist)
                                        showArtworkFilePicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                    }

                                    if UserArtworkManager.load(for: .artist(group.artist)) != nil {
                                        Divider()
                                        Button(role: .destructive) {
                                            UserArtworkManager.delete(for: .artist(group.artist))
                                            artworkVersion += 1
                                        } label: {
                                            Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }

                                Button {
                                    selectedTarget = IOSCollectionTarget(source: .artist(group.artist))
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                                        .frame(width: 20, height: 32)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 8)
                            .id(group.artist)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: group.artist, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }

                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 112)
                    .padding(.bottom, 78)
                }
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_\(scrollKey)", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - Genres

    private var genresView: some View {
        let scrollKey = "ios_genres"
        let orderedIDs = libraryVM.genreGroups.map(\.genre)

        return ScrollViewReader { proxy in
            ScrollView {
                Color.clear
                    .frame(height: 1)
                    .id("top_\(scrollKey)")

                if libraryVM.genreGroups.isEmpty {
                    emptyStateView(
                        icon: libraryVM.searchText.isEmpty ? "guitars" : "magnifyingglass",
                        message: libraryVM.searchText.isEmpty
                            ? NSLocalizedString("no_genres_found", comment: "No genres found")
                            : NSLocalizedString("search_no_results", comment: "No results found")
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(libraryVM.genreGroups, id: \.genre) { group in
                            let customArt = UserArtworkManager.imageURL(for: .genre(group.genre))
                            let firstTrack = group.tracks.first
                            let genreArt = customArt
                                ?? firstTrack?.thumbURL(size: "400")
                                ?? firstTrack?.thumbURL(size: "84")
                                ?? firstTrack?.albumArtURL
                                ?? group.artURL

                            HStack(spacing: 8) {
                                Button {
                                    selectedTarget = IOSCollectionTarget(source: .genre(group.genre))
                                } label: {
                                    HStack(spacing: 14) {
                                        IOSArtworkView(
                                            artURL: genreArt,
                                            trackURL: customArt == nil ? firstTrack?.url : nil,
                                            size: 50,
                                            cornerRadius: 10
                                        )
                                        .id("\(group.genre)-\(artworkVersion)")

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(group.genre)
                                                .font(.system(size: 16, weight: .semibold))
                                                .foregroundColor(Color(uiColor: .label))
                                                .lineLimit(1)

                                            Text(String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), group.tracks.count))
                                                .font(.system(size: 13))
                                                .foregroundColor(Color(uiColor: .secondaryLabel))
                                        }

                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)

                                Menu {
                                    Button {
                                        selectedArtworkType = .genre(group.genre)
                                        showPresetPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
                                    }

                                    Button {
                                        selectedArtworkType = .genre(group.genre)
                                        showArtworkPhotoPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                    }

                                    Button {
                                        selectedArtworkType = .genre(group.genre)
                                        showArtworkFilePicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                    }

                                    if UserArtworkManager.load(for: .genre(group.genre)) != nil {
                                        Divider()
                                        Button(role: .destructive) {
                                            UserArtworkManager.delete(for: .genre(group.genre))
                                            artworkVersion += 1
                                        } label: {
                                            Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(Color(uiColor: .secondaryLabel))
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }

                                Button {
                                    selectedTarget = IOSCollectionTarget(source: .genre(group.genre))
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                                        .frame(width: 20, height: 32)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 8)
                            .id(group.genre)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: group.genre, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }

                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 112)
                    .padding(.bottom, 78)
                }
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_\(scrollKey)", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - Favorites

    private var favoritesView: some View {
        let scrollKey = "ios_favorites"
        let items = filteredFavorites
        let orderedIDs = items.map { $0.id.uuidString }
        let missing = playerVM.missingFavorites

        return ScrollViewReader { proxy in
            List {
                Section {
                    Color.clear
                        .frame(height: 1)
                        .id("top_favorites")
                        .listRowInsets(EdgeInsets(top: 54, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    favoritesControlPills
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    if !missing.isEmpty {
                        IOSMissingFavoritesSection(
                            missingTracks: missing,
                            onRemove: { track in playerVM.toggleFavorite(track) },
                            onClearAll: {
                                for track in missing { playerVM.toggleFavorite(track) }
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }

                if items.isEmpty {
                    Section {
                        emptyStateView(
                            icon: libraryVM.searchText.isEmpty ? "star" : "magnifyingglass",
                            message: libraryVM.searchText.isEmpty
                                ? NSLocalizedString("no_favorite_tracks", comment: "No favorite tracks")
                                : NSLocalizedString("search_no_results", comment: "No results found")
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, track in
                            let itemID = track.id.uuidString
                            VStack(spacing: 0) {
                                IOSTrackRowView(
                                    track: track,
                                    index: index,
                                    albumArtist: nil,
                                    isAlbumContext: false,
                                    contextID: "favorites",
                                    isSelectionMode: multiSelect.isActive,
                                    isSelected: multiSelect.selectedIDs.contains(track.id),
                                    onToggleSelect: { multiSelect.toggle(track) },
                                    playerVM: playerVM,
                                    libraryVM: libraryVM,
                                    onPlay: {
                                        playerVM.startPlayback(track: track, from: items, contextID: "favorites")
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
                                    onCheckBitrate: { t in
                                        IOSBitrateScanCoordinator.shared.enqueue(tracks: [t])
                                    }
                                )

                                if index < items.count - 1 {
                                    Rectangle()
                                        .fill(Color(uiColor: .separator).opacity(0.35))
                                        .frame(height: 0.5)
                                        .padding(.leading, 64)
                                }
                            }
                            .id(itemID)
                            .onScrollVisibilityChange { visible in
                                updateVisibility(id: itemID, visible: visible, scrollKey: scrollKey, orderedIDs: orderedIDs)
                            }
                            .iosTrackSwipeActions(
                                track: track,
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
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onChange(of: libraryVM.searchText) { _, _ in
                withAnimation { proxy.scrollTo("top_favorites", anchor: .top) }
            }
            .onAppear {
                restoreScroll(key: scrollKey, proxy: proxy)
            }
        }
    }

    // MARK: - Scroll Restoration Helpers

    private func updateVisibility(id: String, visible: Bool, scrollKey: String, orderedIDs: [String]) {
        var set = visibleItemIDs[scrollKey] ?? []
        if visible {
            set.insert(id)
        } else {
            set.remove(id)
        }
        visibleItemIDs[scrollKey] = set
        if let firstVisible = orderedIDs.first(where: { set.contains($0) }) {
            ScrollPositionManager.shared.save(key: scrollKey, id: firstVisible)
        }
    }

    private func restoreScroll(key: String, proxy: ScrollViewProxy) {
        guard !restoredKeys.contains(key),
              let savedID = ScrollPositionManager.shared.get(key: key) else { return }
        restoredKeys.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            proxy.scrollTo(savedID, anchor: .top)
        }
    }

    // MARK: - Helper Views

    private func emptyStateView(icon: String, message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundColor(Color(uiColor: .tertiaryLabel))

            Text(message)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Color(uiColor: .secondaryLabel))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }
}

/// Collapsible warning section listing favorite tracks whose source files are missing on disk.
struct IOSMissingFavoritesSection: View {
    let missingTracks: [Track]
    let onRemove: (Track) -> Void
    let onClearAll: () -> Void

    @State private var isExpanded: Bool = false
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.orange)

                    Text(String(format: NSLocalizedString("missing_favorites_count", comment: "%d missing favorites"), missingTracks.count))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(uiColor: .label))

                    Spacer()

                    if isExpanded {
                        Button(NSLocalizedString("clear", comment: "Clear")) {
                            onClearAll()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.accentColor)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                VStack(spacing: 0) {
                    ForEach(missingTracks) { track in
                        HStack(spacing: 10) {
                            Image(systemName: "questionmark.square.dashed")
                                .font(.system(size: 16))
                                .foregroundColor(.secondary)
                                .frame(width: 28, height: 28)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title.isEmpty ? track.fileName : track.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                onRemove(track)
                            } label: {
                                Image(systemName: "star.slash.fill")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                }
                .padding(.bottom, 6)
            }
        }
        .background(Color.orange.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.22), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
#endif
