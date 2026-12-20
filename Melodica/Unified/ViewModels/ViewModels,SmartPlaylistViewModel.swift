// ViewModels,SmartPlaylistViewModel.swift
// ViewModel managing Smart Playlists, rule evaluation caching, and persistence.

import SwiftUI
import Combine

/// Manages Smart Playlist definitions, cached track evaluation results, and disk storage.
@MainActor
final class SmartPlaylistViewModel: ObservableObject {
    static let shared = SmartPlaylistViewModel()

    @Published var playlists: [SmartPlaylist] = []

    private var trackCache: [UUID: [String]] = [:]
    private var cancellables = Set<AnyCancellable>()

    private var smartURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("smart_playlists.json")
    }

    private var cacheURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("smart_playlists_cache.json")
    }

    init() {
        load()
        loadCache()
        NotificationCenter.default.publisher(for: .appDataDidReset)
            .sink { [weak self] _ in
                self?.resetAll()
            }
            .store(in: &cancellables)
    }

    /// Clears all smart playlists and evaluated track caches in memory and on disk.
    func resetAll() {
        playlists.removeAll()
        trackCache.removeAll()
        try? FileManager.default.removeItem(at: smartURL)
        try? FileManager.default.removeItem(at: cacheURL)
    }

    // MARK: - Tracks by Cache or Rules

    /// Returns tracks matching the smart playlist, using cached results when available.
    func tracks(
        for playlist: SmartPlaylist,
        library: [Track],
        favoriteURLs: Set<String>,
        useCache: Bool = true
    ) -> [Track] {
        if useCache, let cachedPaths = trackCache[playlist.id] {
            return resolveTracks(from: cachedPaths, library: library)
        }

        return computeTracks(
            for: playlist,
            library: library,
            favoriteURLs: favoriteURLs
        )
    }

    /// Recomputes and caches the matching tracks for a single smart playlist.
    func refreshCache(
        for playlist: SmartPlaylist,
        library: [Track],
        favoriteURLs: Set<String>
    ) {
        let computed = computeTracks(
            for: playlist,
            library: library,
            favoriteURLs: favoriteURLs
        )

        trackCache[playlist.id] = computed.map { trackIdentifier(for: $0) }
        saveCache()
    }

    /// Recomputes and caches matching tracks for all smart playlists.
    func refreshAllCaches(
        library: [Track],
        favoriteURLs: Set<String>
    ) {
        for playlist in playlists {
            let computed = computeTracks(
                for: playlist,
                library: library,
                favoriteURLs: favoriteURLs
            )
            trackCache[playlist.id] = computed.map { trackIdentifier(for: $0) }
        }
        saveCache()
    }

    private func trackIdentifier(for track: Track) -> String {
        if let hash = track.smartHash, !hash.isEmpty {
            return hash
        }
        if let fragment = track.url.fragment, !fragment.isEmpty {
            return "\(track.url.path)#\(fragment)"
        }
        return track.url.path
    }

    // MARK: - Rule Evaluation

    /// Filters library tracks using `SmartPlaylistEngine` for a given smart playlist.
    private func computeTracks(
        for playlist: SmartPlaylist,
        library: [Track],
        favoriteURLs: Set<String>
    ) -> [Track] {
        library.filter {
            SmartPlaylistEngine.evaluate(
                $0,
                rules: playlist.rules,
                matchAll: playlist.matchAll,
                favoriteURLs: favoriteURLs
            )
        }
    }

    // MARK: - Path to Track Resolution

    /// Resolves cached track identifiers or paths back into live `Track` models.
    private func resolveTracks(
        from paths: [String],
        library: [Track]
    ) -> [Track] {
        var resolved: [Track] = []

        for path in paths {
            if let track = library.first(where: { $0.smartHash == path }) {
                resolved.append(track)
            } else if let track = library.first(where: {
                if let fragment = $0.url.fragment, !fragment.isEmpty {
                    return "\($0.url.path)#\(fragment)" == path
                }
                return false
            }) {
                resolved.append(track)
            } else if let track = library.first(where: { $0.url.path == path && $0.url.fragment == nil }) {
                resolved.append(track)
            } else if let track = library.first(where: {
                $0.url.lastPathComponent == URL(fileURLWithPath: path).lastPathComponent && $0.url.fragment == nil
            }) {
                resolved.append(track)
            }
        }

        return resolved
    }

    // MARK: - CRUD

    /// Appends a new smart playlist and saves to disk.
    func add(_ playlist: SmartPlaylist) {
        playlists.append(playlist)
        save()
    }

    /// Updates an existing smart playlist and saves to disk.
    func update(_ playlist: SmartPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else {
            return
        }
        playlists[index] = playlist
        save()
    }

    /// Deletes a smart playlist and its cached track list.
    func delete(_ playlist: SmartPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        trackCache.removeValue(forKey: playlist.id)
        save()
        saveCache()
    }

    /// Replaces the entire smart playlists array and persists the change to disk.
    func replaceAll(_ newPlaylists: [SmartPlaylist]) {
        playlists = newPlaylists
        let validIDs = Set(newPlaylists.map(\.id))
        trackCache = trackCache.filter { validIDs.contains($0.key) }
        save()
        saveCache()
    }

    // MARK: - Playlist Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(playlists) else { return }
        try? data.write(to: smartURL, options: .atomicWrite)
    }

    private func load() {
        guard
            let data = try? Data(contentsOf: smartURL),
            let decoded = try? JSONDecoder().decode([SmartPlaylist].self, from: data)
        else {
            return
        }
        playlists = decoded
    }

    // MARK: - Track Cache Persistence

    private func saveCache() {
        let cache = trackCache.map {
            SmartPlaylistCache(
                playlistID: $0.key,
                trackPaths: $0.value,
                updatedAt: Date()
            )
        }

        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomicWrite)
    }

    private func loadCache() {
        guard
            let data = try? Data(contentsOf: cacheURL),
            let decoded = try? JSONDecoder().decode([SmartPlaylistCache].self, from: data)
        else {
            return
        }

        trackCache = Dictionary(
            uniqueKeysWithValues: decoded.map { ($0.playlistID, $0.trackPaths) }
        )
    }
}

/// Serializable cache entry storing evaluated track keys for a smart playlist.
struct SmartPlaylistCache: Codable {
    let playlistID: UUID
    let trackPaths: [String]
    let updatedAt: Date
}
