// Views,IOSSmartPlaylistsSectionView.swift
// Grid section and detail view for Smart Playlists on iOS with rule-based track evaluation, custom artwork, search, and multi-select.

#if os(iOS)
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Displays the grid of user-defined Smart Playlists and manages creation, editing, and custom artwork on iOS.
struct IOSSmartPlaylistsSectionView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var isScrolledDown: Bool

    @ObservedObject private var smartVM = SmartPlaylistViewModel.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showingEditor: Bool = false
    @State private var editingPlaylist: SmartPlaylist? = nil
    @State private var selectedPlaylist: SmartPlaylist? = nil
    @State private var playlistToDelete: SmartPlaylist? = nil
    @State private var showDeleteConfirmation: Bool = false

    @State private var artworkVersion: Int = 0
    @State private var selectedArtworkType: UserArtworkManager.ArtworkType? = nil
    @State private var showPresetPicker: Bool = false
    @State private var showArtworkPhotoPicker: Bool = false
    @State private var selectedArtworkPhotoItem: PhotosPickerItem? = nil
    @State private var showArtworkFilePicker: Bool = false

    @State private var visiblePlaylistIDs: Set<String> = []
    @State private var didRestoreScroll: Bool = false

    private let scrollKey = "smart_playlists"

    private var gridColumns: [GridItem] {
        IOSGridLayoutHelper.columns(for: settings.albumGridSize, sizeClass: horizontalSizeClass)
    }

    private var favKeySet: Set<String> {
        SmartPlaylistEngine.buildFavoriteKeySet(from: playerVM.favorites)
    }

    private var displayedPlaylists: [SmartPlaylist] {
        let q = libraryVM.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return smartVM.playlists }
        return smartVM.playlists.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        let currentFavKeys = favKeySet
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header with Count & Add Button
                    HStack {
                        Text(displayedPlaylists.isEmpty ? "" : String(format: NSLocalizedString("playlists_count_format", comment: "%d playlists"), displayedPlaylists.count))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Color(uiColor: .secondaryLabel))

                        Spacer()

                        if !smartVM.playlists.isEmpty {
                            Button {
                                editingPlaylist = nil
                                showingEditor = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 13, weight: .bold))
                                    Text(NSLocalizedString("create", comment: "Create"))
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(theme.accentColor)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)

                    if smartVM.playlists.isEmpty {
                        emptyStateView
                    } else if displayedPlaylists.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 36))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                            Text(NSLocalizedString("search_no_results", comment: "No results found"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        let orderedIDs = displayedPlaylists.map { $0.id.uuidString }
                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(displayedPlaylists) { playlist in
                                let rowID = playlist.id.uuidString
                                let matchingTracks = smartVM.tracks(
                                    for: playlist,
                                    library: libraryVM.tracks,
                                    favoriteURLs: currentFavKeys,
                                    useCache: true
                                )

                                smartPlaylistCard(playlist: playlist, count: matchingTracks.count) {
                                    selectedPlaylist = playlist
                                } onPlay: {
                                    guard !matchingTracks.isEmpty else { return }
                                    let ordered = playerVM.shuffleMode ? matchingTracks.shuffled() : matchingTracks
                                    if let first = ordered.first {
                                        playerVM.startPlayback(
                                            track: first,
                                            from: ordered,
                                            contextID: "smart:\(playlist.id.uuidString)"
                                        )
                                    }
                                } onEdit: {
                                    editingPlaylist = playlist
                                    showingEditor = true
                                } onDelete: {
                                    playlistToDelete = playlist
                                    showDeleteConfirmation = true
                                }
                                .id(rowID)
                                .onAppear {
                                    visiblePlaylistIDs.insert(rowID)
                                    if let firstVisible = orderedIDs.first(where: { visiblePlaylistIDs.contains($0) }) {
                                        ScrollPositionManager.shared.save(key: scrollKey, id: firstVisible)
                                    }
                                }
                                .onDisappear {
                                    visiblePlaylistIDs.remove(rowID)
                                    if let firstVisible = orderedIDs.first(where: { visiblePlaylistIDs.contains($0) }) {
                                        ScrollPositionManager.shared.save(key: scrollKey, id: firstVisible)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 78)
                    }
                }
                .padding(.top, 112)
            }
            .reportImmersiveScroll(isScrolledDown: $isScrolledDown, threshold: 10)
            .onAppear {
                smartVM.refreshAllCaches(library: libraryVM.tracks, favoriteURLs: currentFavKeys)
                if !didRestoreScroll,
                   libraryVM.searchText.isEmpty,
                   let savedID = ScrollPositionManager.shared.get(key: scrollKey) {
                    didRestoreScroll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        proxy.scrollTo(savedID, anchor: .top)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .smartPlaylistsNeedRefresh)) { _ in
                smartVM.refreshAllCaches(library: libraryVM.tracks, favoriteURLs: favKeySet)
            }
            .onChange(of: libraryVM.tracks.count) { _, _ in
                smartVM.refreshAllCaches(library: libraryVM.tracks, favoriteURLs: favKeySet)
            }
            .onChange(of: playerVM.favorites.count) { _, _ in
                smartVM.refreshAllCaches(library: libraryVM.tracks, favoriteURLs: favKeySet)
            }
            .onChange(of: libraryVM.searchText) { _, newValue in
                if !newValue.isEmpty, let first = displayedPlaylists.first {
                    withAnimation {
                        proxy.scrollTo(first.id.uuidString, anchor: .top)
                    }
                }
            }
        }
        .onChange(of: selectedPlaylist) { _, _ in
            ImmersiveMotionController.shared.resetImmediate()
        }
        .sheet(isPresented: $showingEditor) {
            IOSSmartPlaylistEditorSheet(
                vm: smartVM,
                playlist: editingPlaylist,
                onSaved: { updated in
                    smartVM.refreshCache(for: updated, library: libraryVM.tracks, favoriteURLs: favKeySet)
                    if selectedPlaylist?.id == updated.id {
                        selectedPlaylist = updated
                    }
                }
            )
        }
        .confirmationDialog(
            NSLocalizedString("delete", comment: "Delete"),
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("delete", comment: "Delete"), role: .destructive) {
                if let p = playlistToDelete {
                    smartVM.delete(p)
                    if selectedPlaylist?.id == p.id {
                        selectedPlaylist = nil
                    }
                }
                playlistToDelete = nil
            }
            Button(NSLocalizedString("cancel", comment: "Cancel"), role: .cancel) {
                playlistToDelete = nil
            }
        } message: {
            Text(playlistToDelete?.name ?? "")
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
                let didAccess = SecurityScopeManager.shared.startAccessing(url)
                defer {
                    if didAccess {
                        SecurityScopeManager.shared.stopAccessing(url)
                    }
                }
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
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("UserArtworkDidChange"))) { _ in
            artworkVersion += 1
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedPlaylist != nil },
            set: { if !$0 { selectedPlaylist = nil } }
        )) {
            if let playlist = selectedPlaylist {
                let livePlaylist = smartVM.playlists.first(where: { $0.id == playlist.id }) ?? playlist
                IOSSmartPlaylistDetailView(
                    playlist: livePlaylist,
                    smartVM: smartVM,
                    libraryVM: libraryVM,
                    playerVM: playerVM,
                    onEdit: {
                        editingPlaylist = livePlaylist
                        showingEditor = true
                    }
                )
            }
        }
    }

    // MARK: - Smart Playlist Card

    private func smartPlaylistCard(
        playlist: SmartPlaylist,
        count: Int,
        onTap: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        let customArtURL = UserArtworkManager.imageURL(for: .smartPlaylist(playlist.id))

        return Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    ZStack {
                        if let artURL = customArtURL {
                            IOSArtworkView(artURL: artURL, size: 48, cornerRadius: 14)
                                .id("\(playlist.id)-\(artworkVersion)")
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [theme.accentColor.opacity(0.85), theme.accentColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ))
                                .frame(width: 48, height: 48)

                            Image(systemName: playlist.icon.isEmpty ? "sparkles" : playlist.icon)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(.white)
                        }
                    }

                    Spacer()

                    Menu {
                        Button {
                            onPlay()
                        } label: {
                            Label(NSLocalizedString("play", comment: "Play"), systemImage: "play.fill")
                        }

                        Button {
                            onEdit()
                        } label: {
                            Label(NSLocalizedString("edit", comment: "Edit"), systemImage: "pencil")
                        }

                        Divider()

                        Button {
                            selectedArtworkType = .smartPlaylist(playlist.id)
                            showPresetPicker = true
                        } label: {
                            Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
                        }

                        Button {
                            selectedArtworkType = .smartPlaylist(playlist.id)
                            showArtworkPhotoPicker = true
                        } label: {
                            Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                        }

                        Button {
                            selectedArtworkType = .smartPlaylist(playlist.id)
                            showArtworkFilePicker = true
                        } label: {
                            Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                        }

                        if UserArtworkManager.load(for: .smartPlaylist(playlist.id)) != nil {
                            Button(role: .destructive) {
                                UserArtworkManager.delete(for: .smartPlaylist(playlist.id))
                                artworkVersion += 1
                            } label: {
                                Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                            }
                        }

                        Divider()

                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label(NSLocalizedString("delete", comment: "Delete"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color(uiColor: .secondaryLabel))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(uiColor: .label))
                        .lineLimit(1)

                    let countFormat = NSLocalizedString("tracks_count", comment: "%d tracks")
                    Text(String(format: countFormat, count))
                        .font(.system(size: 13))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    let rulesCount = playlist.rules.count
                    let badgeFormat = playlist.matchAll
                        ? NSLocalizedString("smart_rules_and_format", comment: "AND • %d rules")
                        : NSLocalizedString("smart_rules_or_format", comment: "OR • %d rules")
                    Text(String(format: badgeFormat, rulesCount))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(theme.accentColor.opacity(0.12))
                        .clipShape(Capsule())

                    Spacer()
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onPlay()
            } label: {
                Label(NSLocalizedString("play", comment: "Play"), systemImage: "play.fill")
            }

            Button {
                onEdit()
            } label: {
                Label(NSLocalizedString("edit", comment: "Edit"), systemImage: "pencil")
            }

            Divider()

            Button {
                selectedArtworkType = .smartPlaylist(playlist.id)
                showPresetPicker = true
            } label: {
                Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
            }

            Button {
                selectedArtworkType = .smartPlaylist(playlist.id)
                showArtworkPhotoPicker = true
            } label: {
                Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
            }

            Button {
                selectedArtworkType = .smartPlaylist(playlist.id)
                showArtworkFilePicker = true
            } label: {
                Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
            }

            if UserArtworkManager.load(for: .smartPlaylist(playlist.id)) != nil {
                Button(role: .destructive) {
                    UserArtworkManager.delete(for: .smartPlaylist(playlist.id))
                    artworkVersion += 1
                } label: {
                    Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                }
            }

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label(NSLocalizedString("delete", comment: "Delete"), systemImage: "trash")
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 48))
                .foregroundColor(theme.accentColor.opacity(0.6))
                .padding(.top, 40)

            Text(NSLocalizedString("no_smart_playlists", comment: "No smart playlists"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Color(uiColor: .label))

            Text(LocalizedStringKey("smart_playlists_empty_subtitle"))
                .font(.system(size: 14))
                .foregroundColor(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                editingPlaylist = nil
                showingEditor = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text(NSLocalizedString("create_smart_playlist", comment: "Create Smart Playlist"))
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(theme.accentColor)
                .foregroundColor(.white)
                .clipShape(Capsule())
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

// MARK: - Detail View

/// Displays the searchable matching tracks, multi-select controls, swipe actions, and header controls for a single Smart Playlist on iOS.
struct IOSSmartPlaylistDetailView: View {
    let playlist: SmartPlaylist
    @ObservedObject var smartVM: SmartPlaylistViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    let onEdit: () -> Void

    @EnvironmentObject private var multiSelect: IOSMultiSelectController
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var searchText: String = ""
    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil
    @State private var pushedTarget: IOSCollectionTarget? = nil

    @State private var artworkVersion: Int = 0
    @State private var selectedArtworkType: UserArtworkManager.ArtworkType? = nil
    @State private var showPresetPicker: Bool = false
    @State private var showArtworkPhotoPicker: Bool = false
    @State private var selectedArtworkPhotoItem: PhotosPickerItem? = nil
    @State private var showArtworkFilePicker: Bool = false

    @State private var visibleTrackIDs: Set<String> = []
    @State private var didRestoreScroll: Bool = false

    private var favKeySet: Set<String> {
        SmartPlaylistEngine.buildFavoriteKeySet(from: playerVM.favorites)
    }

    private var allTracks: [Track] {
        smartVM.tracks(
            for: playlist,
            library: libraryVM.tracks,
            favoriteURLs: favKeySet,
            useCache: true
        )
    }

    private var displayedTracks: [Track] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allTracks }
        return allTracks.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            $0.album.lowercased().contains(q) ||
            ($0.genre ?? "").lowercased().contains(q)
        }
    }

    private var contextID: String {
        "smart:\(playlist.id.uuidString)"
    }

    private var scrollKey: String {
        "smart_playlist_\(playlist.id.uuidString)"
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                // Hero Header
                Section {
                    VStack(spacing: 12) {
                        let customArtURL = UserArtworkManager.imageURL(for: .smartPlaylist(playlist.id))

                        ZStack(alignment: .bottomTrailing) {
                            if let artURL = customArtURL {
                                IOSArtworkView(artURL: artURL, size: 96, cornerRadius: 24)
                                    .id("\(playlist.id)-\(artworkVersion)")
                                    .shadow(color: Color.black.opacity(0.18), radius: 10, y: 6)
                            } else {
                                RoundedRectangle(cornerRadius: 24, style: .continuous)
                                    .fill(LinearGradient(
                                        colors: [theme.accentColor.opacity(0.85), theme.accentColor],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ))
                                    .frame(width: 96, height: 96)
                                    .shadow(color: theme.accentColor.opacity(0.3), radius: 10, y: 6)

                                Image(systemName: playlist.icon.isEmpty ? "sparkles" : playlist.icon)
                                    .font(.system(size: 44, weight: .medium))
                                    .foregroundColor(.white)
                            }

                            Menu {
                                Button {
                                    selectedArtworkType = .smartPlaylist(playlist.id)
                                    showPresetPicker = true
                                } label: {
                                    Label(NSLocalizedString("choose_from_presets", comment: "Choose from Presets"), systemImage: "photo.stack")
                                }

                                Button {
                                    selectedArtworkType = .smartPlaylist(playlist.id)
                                    showArtworkPhotoPicker = true
                                } label: {
                                    Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                }

                                Button {
                                    selectedArtworkType = .smartPlaylist(playlist.id)
                                    showArtworkFilePicker = true
                                } label: {
                                    Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                }

                                if UserArtworkManager.load(for: .smartPlaylist(playlist.id)) != nil {
                                    Divider()
                                    Button(role: .destructive) {
                                        UserArtworkManager.delete(for: .smartPlaylist(playlist.id))
                                        artworkVersion += 1
                                    } label: {
                                        Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                                    }
                                }
                            } label: {
                                Image(systemName: "camera.circle.fill")
                                    .font(.system(size: 24))
                                    .foregroundColor(.white)
                                    .background(Circle().fill(Color.black.opacity(0.6)))
                            }
                            .offset(x: 4, y: 4)
                        }

                        Text(playlist.name)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(Color(uiColor: .label))
                            .multilineTextAlignment(.center)

                        let countFormat = NSLocalizedString("tracks_count", comment: "%d tracks")
                        Text(String(format: countFormat, displayedTracks.count))
                            .font(.system(size: 14))
                            .foregroundColor(Color(uiColor: .secondaryLabel))

                        HStack(spacing: 12) {
                            Button {
                                if let first = displayedTracks.first {
                                    playerVM.startPlayback(track: first, from: displayedTracks, contextID: contextID)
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
                            .disabled(displayedTracks.isEmpty)

                            Button {
                                if let random = displayedTracks.randomElement() {
                                    let shuffled = displayedTracks.shuffled()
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
                            .disabled(displayedTracks.isEmpty)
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

                // Tracks List
                if displayedTracks.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: searchText.isEmpty ? "music.note" : "magnifyingglass")
                                .font(.system(size: 32))
                                .foregroundColor(Color(uiColor: .tertiaryLabel))
                            Text(searchText.isEmpty
                                 ? NSLocalizedString("smart_no_matching_tracks", comment: "No matching tracks")
                                 : NSLocalizedString("search_no_results", comment: "No results found"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Color(uiColor: .label))
                            if searchText.isEmpty {
                                Text(LocalizedStringKey("smart_adjust_rules_hint"))
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        let orderedIDs = displayedTracks.map { $0.id.uuidString }
                        ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { index, track in
                            let rowID = track.id.uuidString
                            VStack(spacing: 0) {
                                IOSTrackRowView(
                                    track: track,
                                    index: index,
                                    albumArtist: nil,
                                    isAlbumContext: false,
                                    contextID: contextID,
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
                                    onEditTags: { t in editingTrack = t },
                                    onAddToPlaylist: { t in playlistPickerTrack = t },
                                    onCheckBitrate: { t in IOSBitrateScanCoordinator.shared.enqueue(tracks: [t]) }
                                )

                                if index < displayedTracks.count - 1 {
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
            .reportImmersiveScroll()
            .searchable(text: $searchText, prompt: Text(LocalizedStringKey("search_placeholder")))
            .onAppear {
                smartVM.refreshCache(for: playlist, library: libraryVM.tracks, favoriteURLs: favKeySet)
                if !didRestoreScroll,
                   searchText.isEmpty,
                   let savedID = ScrollPositionManager.shared.get(key: scrollKey) {
                    didRestoreScroll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        proxy.scrollTo(savedID, anchor: .top)
                    }
                }
            }
        }
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: displayedTracks.map(\.id)) { _, _ in
            if multiSelect.isActive {
                multiSelect.updateAvailableTracks(displayedTracks)
            }
        }
        .onDisappear {
            if multiSelect.isActive {
                multiSelect.end()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 0, height: 0)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    onEdit()
                } label: {
                    Text(NSLocalizedString("edit", comment: "Edit"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(theme.accentColor)
                }

                Menu {
                    if !displayedTracks.isEmpty {
                        Button {
                            multiSelect.begin(tracks: displayedTracks)
                        } label: {
                            Label(NSLocalizedString("select", comment: "Select"), systemImage: "checkmark.circle")
                        }

                        Button {
                            IOSBitrateScanCoordinator.shared.enqueue(tracks: displayedTracks)
                        } label: {
                            Label(NSLocalizedString("check_bitrate", comment: "Check Bitrate"), systemImage: "waveform.path.ecg")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundColor(theme.accentColor)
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
                let didAccess = SecurityScopeManager.shared.startAccessing(url)
                defer {
                    if didAccess {
                        SecurityScopeManager.shared.stopAccessing(url)
                    }
                }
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
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("UserArtworkDidChange"))) { _ in
            artworkVersion += 1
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
