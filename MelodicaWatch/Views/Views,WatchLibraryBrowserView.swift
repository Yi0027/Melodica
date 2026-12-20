// Views,WatchLibraryBrowserView.swift
// Apple Watch library navigation view with cached full library (Tracks, Albums, Artists, Genres),
// sorting, optional cached artwork thumbnails, native voice search (.searchable), Queue, Favorites, Recommendations, and Playlists.

import SwiftUI

/// Grouping category inside the full cached Apple Watch media library.
enum WatchLibraryGroupKind: Hashable {
    case albums
    case artists
    case genres

    var titleKey: String {
        switch self {
        case .albums: return "albums"
        case .artists: return "artists"
        case .genres: return "genres"
        }
    }

    var scopeType: String {
        switch self {
        case .albums: return "album"
        case .artists: return "artist"
        case .genres: return "genre"
        }
    }

    var fallbackIcon: String {
        switch self {
        case .albums: return "square.stack.fill"
        case .artists: return "music.mic"
        case .genres: return "guitars.fill"
        }
    }

    var fallbackTitleKey: String {
        switch self {
        case .albums: return "unknown_album"
        case .artists: return "unknown_artist"
        case .genres: return "unknown_genre"
        }
    }
}

private enum WatchTrackSortOption: String, CaseIterable, Identifiable {
    case title
    case artist
    case album
    case favoritesFirst

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .title: return "watch_sort_title"
        case .artist: return "watch_sort_artist"
        case .album: return "watch_sort_album"
        case .favoritesFirst: return "watch_sort_favorites"
        }
    }
}

private enum WatchGroupSortOption: String, CaseIterable, Identifiable {
    case title
    case artist
    case trackCount

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .title: return "watch_sort_title"
        case .artist: return "watch_sort_artist"
        case .trackCount: return "watch_sort_count"
        }
    }
}

private struct WatchLibraryGroupItem: Identifiable, Hashable {
    let rawKey: String
    let displayTitle: String
    let subtitle: String
    let representativeTrackID: String
    let trackCount: Int

    var id: String { rawKey }
}

/// Provides watchOS navigation across the cached iPhone media library, voice search, and collections.
struct WatchLibraryBrowserView: View {
    @ObservedObject var client: WatchSessionClient
    var onTrackStarted: () -> Void

    @State private var searchText: String = ""
    @State private var matchingTracks: [WatchLibraryTrackDTO] = []
    @State private var matchingAlbums: [WatchLibraryGroupItem] = []
    @State private var matchingArtists: [WatchLibraryGroupItem] = []

    @State private var albumCount: Int = 0
    @State private var artistCount: Int = 0
    @State private var genreCount: Int = 0

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                if !trimmedSearch.isEmpty {
                    searchResultsContent
                } else {
                    mainLibraryContent
                }
            }
            .searchable(text: $searchText, prompt: Text(LocalizedStringKey("watch_search_placeholder")))
            .navigationTitle(Text(LocalizedStringKey("watch_library")).foregroundColor(client.accentColor))
            .onAppear {
                recomputeGroupCounts()
                if !trimmedSearch.isEmpty {
                    updateSearchResults()
                }
                if client.catalog.queue.isEmpty && client.catalog.favorites.isEmpty && client.catalog.playlists.isEmpty {
                    client.requestCatalog()
                }
                if client.libraryTracks.isEmpty {
                    client.requestLibraryIndex()
                }
            }
            .onChange(of: client.libraryRevision) { _, _ in
                recomputeGroupCounts()
                if !trimmedSearch.isEmpty {
                    updateSearchResults()
                }
            }
            .onChange(of: client.libraryTracks.count) { _, _ in
                recomputeGroupCounts()
                if !trimmedSearch.isEmpty {
                    updateSearchResults()
                }
            }
            .onChange(of: searchText) { _, _ in
                updateSearchResults()
            }
        }
        .tint(client.accentColor)
    }

    // MARK: - Root Sections

    @ViewBuilder
    private var mainLibraryContent: some View {
        if !client.isReachable {
            Section {
                HStack(spacing: 6) {
                    Image(systemName: "iphone.slash")
                        .foregroundColor(.orange)
                    Text(LocalizedStringKey("watch_open_iphone_hint"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }

        // Full cached Media Library (Tracks / Albums / Artists / Genres)
        Section(header: Text(LocalizedStringKey("library"))) {
            NavigationLink {
                WatchAllTracksView(client: client, onTrackStarted: onTrackStarted)
            } label: {
                categoryRow(titleKey: "tracks", icon: "music.note", count: client.libraryTracks.count)
            }

            NavigationLink {
                WatchLibraryGroupsView(kind: .albums, client: client, onTrackStarted: onTrackStarted)
            } label: {
                categoryRow(titleKey: "albums", icon: "square.stack.fill", count: albumCount)
            }

            NavigationLink {
                WatchLibraryGroupsView(kind: .artists, client: client, onTrackStarted: onTrackStarted)
            } label: {
                categoryRow(titleKey: "artists", icon: "music.mic", count: artistCount)
            }

            NavigationLink {
                WatchLibraryGroupsView(kind: .genres, client: client, onTrackStarted: onTrackStarted)
            } label: {
                categoryRow(titleKey: "genres", icon: "guitars.fill", count: genreCount)
            }
        }

        // Queue, Recommendations, Favorites
        Section {
            NavigationLink {
                WatchTrackListView(
                    titleKey: "queue",
                    tracks: client.catalog.queue,
                    emptyKey: "queue_empty",
                    client: client,
                    onSelectTrack: { track in
                        client.playQueueTrack(id: track.id)
                        onTrackStarted()
                    }
                )
            } label: {
                categoryRow(titleKey: "queue", icon: "list.bullet", count: client.catalog.queue.count)
            }

            NavigationLink {
                WatchTrackListView(
                    titleKey: "watch_mixed_for_you",
                    tracks: client.catalog.recommendations,
                    emptyKey: "no_recommendations_yet",
                    client: client,
                    onPlayAll: { shuffle in
                        client.playRecommendation(id: nil, shuffle: shuffle)
                        onTrackStarted()
                    },
                    onSelectTrack: { track in
                        client.playRecommendation(id: track.id)
                        onTrackStarted()
                    }
                )
            } label: {
                categoryRow(titleKey: "recommendations", icon: "sparkles", count: client.catalog.recommendations.count)
            }

            NavigationLink {
                WatchTrackListView(
                    titleKey: "favorites",
                    tracks: client.catalog.favorites,
                    emptyKey: "no_favorite_tracks",
                    client: client,
                    onPlayAll: { shuffle in
                        client.playFavorite(id: nil, shuffle: shuffle)
                        onTrackStarted()
                    },
                    onSelectTrack: { track in
                        client.playFavorite(id: track.id)
                        onTrackStarted()
                    }
                )
            } label: {
                categoryRow(titleKey: "favorites", icon: "star.fill", count: client.catalog.favorites.count)
            }
        }

        // Playlists
        Section(header: Text(LocalizedStringKey("playlists"))) {
            if client.catalog.playlists.isEmpty {
                Text(LocalizedStringKey("no_playlists_yet"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(client.catalog.playlists) { playlist in
                    NavigationLink {
                        WatchCollectionDetailView(
                            collection: playlist,
                            client: client,
                            onTrackStarted: onTrackStarted
                        )
                    } label: {
                        collectionRow(playlist)
                    }
                }
            }
        }

        // Smart Playlists
        Section(header: Text(LocalizedStringKey("smart_playlists"))) {
            if client.catalog.smartPlaylists.isEmpty {
                Text(LocalizedStringKey("no_smart_playlists"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(client.catalog.smartPlaylists) { smartPlaylist in
                    NavigationLink {
                        WatchCollectionDetailView(
                            collection: smartPlaylist,
                            client: client,
                            onTrackStarted: onTrackStarted
                        )
                    } label: {
                        collectionRow(smartPlaylist)
                    }
                }
            }
        }

        // Artwork Caching Setting & Sync Refresh
        Section {
            Toggle(isOn: $client.showLibraryArtwork) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("watch_show_library_artwork"))
                        .font(.system(size: 13.5, weight: .medium))
                    Text(LocalizedStringKey("watch_show_library_artwork_hint"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
            }
            .tint(client.accentColor)

            Button {
                client.requestCatalog()
                client.requestLibraryIndex(force: true)
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise")
                        .foregroundColor(client.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(LocalizedStringKey("refresh"))
                            .font(.system(size: 14))
                        if !client.libraryTracks.isEmpty {
                            Text("\(client.libraryTracks.count) \(client.localized("watch_cached_tracks"))")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }
                    }
                    if client.isLoadingCatalog || client.isLoadingLibraryIndex {
                        Spacer()
                        ProgressView()
                    }
                }
            }
        }
    }

    // MARK: - Search Results

    @ViewBuilder
    private var searchResultsContent: some View {
        if matchingArtists.isEmpty && matchingAlbums.isEmpty && matchingTracks.isEmpty {
            Text(LocalizedStringKey("no_results"))
                .font(.caption)
                .foregroundColor(.secondary)
        } else {
            if !matchingArtists.isEmpty {
                Section(header: Text(LocalizedStringKey("artists"))) {
                    ForEach(matchingArtists) { item in
                        NavigationLink {
                            WatchGroupTracksView(
                                kind: .artists,
                                rawKey: item.rawKey,
                                displayTitle: item.displayTitle,
                                client: client,
                                onTrackStarted: onTrackStarted
                            )
                        } label: {
                            groupRow(item, kind: .artists)
                        }
                    }
                }
            }

            if !matchingAlbums.isEmpty {
                Section(header: Text(LocalizedStringKey("albums"))) {
                    ForEach(matchingAlbums) { item in
                        NavigationLink {
                            WatchGroupTracksView(
                                kind: .albums,
                                rawKey: item.rawKey,
                                displayTitle: item.displayTitle,
                                client: client,
                                onTrackStarted: onTrackStarted
                            )
                        } label: {
                            groupRow(item, kind: .albums)
                        }
                    }
                }
            }

            if !matchingTracks.isEmpty {
                Section(header: Text(LocalizedStringKey("tracks"))) {
                    ForEach(matchingTracks) { track in
                        Button {
                            client.playLibraryTrack(id: track.id, scope: "all")
                            onTrackStarted()
                        } label: {
                            WatchLibraryTrackRow(track: track, client: client)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func categoryRow(titleKey: String, icon: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(client.accentColor)
                .frame(width: 20)

            Text(LocalizedStringKey(titleKey))
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)

            Spacer()

            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func collectionRow(_ collection: WatchCollectionDTO) -> some View {
        HStack(spacing: 8) {
            Image(systemName: collection.icon)
                .foregroundColor(client.accentColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(collection.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)

                Text("\(collection.trackCount)")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func groupRow(_ item: WatchLibraryGroupItem, kind: WatchLibraryGroupKind) -> some View {
        HStack(spacing: 8) {
            if client.showLibraryArtwork {
                WatchCachedThumbnailView(
                    trackID: item.representativeTrackID,
                    fallbackIcon: kind.fallbackIcon,
                    client: client
                )
            } else {
                Image(systemName: kind.fallbackIcon)
                    .foregroundColor(client.accentColor)
                    .frame(width: 20)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayTitle)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Text(item.subtitle.isEmpty ? "\(item.trackCount)" : "\(item.subtitle) · \(item.trackCount)")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func recomputeGroupCounts() {
        let tracks = client.libraryTracks
        albumCount = Set(tracks.map(\.album)).count
        artistCount = Set(tracks.map(\.artist)).count
        genreCount = Set(tracks.map(\.genre)).count
    }

    private func updateSearchResults() {
        let query = trimmedSearch
        guard !query.isEmpty else {
            matchingTracks = []
            matchingAlbums = []
            matchingArtists = []
            return
        }

        let tracks = client.libraryTracks
        matchingTracks = Array(
            tracks.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.artist.localizedCaseInsensitiveContains(query)
                    || $0.album.localizedCaseInsensitiveContains(query)
            }
            .prefix(50)
        )

        let allAlbums = buildLibraryGroups(
            kind: .albums,
            from: tracks,
            sort: .title,
            fallbackTitle: client.localized(WatchLibraryGroupKind.albums.fallbackTitleKey)
        )
        matchingAlbums = Array(
            allAlbums.filter {
                $0.displayTitle.localizedCaseInsensitiveContains(query)
                    || $0.subtitle.localizedCaseInsensitiveContains(query)
            }
            .prefix(20)
        )

        let allArtists = buildLibraryGroups(
            kind: .artists,
            from: tracks,
            sort: .title,
            fallbackTitle: client.localized(WatchLibraryGroupKind.artists.fallbackTitleKey)
        )
        matchingArtists = Array(
            allArtists.filter { $0.displayTitle.localizedCaseInsensitiveContains(query) }
                .prefix(20)
        )
    }
}

// MARK: - Grouping & Thumbnail Helpers

private func buildLibraryGroups(
    kind: WatchLibraryGroupKind,
    from tracks: [WatchLibraryTrackDTO],
    sort: WatchGroupSortOption,
    fallbackTitle: String
) -> [WatchLibraryGroupItem] {
    struct Accumulator {
        let rawKey: String
        let displayTitle: String
        var representativeTrackID: String
        var count: Int
        var artists: Set<String>
    }

    var map: [String: Accumulator] = [:]
    let fallback = fallbackTitle

    for track in tracks {
        let rawKey: String
        switch kind {
        case .albums: rawKey = track.album
        case .artists: rawKey = track.artist
        case .genres: rawKey = track.genre
        }

        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmed.isEmpty ? fallback : trimmed

        if var existing = map[rawKey] {
            existing.count += 1
            if !track.artist.isEmpty {
                existing.artists.insert(track.artist)
            }
            map[rawKey] = existing
        } else {
            let artistSet: Set<String> = track.artist.isEmpty ? [] : [track.artist]
            map[rawKey] = Accumulator(
                rawKey: rawKey,
                displayTitle: displayTitle,
                representativeTrackID: track.id,
                count: 1,
                artists: artistSet
            )
        }
    }

    var items: [WatchLibraryGroupItem] = map.values.map { acc in
        let subtitle: String
        if kind == .albums {
            subtitle = acc.artists.count == 1 ? (acc.artists.first ?? "") : (acc.artists.isEmpty ? "" : "\(acc.artists.count)")
        } else {
            subtitle = ""
        }
        return WatchLibraryGroupItem(
            rawKey: acc.rawKey,
            displayTitle: acc.displayTitle,
            subtitle: subtitle,
            representativeTrackID: acc.representativeTrackID,
            trackCount: acc.count
        )
    }

    items.sort { lhs, rhs in
        switch sort {
        case .trackCount:
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        case .artist where kind == .albums:
            let subCmp = lhs.subtitle.localizedCaseInsensitiveCompare(rhs.subtitle)
            if subCmp != .orderedSame { return subCmp == .orderedAscending }
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        default:
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    return items
}

/// Renders an optional cached 80x80 artwork thumbnail on Apple Watch when enabled by user setting.
private struct WatchCachedThumbnailView: View {
    let trackID: String
    let fallbackIcon: String
    @ObservedObject var client: WatchSessionClient

    var body: some View {
        Group {
            if let image = client.thumbnailImages[trackID] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.gray.opacity(0.24)
                    Image(systemName: fallbackIcon)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onAppear {
            client.requestThumbnailIfNeeded(for: trackID)
        }
    }
}

/// Shared Play / Shuffle action row used across all track list headers.
private struct WatchPlayShuffleRow: View {
    let accentColor: Color
    let onPlay: () -> Void
    let onShuffle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onPlay) {
                Label(LocalizedStringKey("play"), systemImage: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(accentColor)

            Button(action: onShuffle) {
                Image(systemName: "shuffle")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.bordered)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
        .listRowBackground(Color.clear)
    }
}

/// Reusable cached track row highlighting currently playing track and favorites.
private struct WatchLibraryTrackRow: View {
    let track: WatchLibraryTrackDTO
    @ObservedObject var client: WatchSessionClient

    var body: some View {
        let isPlayingThis = (client.state.trackID == track.id)
        HStack(spacing: 8) {
            if client.showLibraryArtwork {
                WatchCachedThumbnailView(trackID: track.id, fallbackIcon: "music.note", client: client)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13.5, weight: isPlayingThis ? .bold : .medium))
                    .foregroundColor(isPlayingThis ? client.accentColor : .primary)
                    .lineLimit(1)

                Text(track.artist.isEmpty ? client.localized("unknown_artist") : track.artist)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isPlayingThis {
                Image(systemName: "waveform")
                    .font(.system(size: 12))
                    .foregroundColor(client.accentColor)
            } else if track.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 10))
                    .foregroundColor(client.accentColor.opacity(0.85))
            }
        }
    }
}

// MARK: - Full Library Subviews

/// Full cached track list with Play/Shuffle All and local sort options.
private struct WatchAllTracksView: View {
    @ObservedObject var client: WatchSessionClient
    var onTrackStarted: () -> Void

    @State private var sortOption: WatchTrackSortOption = .title
    @State private var sortedTracks: [WatchLibraryTrackDTO] = []

    var body: some View {
        List {
            if !sortedTracks.isEmpty {
                Section {
                    WatchPlayShuffleRow(
                        accentColor: client.accentColor,
                        onPlay: {
                            client.playLibraryGroup(groupType: "all", name: "", shuffle: false)
                            onTrackStarted()
                        },
                        onShuffle: {
                            client.playLibraryGroup(groupType: "all", name: "", shuffle: true)
                            onTrackStarted()
                        }
                    )

                    Picker(selection: $sortOption) {
                        ForEach(WatchTrackSortOption.allCases) { option in
                            Text(LocalizedStringKey(option.titleKey)).tag(option)
                        }
                    } label: {
                        Label(LocalizedStringKey("watch_sort"), systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 13))
                    }
                }
            }

            if sortedTracks.isEmpty {
                if client.isLoadingLibraryIndex {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else {
                    Text(LocalizedStringKey("no_results"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(sortedTracks) { track in
                    Button {
                        client.playLibraryTrack(id: track.id, scope: "all")
                        onTrackStarted()
                    } label: {
                        WatchLibraryTrackRow(track: track, client: client)
                    }
                }
            }
        }
        .navigationTitle(Text(LocalizedStringKey("tracks")).foregroundColor(client.accentColor))
        .onAppear {
            recomputeSortedTracks()
            if client.libraryTracks.isEmpty {
                client.requestLibraryIndex()
            }
        }
        .onChange(of: sortOption) { _, _ in
            recomputeSortedTracks()
        }
        .onChange(of: client.libraryRevision) { _, _ in
            recomputeSortedTracks()
        }
    }

    private func recomputeSortedTracks() {
        sortedTracks = client.libraryTracks.sorted { lhs, rhs in
            switch sortOption {
            case .title:
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .artist:
                let c = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist)
                if c != .orderedSame { return c == .orderedAscending }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .album:
                let c = lhs.album.localizedCaseInsensitiveCompare(rhs.album)
                if c != .orderedSame { return c == .orderedAscending }
                let n1 = lhs.trackNumber ?? Int.max
                let n2 = rhs.trackNumber ?? Int.max
                if n1 != n2 { return n1 < n2 }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .favoritesFirst:
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }
}

/// Shared grouped list view for Albums, Artists, and Genres with sorting.
private struct WatchLibraryGroupsView: View {
    let kind: WatchLibraryGroupKind
    @ObservedObject var client: WatchSessionClient
    var onTrackStarted: () -> Void

    @State private var sortOption: WatchGroupSortOption = .title
    @State private var groups: [WatchLibraryGroupItem] = []

    private var availableSorts: [WatchGroupSortOption] {
        switch kind {
        case .albums:
            return [.title, .artist, .trackCount]
        case .artists, .genres:
            return [.title, .trackCount]
        }
    }

    var body: some View {
        List {
            if !groups.isEmpty {
                Section {
                    Picker(selection: $sortOption) {
                        ForEach(availableSorts) { option in
                            Text(LocalizedStringKey(option.titleKey)).tag(option)
                        }
                    } label: {
                        Label(LocalizedStringKey("watch_sort"), systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 13))
                    }
                }
            }

            if groups.isEmpty {
                if client.isLoadingLibraryIndex {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else {
                    Text(LocalizedStringKey("no_results"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(groups) { item in
                    NavigationLink {
                        WatchGroupTracksView(
                            kind: kind,
                            rawKey: item.rawKey,
                            displayTitle: item.displayTitle,
                            client: client,
                            onTrackStarted: onTrackStarted
                        )
                    } label: {
                        HStack(spacing: 8) {
                            if client.showLibraryArtwork {
                                WatchCachedThumbnailView(
                                    trackID: item.representativeTrackID,
                                    fallbackIcon: kind.fallbackIcon,
                                    client: client
                                )
                            } else {
                                Image(systemName: kind.fallbackIcon)
                                    .foregroundColor(client.accentColor)
                                    .frame(width: 20)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.displayTitle)
                                    .font(.system(size: 14, weight: .medium))
                                    .lineLimit(1)

                                Text(item.subtitle.isEmpty ? "\(item.trackCount)" : "\(item.subtitle) · \(item.trackCount)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(LocalizedStringKey(kind.titleKey)).foregroundColor(client.accentColor))
        .onAppear {
            recomputeGroups()
            if client.libraryTracks.isEmpty {
                client.requestLibraryIndex()
            }
        }
        .onChange(of: sortOption) { _, _ in
            recomputeGroups()
        }
        .onChange(of: client.libraryRevision) { _, _ in
            recomputeGroups()
        }
        .onChange(of: client.state.appLanguage) { _, _ in
            recomputeGroups()
        }
    }

    private func recomputeGroups() {
        groups = buildLibraryGroups(
            kind: kind,
            from: client.libraryTracks,
            sort: sortOption,
            fallbackTitle: client.localized(kind.fallbackTitleKey)
        )
    }
}

/// Shows tracks belonging to a selected Album, Artist, or Genre with Play/Shuffle All.
private struct WatchGroupTracksView: View {
    let kind: WatchLibraryGroupKind
    let rawKey: String
    let displayTitle: String
    @ObservedObject var client: WatchSessionClient
    var onTrackStarted: () -> Void

    @State private var tracks: [WatchLibraryTrackDTO] = []

    var body: some View {
        List {
            if !tracks.isEmpty {
                Section {
                    WatchPlayShuffleRow(
                        accentColor: client.accentColor,
                        onPlay: {
                            client.playLibraryGroup(groupType: kind.scopeType, name: rawKey, shuffle: false)
                            onTrackStarted()
                        },
                        onShuffle: {
                            client.playLibraryGroup(groupType: kind.scopeType, name: rawKey, shuffle: true)
                            onTrackStarted()
                        }
                    )
                }
            }

            ForEach(tracks) { track in
                Button {
                    client.playLibraryTrack(id: track.id, scope: "\(kind.scopeType):\(rawKey)")
                    onTrackStarted()
                } label: {
                    WatchLibraryTrackRow(track: track, client: client)
                }
            }
        }
        .navigationTitle(Text(displayTitle).foregroundColor(client.accentColor))
        .onAppear {
            recomputeTracks()
        }
        .onChange(of: client.libraryRevision) { _, _ in
            recomputeTracks()
        }
    }

    private func recomputeTracks() {
        let filtered = client.libraryTracks.filter { track in
            switch kind {
            case .albums: return track.album == rawKey
            case .artists: return track.artist == rawKey
            case .genres: return track.genre == rawKey
            }
        }
        tracks = filtered.sorted { lhs, rhs in
            switch kind {
            case .albums:
                let n1 = lhs.trackNumber ?? Int.max
                let n2 = rhs.trackNumber ?? Int.max
                if n1 != n2 { return n1 < n2 }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .artists:
                let albCmp = lhs.album.localizedCaseInsensitiveCompare(rhs.album)
                if albCmp != .orderedSame { return albCmp == .orderedAscending }
                let n1 = lhs.trackNumber ?? Int.max
                let n2 = rhs.trackNumber ?? Int.max
                if n1 != n2 { return n1 < n2 }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            case .genres:
                let artCmp = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist)
                if artCmp != .orderedSame { return artCmp == .orderedAscending }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }
}

// MARK: - Collection / Queue Subviews

/// Reusable track list view inside Watch navigation stack (for Queue, Recommendations, Favorites).
private struct WatchTrackListView: View {
    let titleKey: String
    let tracks: [WatchTrackDTO]
    let emptyKey: String
    @ObservedObject var client: WatchSessionClient
    var onPlayAll: ((Bool) -> Void)? = nil
    var onSelectTrack: (WatchTrackDTO) -> Void

    var body: some View {
        List {
            if let onPlayAll, !tracks.isEmpty {
                Section {
                    WatchPlayShuffleRow(
                        accentColor: client.accentColor,
                        onPlay: { onPlayAll(false) },
                        onShuffle: { onPlayAll(true) }
                    )
                }
            }

            if tracks.isEmpty {
                Text(LocalizedStringKey(emptyKey))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(tracks) { track in
                    let isPlayingThis = (client.state.trackID == track.id
                                         || client.state.trackID == String(track.id.dropFirst(2)))
                    Button {
                        onSelectTrack(track)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.system(size: 13.5, weight: isPlayingThis ? .bold : .medium))
                                    .foregroundColor(isPlayingThis ? client.accentColor : .primary)
                                    .lineLimit(1)

                                Text(track.artist.isEmpty ? client.localized("unknown_artist") : track.artist)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            if isPlayingThis {
                                Image(systemName: "waveform")
                                    .font(.system(size: 12))
                                    .foregroundColor(client.accentColor)
                            } else if track.isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(client.accentColor.opacity(0.85))
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(LocalizedStringKey(titleKey)).foregroundColor(client.accentColor))
    }
}

/// Loads and displays tracks belonging to a user playlist or smart playlist on Apple Watch.
private struct WatchCollectionDetailView: View {
    let collection: WatchCollectionDTO
    @ObservedObject var client: WatchSessionClient
    var onTrackStarted: () -> Void

    private var cacheKey: String {
        client.collectionCacheKey(id: collection.id, isSmart: collection.isSmart)
    }

    private var tracks: [WatchTrackDTO] {
        client.collectionTracks[cacheKey] ?? []
    }

    var body: some View {
        List {
            Section {
                WatchPlayShuffleRow(
                    accentColor: client.accentColor,
                    onPlay: {
                        if collection.isSmart {
                            client.playSmartPlaylist(id: collection.id, shuffle: false)
                        } else {
                            client.playPlaylist(name: collection.name, shuffle: false)
                        }
                        onTrackStarted()
                    },
                    onShuffle: {
                        if collection.isSmart {
                            client.playSmartPlaylist(id: collection.id, shuffle: true)
                        } else {
                            client.playPlaylist(name: collection.name, shuffle: true)
                        }
                        onTrackStarted()
                    }
                )
            }

            if client.loadingCollectionID == cacheKey && tracks.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else {
                ForEach(tracks) { track in
                    let isCurrent = (client.state.trackID == track.id)
                    Button {
                        if collection.isSmart {
                            client.playSmartPlaylist(id: collection.id, trackID: track.id)
                        } else {
                            client.playPlaylist(name: collection.name, trackID: track.id)
                        }
                        onTrackStarted()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.system(size: 13.5, weight: isCurrent ? .bold : .medium))
                                    .foregroundColor(isCurrent ? client.accentColor : .primary)
                                    .lineLimit(1)

                                Text(track.artist)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if isCurrent {
                                Image(systemName: "waveform")
                                    .font(.system(size: 12))
                                    .foregroundColor(client.accentColor)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(collection.name).foregroundColor(client.accentColor))
        .onAppear {
            client.requestCollectionTracks(collection)
        }
    }
}
