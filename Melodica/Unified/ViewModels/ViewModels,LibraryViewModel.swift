// ViewModels,LibraryViewModel.swift
// Manages the audio library, folder scanning, background artwork/waveform enrichment, CUE sheets, and playlists.

import SwiftUI
import Combine

/// Primary ViewModel managing library tracks, watched folders, search/sort filtering, and background metadata enrichment.
@MainActor
final class LibraryViewModel: ObservableObject {
    static weak var shared: LibraryViewModel?
    @Published var tracks: [Track] = []
    @Published var playlists: [(name: String, tracks: [Track])] = []
    @Published var searchText = "" {
        didSet {
            updateFilteredTracks()
            NotificationCenter.default.post(name: .clearTrackSelection, object: nil)
        }
    }
    @Published var sortField: Track.SortField = .album {
        didSet { updateFilteredTracks() }
    }
    @Published var sortAscending = true {
        didSet { updateFilteredTracks() }
    }
    @Published var isLoading = false
    @Published var isScanning = false
    @Published var watchedFolders: [(url: URL, isVisible: Bool)] = []
    
    @Published var isRestoring = false
    @Published var isEnriching = false
    @Published var enrichProgress: (current: Int, total: Int) = (0, 0)
    @Published var enrichPhase: Int = 1

    @Published var enrichElapsedTime: TimeInterval = 0
    @Published var folderQueueCount: Int = 0
    @Published var enrichFormattedTime: String = ""
    @Published var cueAlbums: [CUEAlbum] = []
    @Published var ratingWriteErrorAlert: String? = nil
    private var enrichLastRemaining: TimeInterval = 0

    private var enrichTimer: Timer?
    
    private var pendingFolderCount = 0
    private var folderQueue: [URL] = []
    private var isProcessingQueue = false
    private var isIncrementalScanRunning = false
    private var queueUsesIncremental = false
    private var activeScanTask: Task<Void, Never>?
    private var activeEnrichTask: Task<Void, Never>?
    
    private var tracksURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("tracks.json")
    }
    
    private let watcher = FolderWatcherService.shared
    @Published private(set) var watchModes: [String: FolderWatchMode] = [:]
    
    init() {
        LibraryViewModel.shared = self
        watcher.configure { [weak self] url in
            self?.handleFolderChange(url)
        }
    }
    
    @Published var albumGroups: [(album: String, artist: String, tracks: [Track], artURL: URL?)] = []
    @Published var artistGroups: [(artist: String, tracks: [Track], artURL: URL?)] = []
    @Published var genreGroups: [(genre: String, tracks: [Track], artURL: URL?)] = []

    /// Rebuilds album, artist, and genre groupings from the current `filteredTracks` list.
    private func recalculateGroups() {
        // albumGroups
        var newAlbumGroups: [(album: String, artist: String, tracks: [Track], artURL: URL?)] = []
        var seenAlbums: [String: Int] = [:]
        for track in filteredTracks {
            let key = "\(track.album)|\(track.albumArtist ?? track.artist)"
            if let idx = seenAlbums[key] {
                newAlbumGroups[idx].tracks.append(track)
                if newAlbumGroups[idx].artURL == nil, let art = track.albumArtURL {
                    newAlbumGroups[idx].artURL = art
                }
            } else {
                seenAlbums[key] = newAlbumGroups.count
                newAlbumGroups.append((album: track.album, artist: track.albumArtist ?? track.artist, tracks: [track], artURL: track.albumArtURL))
            }
        }
        for i in 0..<newAlbumGroups.count {
            newAlbumGroups[i].tracks.sort { (a, b) in (a.trackNumber ?? Int.max) < (b.trackNumber ?? Int.max) }
        }
        newAlbumGroups.sort { (a, b) in
            let albumCmp = a.album.localizedCompare(b.album)
            if albumCmp != .orderedSame {
                return sortAscending ? (albumCmp == .orderedAscending) : (albumCmp == .orderedDescending)
            }
            let artistCmp = a.artist.localizedCompare(b.artist)
            return sortAscending ? (artistCmp == .orderedAscending) : (artistCmp == .orderedDescending)
        }
        albumGroups = newAlbumGroups

        // artistGroups
        var newArtistGroups: [(artist: String, tracks: [Track], artURL: URL?)] = []
        var seenArtists: [String: Int] = [:]
        let unknownArtistGroup = NSLocalizedString("unknown_artist_group", comment: "")
        let unknownArtistLocalized = NSLocalizedString("unknown_artist", comment: "")
        for track in filteredTracks {
            let artists = track.artist
                .components(separatedBy: CharacterSet(charactersIn: "/,&;"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for artist in artists {
                let localizedArtist = (artist == unknownArtistLocalized || artist == "Неизвестный исполнитель" || artist == "Unknown artist")
                    ? unknownArtistGroup
                    : artist
                if let idx = seenArtists[localizedArtist] {
                    newArtistGroups[idx].tracks.append(track)
                    if newArtistGroups[idx].artURL == nil, let art = track.albumArtURL {
                        newArtistGroups[idx].artURL = art
                    }
                } else {
                    seenArtists[localizedArtist] = newArtistGroups.count
                    newArtistGroups.append((artist: localizedArtist, tracks: [track], artURL: track.albumArtURL))
                }
            }
        }
        newArtistGroups.sort { $0.artist.localizedCompare($1.artist) == .orderedAscending }
        artistGroups = newArtistGroups

        // genreGroups
        var newGenreGroups: [(genre: String, tracks: [Track], artURL: URL?)] = []
        var seenGenres: [String: Int] = [:]
        let unknownGenre = NSLocalizedString("unknown_genre", comment: "")
        for track in filteredTracks {
            let rawGenre = track.genre ?? unknownGenre
            let genres = rawGenre
                .components(separatedBy: CharacterSet(charactersIn: "/,&;"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if genres.isEmpty {
                if let idx = seenGenres[unknownGenre] {
                    newGenreGroups[idx].tracks.append(track)
                    if newGenreGroups[idx].artURL == nil, let art = track.albumArtURL {
                        newGenreGroups[idx].artURL = art
                    }
                } else {
                    seenGenres[unknownGenre] = newGenreGroups.count
                    newGenreGroups.append((genre: unknownGenre, tracks: [track], artURL: track.albumArtURL))
                }
            } else {
                for genre in genres {
                    if let idx = seenGenres[genre] {
                        newGenreGroups[idx].tracks.append(track)
                        if newGenreGroups[idx].artURL == nil, let art = track.albumArtURL {
                            newGenreGroups[idx].artURL = art
                        }
                    } else {
                        seenGenres[genre] = newGenreGroups.count
                        newGenreGroups.append((genre: genre, tracks: [track], artURL: track.albumArtURL))
                    }
                }
            }
        }
        newGenreGroups.sort { $0.genre.localizedCompare($1.genre) == .orderedAscending }
        genreGroups = newGenreGroups
    }
    @Published var filteredTracks: [Track] = []

    /// Filters, deduplicates, and sorts `tracks` according to active watched folders, search query, and sort field.
    func updateFilteredTracks() {
        var result = tracks
        
        if !watchedFolders.isEmpty {
            result = result.filter { track in
                let trackPath = track.url.resolvingSymlinksInPath().path
                let containingFolders = watchedFolders.filter { folder in
                    let folderPath = folder.url.resolvingSymlinksInPath().path
                    let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
                    return trackPath.hasPrefix(prefix) || track.url.path.hasPrefix(folder.url.path + "/")
                }
                if containingFolders.isEmpty { return true }
                return containingFolders.contains { $0.isVisible }
            }
        }
        
        var seen: Set<String> = []
        var uniqueResult: [Track] = []
        for track in result {
            let key = track.url.path + (track.cueStartTime.map { "|\($0)" } ?? "")
            if !seen.contains(key) {
                seen.insert(key)
                uniqueResult.append(track)
            }
        }
        result = uniqueResult
        
        
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter {
                $0.title.lowercased().contains(query) ||
                $0.artist.lowercased().contains(query) ||
                $0.album.lowercased().contains(query) ||
                ($0.albumArtist ?? "").lowercased().contains(query) ||
                ($0.genre ?? "").lowercased().contains(query) ||
                ($0.year.map { String($0) } ?? "").contains(query)
            }
        }

        // Hide unrated tracks when sorting by rating
        if sortField == .rating {
            result = result.filter { ($0.rating ?? 0) > 0 }
        }
        
        result.sort { (a, b) in
            let cmp: ComparisonResult
            switch sortField {
            case .title:
                cmp = a.title.localizedCompare(b.title)

            case .artist:
                cmp = a.artist.localizedCompare(b.artist)

            case .album:
                let aaA = a.albumArtist ?? a.artist
                let aaB = b.albumArtist ?? b.artist
                let artistCmp = aaA.localizedCompare(aaB)
                if artistCmp != .orderedSame {
                    cmp = artistCmp
                } else {
                    let albumCmp = a.album.localizedCompare(b.album)
                    if albumCmp != .orderedSame {
                        cmp = albumCmp
                    } else {
                        let aNum = a.trackNumber ?? Int.max
                        let bNum = b.trackNumber ?? Int.max
                        if aNum != bNum {
                            return sortAscending ? (aNum < bNum) : (aNum > bNum)
                        }
                        cmp = .orderedSame
                    }
                }

            case .genre:
                cmp = (a.genre ?? "ЯЯЯ").localizedCompare(b.genre ?? "ЯЯЯ")

            case .year:
                let yA = a.year ?? .max
                let yB = b.year ?? .max
                if yA != yB {
                    cmp = yA < yB ? .orderedAscending : .orderedDescending
                } else {
                    cmp = .orderedSame
                }

            case .rating:
                let rA = a.rating ?? 0
                let rB = b.rating ?? 0
                if rA != rB {
                    cmp = rA > rB ? .orderedAscending : .orderedDescending
                } else {
                    cmp = .orderedSame
                }

            case .duration:
                if a.duration != b.duration {
                    cmp = a.duration < b.duration ? .orderedAscending : .orderedDescending
                } else {
                    cmp = .orderedSame
                }

            case .playlists, .smart, .cue, .recommendations:
                cmp = .orderedSame
            }

            if cmp != .orderedSame {
                return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
            
            if sortField == .album {
                let aNum = a.trackNumber ?? Int.max
                let bNum = b.trackNumber ?? Int.max
                if aNum != bNum { return aNum < bNum }
            }
            return a.url.path.localizedCompare(b.url.path) == .orderedAscending
        }
        
        filteredTracks = result
        recalculateGroups()
    }

    // MARK: - Enrichment Progress Timer

    /// Starts a 0.5s timer in `.common` RunLoop mode to track elapsed scan/enrichment time and estimate remaining duration.
    func startEnrichTimer() {
        enrichTimer?.invalidate()
        enrichElapsedTime = 0
        enrichLastRemaining = 0
        let startDate = Date()
        
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            let elapsed = Date().timeIntervalSince(startDate)
            MainActor.assumeIsolated {
                guard let self else { return }
                if elapsed > self.enrichElapsedTime {
                    self.enrichElapsedTime = elapsed
                    self.updateEnrichTimeDisplay()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        enrichTimer = timer
    }

    /// Stops and invalidates the enrichment progress timer.
    func stopEnrichTimer() {
        enrichTimer?.invalidate()
        enrichTimer = nil
    }

    /// Updates the formatted remaining time estimate for the active scan/enrichment phase.
    func updateEnrichTimeDisplay() {
        guard enrichProgress.current > 0,
              enrichProgress.total > 0,
              enrichElapsedTime > 5 else {
            enrichFormattedTime = NSLocalizedString("calculating_time", comment: "")
            return
        }
        
        let avgTimePerItem = enrichElapsedTime / Double(enrichProgress.current)
        let remaining = enrichProgress.total - enrichProgress.current
        var totalSeconds = Double(remaining) * avgTimePerItem
        totalSeconds = max(0, min(totalSeconds, 86400))
        
        // Prevent upward jumps in estimated remaining time
        if enrichLastRemaining > 0 && totalSeconds > enrichLastRemaining {
            totalSeconds = enrichLastRemaining
        } else {
            enrichLastRemaining = totalSeconds
        }
        
        if totalSeconds < 60 {
            enrichFormattedTime = String(format: NSLocalizedString("time_seconds", comment: ""), Int(totalSeconds))
        } else if totalSeconds < 3600 {
            let minutes = Int(totalSeconds / 60)
            let secs = Int(totalSeconds.truncatingRemainder(dividingBy: 60))
            enrichFormattedTime = String(format: NSLocalizedString("time_minutes", comment: ""), minutes, secs)
        } else {
            let hours = Int(totalSeconds / 3600)
            let minutes = Int(totalSeconds.truncatingRemainder(dividingBy: 3600) / 60)
            enrichFormattedTime = "\(hours) ч \(minutes) мин"
        }
    }
    
    // MARK: - Track Rating & Caching

    /// Sets the star rating (1...5, or nil to clear) for a track, updating UI, metadata cache, and embedded file tags.
    func setRating(_ stars: Int?, for track: Track) {
        let internalRating: Int? = stars.map { $0 * 51 }
        let previousRating = track.rating

        // 1. Optimistically update UI state
        if let idx = tracks.firstIndex(where: {
            $0.id == track.id || (track.smartHash != nil && $0.smartHash == track.smartHash)
        }) {
            tracks[idx].rating = internalRating
        }

        filteredTracks = filteredTracks.map { t in
            let matches = t.id == track.id ||
                          (track.smartHash != nil && t.smartHash == track.smartHash)
            guard matches else { return t }
            var copy = t
            copy.rating = internalRating
            return copy
        }

        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices {
                let t = playlists[pIdx].tracks[tIdx]
                if t.id == track.id || (track.smartHash != nil && t.smartHash == track.smartHash) {
                    playlists[pIdx].tracks[tIdx].rating = internalRating
                }
            }
        }

        // 2. Notify other ViewModels
        var updated = track
        updated.rating = internalRating
        NotificationCenter.default.post(name: .trackRatingChanged, object: updated)
        NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)

        // 3. Update metadata cache
        if let hash = track.smartHash {
            Task {
                await TrackMetadataCacheService.shared.updateRating(for: hash, rating: internalRating)
            }
        }

        // 4. Persist single-row rating update in SQLite3
        MelodicaDatabase.shared.updateTrackRatingAsync(
            id: track.id,
            smartHash: track.smartHash,
            rating: internalRating
        )

        // 5. Write rating tag to the audio file in the background
        let url = track.url
        let title = track.title
        let originalId = track.id
        let originalHash = track.smartHash
        let attemptedRating = internalRating

        Task {
            let result = await MetadataWriter.writeRatingAsync(stars, to: url)

            guard case .failure(let error) = result else { return }

            // Task inherits MainActor isolation from LibraryViewModel
            let currentRating = self.tracks.first(where: {
                $0.id == originalId ||
                (originalHash != nil && $0.smartHash == originalHash)
            })?.rating

            guard currentRating == attemptedRating else {
                self.showRatingWriteError(error, trackTitle: title, fileName: url.lastPathComponent)
                return
            }

            if let idx = self.tracks.firstIndex(where: {
                $0.id == originalId ||
                (originalHash != nil && $0.smartHash == originalHash)
            }) {
                self.tracks[idx].rating = previousRating
            }

            self.filteredTracks = self.filteredTracks.map { t in
                let matches = t.id == originalId ||
                              (originalHash != nil && t.smartHash == originalHash)
                guard matches else { return t }
                var copy = t
                copy.rating = previousRating
                return copy
            }

            for pIdx in self.playlists.indices {
                for tIdx in self.playlists[pIdx].tracks.indices {
                    let t = self.playlists[pIdx].tracks[tIdx]
                    if t.id == originalId || (originalHash != nil && t.smartHash == originalHash) {
                        self.playlists[pIdx].tracks[tIdx].rating = previousRating
                    }
                }
            }

            if let hash = originalHash {
                await TrackMetadataCacheService.shared.updateRating(for: hash, rating: previousRating)
            }

            MelodicaDatabase.shared.updateTrackRatingAsync(
                id: originalId,
                smartHash: originalHash,
                rating: previousRating
            )

            var reverted = track
            reverted.rating = previousRating
            NotificationCenter.default.post(name: .trackRatingChanged, object: reverted)
            NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)

            if self.sortField == .rating {
                self.updateFilteredTracks()
            } else {
                self.recalculateGroups()
            }

            self.showRatingWriteError(error, trackTitle: title, fileName: url.lastPathComponent)
        }

        // 6. Re-sort immediately when sorting by rating
        if sortField == .rating {
            updateFilteredTracks()
        } else {
            recalculateGroups()
        }
    }
    
    /// Asynchronously persists `tracks` to `melodica_library.sqlite` inside a single transaction.
    func saveTracksToCache() {
        let snapshot = tracks
        if snapshot.isEmpty && MelodicaDatabase.shared.trackCount() > 0 {
            return
        }
        MelodicaDatabase.shared.replaceAllTracksAsync(snapshot)
    }

    /// Synchronously writes `tracks` to `melodica_library.sqlite` (used on app background/termination).
    func saveTracksToCacheSync() {
        let snapshot = tracks
        if snapshot.isEmpty && MelodicaDatabase.shared.trackCount() > 0 {
            return
        }
        MelodicaDatabase.shared.replaceAllTracks(snapshot)
    }
    
    /// Restores cached tracks from SQLite3 (migrating and deleting legacy `tracks.json` on first run), re-anchors iOS sandbox container paths, and merges metadata cache updates.
    func loadTracksFromCache() async -> Bool {
        var loadedTracks = MelodicaDatabase.shared.loadAllTracks()
        let targetURL = tracksURL
        let bakURL = tracksURL.deletingPathExtension().appendingPathExtension("bak.json")
        let fm = FileManager.default

        if loadedTracks.isEmpty {
            let decoder = JSONDecoder()
            decoder.nonConformingFloatDecodingStrategy = .convertFromString(
                positiveInfinity: "+Infinity",
                negativeInfinity: "-Infinity",
                nan: "NaN"
            )

            var dataToDecode: Data? = nil
            var matchedLegacyURL: URL? = nil
            if let d = try? Data(contentsOf: targetURL), !d.isEmpty {
                dataToDecode = d
                matchedLegacyURL = targetURL
            } else if let d = try? Data(contentsOf: bakURL), !d.isEmpty {
                dataToDecode = d
                matchedLegacyURL = bakURL
            } else {
                var legacyLocations = [
                    AppStoragePaths.documentsURL.appendingPathComponent("tracks.json"),
                    AppStoragePaths.cachesURL.appendingPathComponent("tracks.json")
                ]
                #if os(macOS)
                legacyLocations.append(
                    FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Application Support/Melodica/tracks.json")
                )
                #endif
                if let found = legacyLocations.first(where: { fm.fileExists(atPath: $0.path) }),
                   let d = try? Data(contentsOf: found), !d.isEmpty {
                    dataToDecode = d
                    matchedLegacyURL = found
                }
            }

            if let data = dataToDecode,
               let cached = try? decoder.decode([Track].self, from: data),
               !cached.isEmpty {
                MelodicaDatabase.shared.replaceAllTracks(cached)
                loadedTracks = cached
                try? fm.removeItem(at: targetURL)
                try? fm.removeItem(at: bakURL)
                if let matchedLegacyURL,
                   matchedLegacyURL != targetURL,
                   matchedLegacyURL != bakURL {
                    try? fm.removeItem(at: matchedLegacyURL)
                }
            }
        } else {
            // Remove any leftover legacy JSON cache after confirmed SQLite population
            if fm.fileExists(atPath: targetURL.path) {
                try? fm.removeItem(at: targetURL)
            }
            if fm.fileExists(atPath: bakURL.path) {
                try? fm.removeItem(at: bakURL)
            }
        }

        guard !loadedTracks.isEmpty else {
            return false
        }

        let cached = loadedTracks

        // 1. Immediately reanchor URLs & assign to tracks so UI updates without waiting
        let reanchoredTracks = cached.map { track -> Track in
            var updated = track
            #if os(iOS)
            if !FileManager.default.fileExists(atPath: updated.url.path) {
                let path = updated.url.path
                if let range = path.range(of: "/Documents/") {
                    let relative = String(path[range.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.url = reanchored
                    }
                }
            }
            if let artURL = updated.albumArtURL, !FileManager.default.fileExists(atPath: artURL.path) {
                let path = artURL.path
                if let r = path.range(of: "/ArtworkCache/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = ImageCache.cacheDirectory().appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.albumArtURL = reanchored
                    }
                } else if let r = path.range(of: "/Documents/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.albumArtURL = reanchored
                    }
                }
            }
            if let lrcURL = updated.lyricsURL, !FileManager.default.fileExists(atPath: lrcURL.path) {
                let path = lrcURL.path
                if let r = path.range(of: "/Documents/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.lyricsURL = reanchored
                    } else {
                        updated.lyricsURL = LyricsParser.findLyrics(for: updated.url)
                    }
                } else {
                    updated.lyricsURL = LyricsParser.findLyrics(for: updated.url)
                }
            }
            if let vURL = updated.videoURL {
                updated.videoURL = ClipManager.reanchorClipURL(vURL, trackURL: updated.url, title: updated.title)
            }
            #endif
            return updated
        }

        self.tracks = reanchoredTracks
        self.updateFilteredTracks()

        // 2. Background enrich from metadata cache if available + one-time ISO-BMFF trackNumber backfill
        let allHashes = cached.compactMap { $0.smartHash }
        let needsTrknBackfill = !UserDefaults.standard.bool(forKey: "backfill_isobmff_trkn_v1")
        if !allHashes.isEmpty || needsTrknBackfill {
            Task.detached(priority: .utility) {
                let metadataByHash = await TrackMetadataCacheService.shared.allMetadata()
                if !metadataByHash.isEmpty {
                    await MainActor.run {
                        self.tracks = self.tracks.map { track in
                            var updated = track
                            if let hash = track.smartHash, let metadata = metadataByHash[hash] {
                                updated.title = metadata.title
                                updated.artist = metadata.artist
                                updated.albumArtist = metadata.albumArtist
                                updated.album = metadata.album
                                updated.year = metadata.year
                                updated.trackNumber = metadata.trackNumber
                                updated.genre = metadata.genre
                                updated.rating = metadata.rating
                                updated.replayGain = metadata.replayGain
                                updated.replayGainPeak = metadata.replayGainPeak
                                updated.replayGainAlbum = metadata.replayGainAlbum
                                updated.replayGainAlbumPeak = metadata.replayGainAlbumPeak
                                updated.unsyncedLyrics = metadata.unsyncedLyrics

                                if let lyricsPath = metadata.lyricsURL {
                                    let candidate = URL(fileURLWithPath: lyricsPath)
                                    #if os(iOS)
                                    if FileManager.default.fileExists(atPath: candidate.path) {
                                        updated.lyricsURL = candidate
                                    } else if let r = lyricsPath.range(of: "/Documents/") {
                                        let relative = String(lyricsPath[r.upperBound...])
                                        let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                                        if FileManager.default.fileExists(atPath: reanchored.path) {
                                            updated.lyricsURL = reanchored
                                        } else {
                                            updated.lyricsURL = LyricsParser.findLyrics(for: updated.url)
                                        }
                                    } else {
                                        updated.lyricsURL = LyricsParser.findLyrics(for: updated.url)
                                    }
                                    #else
                                    updated.lyricsURL = candidate
                                    #endif
                                }
                                if let videoPath = metadata.videoURL {
                                    let candidate = URL(fileURLWithPath: videoPath)
                                    #if os(iOS)
                                    updated.videoURL = ClipManager.reanchorClipURL(candidate, trackURL: updated.url, title: updated.title)
                                    #else
                                    updated.videoURL = candidate
                                    #endif
                                }
                            }
                            return updated
                        }
                        self.updateFilteredTracks()
                    }
                }

                if needsTrknBackfill {
                    let snapshot = await MainActor.run { self.tracks }
                    var updates: [UUID: (trackNumber: Int, hash: String?)] = [:]
                    for track in snapshot where track.trackNumber == nil && track.cueStartTime == nil {
                        guard MediaFormatDetector.detectContainer(for: track.url).isISOBMFF else { continue }
                        if let trk = await MetadataReader.readISOBMFFTrackNumber(from: track.url) {
                            updates[track.id] = (trk, track.smartHash)
                            if let hash = track.smartHash, !hash.isEmpty {
                                await TrackMetadataCacheService.shared.updateTrackNumber(trk, for: hash)
                            }
                        }
                    }
                    if !updates.isEmpty {
                        await MainActor.run {
                            for idx in self.tracks.indices {
                                if let hit = updates[self.tracks[idx].id] {
                                    self.tracks[idx].trackNumber = hit.trackNumber
                                }
                            }
                            self.updateFilteredTracks()
                            self.saveTracksToCache()
                        }
                    }
                    UserDefaults.standard.set(true, forKey: "backfill_isobmff_trkn_v1")
                }
            }
        }

        return true
    }

    // MARK: - Rating Error Alert

    @MainActor
    private func showRatingWriteError(_ error: Error, trackTitle: String, fileName: String) {
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("rating_write_failed_title", comment: "")
        alert.informativeText = "\(trackTitle)\n\(fileName)\n\n\(error.localizedDescription)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("ok", comment: ""))
        alert.runModal()
        #else
        print("Rating write error: \(trackTitle) - \(error.localizedDescription)")
        ratingWriteErrorAlert = "\(trackTitle)\n\(fileName)\n\n\(error.localizedDescription)"
        #endif
    }
    
    // MARK: - Watched Folder Management
    
    /// Toggles whether tracks from a watched folder are included in the visible library.
    func toggleFolderVisibility(_ url: URL) {
        if let idx = watchedFolders.firstIndex(where: { $0.url == url }) {
            watchedFolders[idx].isVisible.toggle()
            saveWatchedFolders()
            updateFilteredTracks()
        }
    }
    
    /// Removes a watched folder, stops its security scope and file system watcher, and purges its tracks.
    func removeWatchedFolder(_ url: URL) {
        SecurityScopeManager.shared.stopAccessing(url)
        tracks.removeAll { $0.url.path.hasPrefix(url.path + "/") }
        watchedFolders.removeAll { $0.url == url }
        watchModes.removeValue(forKey: url.path)
        saveWatchModes()
        saveWatchedFolders()
        updateFilteredTracks()
        syncWatchers()
        let folderPath = url.path.hasSuffix("/") ? url.path : url.path + "/"
        cueAlbums.removeAll { $0.file.path.hasPrefix(folderPath) }
        saveCUEAlbumsToCache()
    }
    
    private func saveWatchedFolders() {
        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )
        state.watchedFolderPaths = Dictionary(watchedFolders.map { ($0.url.path, $0.isVisible) }, uniquingKeysWith: { first, _ in first })
        var bookmarks = state.watchedFolderBookmarks ?? [:]
        for folder in watchedFolders {
            if let data = SecurityScopeManager.shared.createBookmark(for: folder.url) {
                bookmarks[folder.url.path] = data
            }
        }
        let currentPaths = Set(watchedFolders.map { $0.url.path })
        bookmarks = bookmarks.filter { currentPaths.contains($0.key) }
        state.watchedFolderBookmarks = bookmarks
        PlayerStateManager.shared.saveLibrary(state)
    }
    
    func loadWatchedFolders() -> [URL] {
        var resolved: [(url: URL, isVisible: Bool)] = []
        var bookmarksModified = false
        var updatedBookmarks: [String: Data] = [:]

        if let state = PlayerStateManager.shared.loadLibrary() {
            let bookmarks = state.watchedFolderBookmarks ?? [:]
            updatedBookmarks = bookmarks

            for (path, isVisible) in (state.watchedFolderPaths ?? [:]) {
                var folderURL = URL(fileURLWithPath: path)
                #if os(iOS)
                if !FileManager.default.fileExists(atPath: folderURL.path), let range = path.range(of: "/Documents/") {
                    let relative = String(path[range.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        folderURL = reanchored
                    }
                }
                #endif
                let bookmarkData = bookmarks[path] ?? bookmarks[folderURL.path]
                if let data = bookmarkData,
                   let (url, isStale) = SecurityScopeManager.shared.resolveBookmark(data: data) {
                    folderURL = url
                    _ = SecurityScopeManager.shared.startAccessing(folderURL)
                    if isStale {
                        if let fresh = SecurityScopeManager.shared.createBookmark(for: folderURL) {
                            updatedBookmarks[folderURL.path] = fresh
                            bookmarksModified = true
                        }
                    }
                } else {
                    _ = SecurityScopeManager.shared.startAccessing(folderURL)
                }
                resolved.append((folderURL, isVisible))
            }

            if bookmarksModified {
                var updatedState = state
                updatedState.watchedFolderBookmarks = updatedBookmarks
                PlayerStateManager.shared.saveLibrary(updatedState)
            }
        }

#if os(iOS)
        if resolved.isEmpty {
            let docsURL = AppStoragePaths.documentsURL
            let musicURL = docsURL.appendingPathComponent("Music", isDirectory: true)
            if !FileManager.default.fileExists(atPath: musicURL.path) {
                try? FileManager.default.createDirectory(at: musicURL, withIntermediateDirectories: true)
            }
            resolved.append((docsURL, true))
            if !resolved.contains(where: { $0.url == musicURL }) {
                resolved.append((musicURL, true))
            }
        }
#endif
        watchedFolders = resolved
        loadWatchModes()
        objectWillChange.send()
        syncWatchers()
        return watchedFolders.map { $0.url }
    }
    // MARK: - Watch modes

    func watchMode(for url: URL) -> FolderWatchMode {
        watchModes[url.path] ?? .auto
    }

    func setWatchMode(_ mode: FolderWatchMode, for url: URL) {
        watchModes[url.path] = mode
        saveWatchModes()
        syncWatchers()
    }

    private func saveWatchModes() {
        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )
        state.folderWatchModes = watchModes.mapValues { $0.rawValue }
        PlayerStateManager.shared.saveLibrary(state)
    }

    private func loadWatchModes() {
        guard let state = PlayerStateManager.shared.loadLibrary(),
              let raw = state.folderWatchModes else { return }
        watchModes = raw.compactMapValues { FolderWatchMode(rawValue: $0) }
    }

    private func syncWatchers() {
        var modes: [String: FolderWatchMode] = [:]
        for folder in watchedFolders {
            modes[folder.url.path] = watchModes[folder.url.path] ?? .auto
        }
        watcher.apply(modes: modes)
    }

    private func handleFolderChange(_ url: URL) {
        if isScanning || isEnriching || isIncrementalScanRunning {
            if !folderQueue.contains(url) {
                folderQueue.append(url)
                folderQueueCount = folderQueue.count
            }
            return
        }
        scanFolderIncremental(url)
    }

    /// Queues or starts incremental scans for the specified watched folder URLs.
    func triggerIncrementalRescan(folderURLs: [URL]) {
        guard !folderURLs.isEmpty else { return }
        queueUsesIncremental = true
        for url in folderURLs {
            handleFolderChange(url)
        }
    }
    
    // MARK: - Folder Loading
    
    /// Adds a folder to the watched folders list, starts security-scoped access, and initiates a scan if needed.
    func addFolder(_ url: URL, forceRescan: Bool = false) {
        _ = SecurityScopeManager.shared.startAccessing(url)
        if !watchedFolders.contains(where: { $0.url == url }) {
            watchedFolders.append((url, true))
            saveWatchedFolders()
            // Default new folders to automatic monitoring
            watchModes[url.path] = .auto
            saveWatchModes()
        }
        
        syncWatchers()
        
        let folderPath = url.path.hasSuffix("/") ? url.path : url.path + "/"
        let alreadyLoaded = tracks.contains { $0.url.path.hasPrefix(folderPath) }
        
        if forceRescan || !alreadyLoaded {
            if isScanning || isEnriching || isIncrementalScanRunning {
                if !folderQueue.contains(url) {
                    folderQueue.append(url)
                    folderQueueCount = folderQueue.count
                }
                return
            }
            saveLastFolder(url.path)
            scanFolder(url)
        }
    }

    /// Performs an incremental diff scan across all watched folders without clearing existing metadata or thumbnail caches.
    func checkForNewFiles() {
#if os(iOS)
        if watchedFolders.isEmpty {
            let musicURL = AppStoragePaths.documentsURL.appendingPathComponent("Music", isDirectory: true)
            if !FileManager.default.fileExists(atPath: musicURL.path) {
                try? FileManager.default.createDirectory(at: musicURL, withIntermediateDirectories: true)
            }
            watchedFolders.append((musicURL, true))
        }
#endif
        guard !watchedFolders.isEmpty else { return }
        guard !isScanning, !isEnriching, !isIncrementalScanRunning else { return }
        queueUsesIncremental = true

        isRestoring = true
        pendingFolderCount = watchedFolders.count

        folderQueue.removeAll()
        folderQueueCount = 0

        let firstFolder = watchedFolders[0].url
        saveLastFolder(firstFolder.path)
        scanFolderIncremental(firstFolder)

        if watchedFolders.count > 1 {
            for i in 1..<watchedFolders.count {
                folderQueue.append(watchedFolders[i].url)
            }
            folderQueueCount = folderQueue.count
        }
    }
    
    /// Clears metadata and artwork caches and performs a full rescan of all watched folders.
    func rescanAllFolders() {
        activeScanTask?.cancel()
        activeScanTask = nil
        activeEnrichTask?.cancel()
        activeEnrichTask = nil
        isIncrementalScanRunning = false
        queueUsesIncremental = false
        Task {
            await TrackMetadataCacheService.shared.clearAll()
        }
        Task { @MainActor in
            ImageCache.shared.clearMemory()
        }
        let cacheDir = ImageCache.cacheDirectory()
        if let contents = try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil) {
            for url in contents {
                try? FileManager.default.removeItem(at: url)
            }
        }
        
        tracks.removeAll()
        cueAlbums.removeAll()
        saveCUEAlbumsToCache()
        updateFilteredTracks()
        
#if os(iOS)
        if watchedFolders.isEmpty {
            let musicURL = AppStoragePaths.documentsURL.appendingPathComponent("Music", isDirectory: true)
            if !FileManager.default.fileExists(atPath: musicURL.path) {
                try? FileManager.default.createDirectory(at: musicURL, withIntermediateDirectories: true)
            }
            watchedFolders.append((musicURL, true))
        }
#endif
        let folderCount = watchedFolders.count
        guard folderCount > 0 else {
            saveTracksToCache()
            return
        }
        
        isRestoring = true
        pendingFolderCount = folderCount
        
        // Clear pending folder queue
        folderQueue.removeAll()
        folderQueueCount = 0
        
        // Scan the first folder immediately
        let firstFolder = watchedFolders[0].url
        saveLastFolder(firstFolder.path)
        scanFolder(firstFolder)
        
        // Enqueue remaining folders
        if folderCount > 1 {
            for i in 1..<folderCount {
                folderQueue.append(watchedFolders[i].url)
            }
            folderQueueCount = folderQueue.count
        }
    }
    
    private func saveLastFolder(_ path: String) {
        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )
        state.lastFolderPath = path
        let url = URL(fileURLWithPath: path)
        if let bookmark = SecurityScopeManager.shared.createBookmark(for: url) {
            state.lastFolderBookmark = bookmark
        }
        PlayerStateManager.shared.saveLibrary(state)
    }
    
    nonisolated private struct FolderEnumerationResult: Sendable {
        let audioOnlyURLs: [URL]
        let videoCandidates: [URL]
        let inspectionByPath: [String: MediaInspectionResult]
        let cueURLs: [URL]
        let playlistURLs: [URL]
    }

    private func scanFolder(_ folderURL: URL) {
        isScanning = true
        isLoading = true
        isEnriching = true

        activeScanTask?.cancel()
        activeScanTask = Task.detached(priority: .high) {
            let scan = await LibraryViewModel.enumerateAndClassifyFolder(folderURL)
            if Task.isCancelled { return }

            let indexedVideos = ClipManager.indexVideosByDirectory(scan.videoCandidates)

            // === Phase 1: Metadata Scanning ===
            await MainActor.run {
                self.enrichPhase = 1
                self.enrichProgress = (0, scan.audioOnlyURLs.count)
                self.enrichLastRemaining = 0
                self.startEnrichTimer()
            }

            var audioTracks: [Track] = []

            for (index, url) in scan.audioOnlyURLs.enumerated() {
                if Task.isCancelled { break }

                if var track = await MetadataReader.readTrack(from: url, indexedVideosByDir: indexedVideos) {
                    if track.albumArtURL == nil {
                        if let artURL = await MetadataReader.enrichArtwork(for: track) {
                            track.albumArtURL = artURL
                        }
                    }

                    audioTracks.append(track)
                }

                if index % 5 == 0 { await Task.yield() }

                if index % 10 == 0 || index == scan.audioOnlyURLs.count - 1 {
                    await MainActor.run {
                        self.enrichProgress = (index + 1, max(1, scan.audioOnlyURLs.count))
                    }
                }
            }

            // CUE
            var cueAudioFiles: Set<String> = []
            for url in scan.cueURLs {
                if let album = CUEParser.parse(url) {
                    cueAudioFiles.insert(album.file.path)
                    cueAudioFiles.insert(album.file.standardizedFileURL.path)
                    cueAudioFiles.insert(album.file.resolvingSymlinksInPath().path)
                }
            }

            var loaded = audioTracks.filter { track in
                let trackPath = track.url.path
                let standardizedPath = track.url.standardizedFileURL.path
                let resolvedPath = track.url.resolvingSymlinksInPath().path
                return !cueAudioFiles.contains(trackPath) &&
                       !cueAudioFiles.contains(standardizedPath) &&
                       !cueAudioFiles.contains(resolvedPath)
            }

            // Promote unclaimed video-with-audio files to standalone tracks (videoURL == track.url)
            let claimedVideoPaths = Set(loaded.compactMap { $0.videoURL?.standardizedFileURL.path })
            let standaloneVideoURLs = scan.videoCandidates.filter { url in
                let path = url.standardizedFileURL.path
                guard let info = scan.inspectionByPath[path] else { return false }
                return info.contentKind == .videoWithAudio && !claimedVideoPaths.contains(path)
            }

            let totalReadCount = scan.audioOnlyURLs.count + standaloneVideoURLs.count
            if !standaloneVideoURLs.isEmpty {
                await MainActor.run {
                    self.enrichProgress = (scan.audioOnlyURLs.count, totalReadCount)
                }
            }

            for (index, url) in standaloneVideoURLs.enumerated() {
                if Task.isCancelled { break }

                if var track = await MetadataReader.readTrack(
                    from: url,
                    indexedVideosByDir: nil,
                    forcedVideoURL: url
                ) {
                    if track.albumArtURL == nil {
                        if let artURL = await MetadataReader.enrichArtwork(for: track) {
                            track.albumArtURL = artURL
                        }
                    }
                    loaded.append(track)
                }

                if index % 5 == 0 { await Task.yield() }
                if index % 10 == 0 || index == standaloneVideoURLs.count - 1 {
                    await MainActor.run {
                        self.enrichProgress = (scan.audioOnlyURLs.count + index + 1, totalReadCount)
                    }
                }
            }

            var cueAlbums: [CUEAlbum] = []

            for url in scan.cueURLs {
                if var album = CUEParser.parse(url) {
                    if FileManager.default.fileExists(atPath: album.file.path) {
                        if let tags = await MetadataReader.readTrack(from: album.file) {
                            album.albumArtURL = tags.albumArtURL
                            album.replayGain = tags.replayGain
                            album.replayGainPeak = tags.replayGainPeak
                            album.replayGainAlbum = tags.replayGainAlbum
                            album.replayGainAlbumPeak = tags.replayGainAlbumPeak
                            album.genre = tags.genre
                            album.year = tags.year
                            album.unsyncedLyrics = tags.unsyncedLyrics

                            // If the reader did not extract cover art during initial read, try on-demand enrichment
                            if album.albumArtURL == nil {
                                if let artURL = await MetadataReader.enrichArtwork(for: tags) {
                                    album.albumArtURL = artURL
                                }
                            }

                            // Final fallback: look for cover.jpg/folder.jpg in the CUE directory
                            if album.albumArtURL == nil {
                                let dir = album.file.deletingLastPathComponent()
                                let candidates = ["cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg", "front.png"]
                                for name in candidates {
                                    let candidate = dir.appendingPathComponent(name)
                                    if FileManager.default.fileExists(atPath: candidate.path) {
                                        album.albumArtURL = candidate
                                        break
                                    }
                                }
                            }
                        }

                        cueAlbums.append(album)
                    }
                }
            }

            await MainActor.run {
                let folderPath = folderURL.path.hasSuffix("/") ? folderURL.path : folderURL.path + "/"
                self.tracks.removeAll { $0.url.path.hasPrefix(folderPath) }

                self.cueAlbums.append(contentsOf: cueAlbums)
                self.saveCUEAlbumsToCache()

                let existingPaths = Set(self.tracks.map { $0.url.standardizedFileURL.path })
                for track in loaded {
                    if !existingPaths.contains(track.url.standardizedFileURL.path) {
                        self.tracks.append(track)
                    }
                }

                self.updateFilteredTracks()
                self.isIncrementalScanRunning = false
                self.isScanning = false
                self.isLoading = false
                self.saveTracksToCache()
                NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)

                if self.isRestoring {
                    self.pendingFolderCount -= 1
                    if self.pendingFolderCount <= 0 {
                        self.isRestoring = false
                        NotificationCenter.default.post(
                            name: NSNotification.Name("allFoldersLoaded"),
                            object: nil
                        )
                    }
                }
                self.startBackgroundEnrichment(onlyFor: loaded)
            }

            if !scan.playlistURLs.isEmpty {
                await self.importM3UList(scan.playlistURLs)
            }
        }
    }
    // MARK: - Incremental Folder Scan

    /// Scans a folder and applies only the delta (added and deleted files), leaving existing tracks untouched.
    private func scanFolderIncremental(_ folderURL: URL) {
        isIncrementalScanRunning = true

        activeScanTask?.cancel()
        activeScanTask = Task.detached(priority: .high) {
            // 0. Enumerate and inspect disk media files
            let scan = await LibraryViewModel.enumerateAndClassifyFolder(folderURL)
            if Task.isCancelled {
                await MainActor.run {
                    self.isIncrementalScanRunning = false
                }
                return
            }

            let folderPrefix = folderURL.path.hasSuffix("/") ? folderURL.path : folderURL.path + "/"

            // 1. Snapshot current tracks & paths for this folder
            let existingFolderTracks = await MainActor.run {
                self.tracks.filter { $0.url.path.hasPrefix(folderPrefix) }
            }
            let existingByPath: [String: Track] = Dictionary(
                existingFolderTracks.map { ($0.url.standardizedFileURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let existingCuePaths = await MainActor.run {
                Set(self.cueAlbums
                    .filter { $0.file.path.hasPrefix(folderPrefix) }
                    .map { $0.file.standardizedFileURL.path })
            }

            // Safety guard: If disk enumeration returned ZERO media files while we already have tracks,
            // the folder or security scope may be temporarily unavailable (e.g. disconnected volume).
            // Never wipe tracks in that state.
            let isDiskEmptyWhileTracksExist = scan.audioOnlyURLs.isEmpty
                && scan.videoCandidates.isEmpty
                && !existingFolderTracks.isEmpty

            // 2. Partition existing and newly added audio-only files
            let indexedVideos = ClipManager.indexVideosByDirectory(scan.videoCandidates)
            let diskAudioOnlyPathSet = Set(scan.audioOnlyURLs.map { $0.standardizedFileURL.path })
            let newAudioOnlyURLs = scan.audioOnlyURLs.filter {
                existingByPath[$0.standardizedFileURL.path] == nil
            }

            // 3. Compute CUE diff
            let diskCuePathSet = Set(scan.cueURLs.map { $0.standardizedFileURL.path })
            let newCueURLs = scan.cueURLs.filter { !existingCuePaths.contains($0.standardizedFileURL.path) }
            let candidateRemovedCue = existingCuePaths.subtracting(diskCuePathSet)
            let removedCuePaths: Set<String>
            if scan.cueURLs.isEmpty && !existingCuePaths.isEmpty {
                removedCuePaths = []
            } else {
                removedCuePaths = Set(candidateRemovedCue.filter { !FileManager.default.fileExists(atPath: $0) })
            }

            var cueBackedPaths: Set<String> = []
            for url in scan.cueURLs {
                if let album = CUEParser.parse(url) {
                    cueBackedPaths.insert(album.file.standardizedFileURL.path)
                }
            }

            // 4. Read newly added audio-only tracks and re-evaluate video sidecar bindings for surviving ones
            if !newAudioOnlyURLs.isEmpty || !newCueURLs.isEmpty {
                await MainActor.run {
                    self.isScanning = true
                    self.isLoading = true
                    self.isEnriching = true
                    self.enrichPhase = 1
                    self.enrichProgress = (0, max(1, newAudioOnlyURLs.count + newCueURLs.count))
                    self.enrichLastRemaining = 0
                    self.startEnrichTimer()
                }
            }

            var newAudioTracks: [Track] = []
            for (index, url) in newAudioOnlyURLs.enumerated() {
                if Task.isCancelled { break }
                if index % 5 == 0 { await Task.yield() }

                if var track = await MetadataReader.readTrack(from: url, indexedVideosByDir: indexedVideos) {
                    if track.albumArtURL == nil {
                        if let artURL = await MetadataReader.enrichArtwork(for: track) {
                            track.albumArtURL = artURL
                        }
                    }
                    newAudioTracks.append(track)
                }

                await MainActor.run {
                    self.enrichProgress = (index + 1, max(1, newAudioOnlyURLs.count))
                }
            }

            var videoChanges: [UUID: (videoURL: URL?, smartHash: String?)] = [:]
            var claimedVideoPaths: Set<String> = []

            if !isDiskEmptyWhileTracksExist {
                for track in existingFolderTracks {
                    let path = track.url.standardizedFileURL.path
                    guard diskAudioOnlyPathSet.contains(path), !cueBackedPaths.contains(path) else {
                        continue
                    }
                    let resolved = ClipManager.findClip(
                        for: track.url,
                        title: track.title,
                        indexedVideosByDir: indexedVideos
                    )
                    if let resolvedPath = resolved?.standardizedFileURL.path {
                        claimedVideoPaths.insert(resolvedPath)
                    }
                    if resolved?.standardizedFileURL.path != track.videoURL?.standardizedFileURL.path {
                        videoChanges[track.id] = (videoURL: resolved, smartHash: track.smartHash)
                    }
                }
            }

            for track in newAudioTracks where !cueBackedPaths.contains(track.url.standardizedFileURL.path) {
                if let videoPath = track.videoURL?.standardizedFileURL.path {
                    claimedVideoPaths.insert(videoPath)
                }
            }

            // 5. Standalone video-with-audio promotion & demotion
            let desiredStandaloneVideoURLs = scan.videoCandidates.filter { url in
                let path = url.standardizedFileURL.path
                guard let info = scan.inspectionByPath[path] else { return false }
                return info.contentKind == .videoWithAudio && !claimedVideoPaths.contains(path)
            }
            let desiredStandalonePathSet = Set(desiredStandaloneVideoURLs.map { $0.standardizedFileURL.path })
            let desiredTrackPathSet = diskAudioOnlyPathSet.union(desiredStandalonePathSet)

            let newStandaloneVideoURLs = desiredStandaloneVideoURLs.filter {
                existingByPath[$0.standardizedFileURL.path] == nil
            }

            for track in existingFolderTracks {
                let path = track.url.standardizedFileURL.path
                if desiredStandalonePathSet.contains(path) {
                    if track.videoURL?.standardizedFileURL.path != path {
                        videoChanges[track.id] = (videoURL: track.url, smartHash: track.smartHash)
                    }
                }
            }

            var newTracks = newAudioTracks
            if !newStandaloneVideoURLs.isEmpty {
                let totalNew = newAudioOnlyURLs.count + newStandaloneVideoURLs.count
                await MainActor.run {
                    if !self.isScanning {
                        self.isScanning = true
                        self.isLoading = true
                        self.isEnriching = true
                        self.enrichPhase = 1
                        self.enrichLastRemaining = 0
                        self.startEnrichTimer()
                    }
                    self.enrichProgress = (newAudioOnlyURLs.count, max(1, totalNew))
                }
                for (index, url) in newStandaloneVideoURLs.enumerated() {
                    if Task.isCancelled { break }
                    if index % 5 == 0 { await Task.yield() }

                    if var track = await MetadataReader.readTrack(
                        from: url,
                        indexedVideosByDir: nil,
                        forcedVideoURL: url
                    ) {
                        if track.albumArtURL == nil {
                            if let artURL = await MetadataReader.enrichArtwork(for: track) {
                                track.albumArtURL = artURL
                            }
                        }
                        newTracks.append(track)
                    }

                    await MainActor.run {
                        self.enrichProgress = (newAudioOnlyURLs.count + index + 1, max(1, totalNew))
                    }
                }
            }

            // Compute tracks to remove: deleted from disk, claimed as a sidecar by a sibling audio file,
            // or reclassified as video-only / unsupported.
            let removedStandardizedPaths: Set<String>
            if isDiskEmptyWhileTracksExist {
                removedStandardizedPaths = []
            } else {
                var removed: Set<String> = []
                for (path, _) in existingByPath where !desiredTrackPathSet.contains(path) {
                    let kind = scan.inspectionByPath[path]?.contentKind
                    if !FileManager.default.fileExists(atPath: path)
                        || claimedVideoPaths.contains(path)
                        || kind == .videoOnly
                        || kind == .unsupported {
                        removed.insert(path)
                    }
                }
                removedStandardizedPaths = removed
            }

            let existingPlaylistNames = await MainActor.run { Set(self.playlists.map { $0.name }) }
            let hasNewPlaylists = scan.playlistURLs.contains { url in
                let name = url.deletingPathExtension().lastPathComponent
                return !existingPlaylistNames.contains(name)
            }

            // Exit early if nothing changed
            if newTracks.isEmpty, removedStandardizedPaths.isEmpty,
               newCueURLs.isEmpty, removedCuePaths.isEmpty,
               videoChanges.isEmpty,
               !hasNewPlaylists {
                await MainActor.run {
                    self.isIncrementalScanRunning = false
                    self.isScanning = false
                    self.isLoading = false
                    self.isEnriching = false
                    self.enrichProgress = (0, 0)
                    self.enrichPhase = 0
                    self.stopEnrichTimer()

                    if self.isRestoring {
                        self.pendingFolderCount -= 1
                        if self.pendingFolderCount <= 0 {
                            self.isRestoring = false
                            NotificationCenter.default.post(
                                name: NSNotification.Name("allFoldersLoaded"),
                                object: nil
                            )
                        }
                    }
                    self.processQueue()
                }
                return
            }

            // 6. Parse newly added CUE files
            var newCueAlbums: [CUEAlbum] = []
            for url in newCueURLs {
                if var album = CUEParser.parse(url) {
                    if FileManager.default.fileExists(atPath: album.file.path) {
                        if let tags = await MetadataReader.readTrack(from: album.file) {
                            album.albumArtURL = tags.albumArtURL
                            album.replayGain = tags.replayGain
                            album.replayGainPeak = tags.replayGainPeak
                            album.replayGainAlbum = tags.replayGainAlbum
                            album.replayGainAlbumPeak = tags.replayGainAlbumPeak
                            album.genre = tags.genre
                            album.year = tags.year
                            album.unsyncedLyrics = tags.unsyncedLyrics

                            if album.albumArtURL == nil,
                               let artURL = await MetadataReader.enrichArtwork(for: tags) {
                                album.albumArtURL = artURL
                            }
                        }
                        newCueAlbums.append(album)
                    }
                }
            }

            // 7. Apply delta on MainActor
            let finalVideoChanges = videoChanges
            await MainActor.run {
                // Remove deleted, unsupported, or newly claimed standalone video tracks
                if !removedStandardizedPaths.isEmpty {
                    self.tracks.removeAll { removedStandardizedPaths.contains($0.url.standardizedFileURL.path) }
                }
                if !removedCuePaths.isEmpty {
                    self.cueAlbums.removeAll { removedCuePaths.contains($0.file.standardizedFileURL.path) }
                }

                // Update sidecar video bindings for existing tracks
                if !finalVideoChanges.isEmpty {
                    for idx in self.tracks.indices {
                        if let change = finalVideoChanges[self.tracks[idx].id] {
                            self.tracks[idx].videoURL = change.videoURL
                        }
                    }
                }

                // Append new tracks that are not backed by a CUE sheet
                let newCueFilePaths = Set(newCueAlbums.map { $0.file.standardizedFileURL.path })
                let currentExistingPaths = Set(self.tracks.map { $0.url.standardizedFileURL.path })
                for track in newTracks {
                    let stdPath = track.url.standardizedFileURL.path
                    if newCueFilePaths.contains(stdPath) || cueBackedPaths.contains(stdPath) { continue }
                    if !currentExistingPaths.contains(stdPath) {
                        self.tracks.append(track)
                    }
                }

                // Append new CUE albums and remove their raw single-file audio entries
                if !newCueAlbums.isEmpty {
                    self.cueAlbums.append(contentsOf: newCueAlbums)
                    self.saveCUEAlbumsToCache()

                    let cuePaths = Set(newCueAlbums.map { $0.file.standardizedFileURL.path })
                    self.tracks.removeAll { cuePaths.contains($0.url.standardizedFileURL.path) }
                }

                self.updateFilteredTracks()
                self.isIncrementalScanRunning = false
                self.isScanning = false
                self.isLoading = false
                self.saveTracksToCache()
                NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)

                if self.isRestoring {
                    self.pendingFolderCount -= 1
                    if self.pendingFolderCount <= 0 {
                        self.isRestoring = false
                        NotificationCenter.default.post(
                            name: NSNotification.Name("allFoldersLoaded"),
                            object: nil
                        )
                    }
                }

                // Enrich thumbnails and waveforms only for newly discovered tracks
                if !newTracks.isEmpty {
                    self.startBackgroundEnrichment(onlyFor: newTracks)
                } else {
                    self.isEnriching = false
                    self.enrichProgress = (0, 0)
                    self.enrichPhase = 0
                    self.stopEnrichTimer()
                    self.processQueue()
                }
            }

            if !finalVideoChanges.isEmpty {
                for change in finalVideoChanges.values {
                    if let hash = change.smartHash, !hash.isEmpty {
                        await TrackMetadataCacheService.shared.updateVideoURL(change.videoURL?.path, for: hash)
                    }
                }
            }

            if !scan.playlistURLs.isEmpty {
                await self.importM3UList(scan.playlistURLs)
            }
        }
    }

    /// Synchronously collects candidate media, CUE, and M3U URLs inside a folder.
    nonisolated private static func enumerateCandidateFiles(_ folderURL: URL) -> (media: [URL], cue: [URL], playlists: [URL]) {
        let fm = FileManager.default
        var media: [URL] = []
        var cue: [URL] = []
        var playlists: [URL] = []

        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return ([], [], [])
        }

        for case let url as URL in enumerator {
            let lastComponent = url.lastPathComponent
            if lastComponent.hasPrefix(".") { continue }

            let ext = url.pathExtension.lowercased()
            if MediaFormatDetector.candidateMediaExtensions.contains(ext) {
                media.append(url)
            } else if ext == "cue" {
                cue.append(url)
            } else if ext == "m3u" || ext == "m3u8" {
                playlists.append(url)
            }
        }

        return (media, cue, playlists)
    }

    /// Enumerates and classifies media files in `folderURL` using two-level container & track inspection
    /// with reference-counted security scope.
    nonisolated private static func enumerateAndClassifyFolder(_ folderURL: URL) async -> FolderEnumerationResult {
        let isSecurityScoped = SecurityScopeManager.shared.startAccessing(folderURL)
        defer {
            if isSecurityScoped {
                SecurityScopeManager.shared.stopAccessing(folderURL)
            }
        }

        let candidates = enumerateCandidateFiles(folderURL)
        var audioOnlyURLs: [URL] = []
        var videoCandidates: [URL] = []
        var inspectionByPath: [String: MediaInspectionResult] = [:]

        for url in candidates.media {
            if Task.isCancelled { break }
            let info = await MediaFormatDetector.inspect(url: url)
            let path = url.standardizedFileURL.path
            inspectionByPath[path] = info

            switch info.contentKind {
            case .audioOnly:
                audioOnlyURLs.append(url)
            case .videoWithAudio, .videoOnly:
                videoCandidates.append(url)
            case .unsupported:
                break
            }
        }

        await MediaFormatDetector.flushCache()

        return FolderEnumerationResult(
            audioOnlyURLs: audioOnlyURLs,
            videoCandidates: videoCandidates,
            inspectionByPath: inspectionByPath,
            cueURLs: candidates.cue,
            playlistURLs: candidates.playlists
        )
    }

    // MARK: - CUE Album Caching

    func saveCUEAlbumsToCache() {
        MelodicaDatabase.shared.replaceAllCUEAlbums(cueAlbums)
        let legacyURL = AppStoragePaths.applicationSupportURL.appendingPathComponent("cue_albums.json")
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }

    func loadCUEAlbumsFromCache() {
        var cached = MelodicaDatabase.shared.loadAllCUEAlbums()
        let legacyURL = AppStoragePaths.applicationSupportURL.appendingPathComponent("cue_albums.json")
        let fm = FileManager.default
        if fm.fileExists(atPath: legacyURL.path) {
            if cached.isEmpty,
               let data = try? Data(contentsOf: legacyURL),
               let decoded = try? JSONDecoder().decode([CUEAlbum].self, from: data),
               !decoded.isEmpty {
                MelodicaDatabase.shared.replaceAllCUEAlbums(decoded)
                cached = decoded
            }
            try? fm.removeItem(at: legacyURL)
        }
        guard !cached.isEmpty else { return }
        #if os(iOS)
        cueAlbums = cached.map { album in
            var updated = album
            if !FileManager.default.fileExists(atPath: updated.file.path) {
                let path = updated.file.path
                if let r = path.range(of: "/Documents/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.file = reanchored
                    }
                }
            }
            if let artURL = updated.albumArtURL, !FileManager.default.fileExists(atPath: artURL.path) {
                let path = artURL.path
                if let r = path.range(of: "/ArtworkCache/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = ImageCache.cacheDirectory().appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.albumArtURL = reanchored
                    }
                } else if let r = path.range(of: "/Documents/") {
                    let relative = String(path[r.upperBound...])
                    let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: reanchored.path) {
                        updated.albumArtURL = reanchored
                    }
                }
            }
            return updated
        }
        #else
        cueAlbums = cached
        #endif
    }
    
    // MARK: - Folder Queue Processing
    
    /// Dequeues and scans the next pending watched folder.
    private func processQueue() {
        guard !folderQueue.isEmpty else {
            isProcessingQueue = false
            if isRestoring && pendingFolderCount <= 0 {
                isRestoring = false
                NotificationCenter.default.post(name: NSNotification.Name("allFoldersLoaded"), object: nil)
            }
            return
        }
        
        isProcessingQueue = true
        let nextURL = folderQueue.removeFirst()
        folderQueueCount = folderQueue.count
        saveLastFolder(nextURL.path)
        
        // Use incremental or full scan depending on how the queue was initiated
        if queueUsesIncremental {
            scanFolderIncremental(nextURL)
        } else {
            scanFolder(nextURL)
        }
    }
    

    // MARK: - Background Enrichment (Phases 2-3)

    /// Runs background artwork thumbnail generation (Phase 2) and active waveform pre-caching (Phase 3).
    func startBackgroundEnrichment(onlyFor tracksSubset: [Track]? = nil) {
        isEnriching = true
        startEnrichTimer()

        // Read settings on MainActor before entering detached background task
        let pauseDuration = SettingsManager.shared.thumbnailCreationSpeed
        let waveformMode = SettingsManager.shared.waveformCacheMode

        activeEnrichTask?.cancel()
        activeEnrichTask = Task.detached(priority: .background) {
            // Process only the provided subset (e.g. newly scanned folder) or the entire library
            let baseTracks = await MainActor.run {
                tracksSubset ?? self.tracks
            }

            // === Phase 2: Artwork Thumbnails ===
            let tracksForThumbnails = await MainActor.run {
                baseTracks.filter { track in
                    guard let artURL = track.albumArtURL else { return false }
                    return !MetadataReader.thumbnailsExist(for: artURL)
                }
            }

            if !tracksForThumbnails.isEmpty {
                let thumbTotal = tracksForThumbnails.count

                await MainActor.run {
                    self.enrichPhase = 2
                    self.enrichProgress = (0, thumbTotal)
                    self.enrichLastRemaining = 0
                    self.startEnrichTimer()
                }

                for (index, track) in tracksForThumbnails.enumerated() {
                    if Task.isCancelled { break }
                    if index % 3 == 0 { await Task.yield() }

                    if let artURL = track.albumArtURL {
                        await MetadataReader.createThumbnails(for: artURL, sourceURL: track.url)
                    }

                    await MainActor.run {
                        self.enrichProgress = (index + 1, thumbTotal)
                    }

                    if pauseDuration > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(pauseDuration * 1_000_000_000))
                    }
                }
            }

            // === Phase 3: Active Waveform Caching ===
            if waveformMode == "active" {
                var tracksToCache: [Track] = []
                for track in baseTracks {
                    if WaveformCache.shared.get(for: track.url) == nil {
                        tracksToCache.append(track)
                    }
                }

                if !tracksToCache.isEmpty {
                    let total = tracksToCache.count

                    await MainActor.run {
                        self.enrichPhase = 3
                        self.enrichProgress = (0, total)
                    }

                    for (index, track) in tracksToCache.enumerated() {
                        if Task.isCancelled { break }
                        if index % 3 == 0 { await Task.yield() }

                        let samples = await VisualizationEngine.shared.generateWaveformSamples(
                            for: track.url,
                            duration: track.duration,
                            track: track
                        )
                        await WaveformCache.shared.set(
                            for: track.url,
                            samples: samples,
                            duration: track.duration
                        )

                        await MainActor.run {
                            self.enrichProgress = (index + 1, total)
                        }
                    }
                }
            }

            // === Completion ===
            await MainActor.run {
                self.isEnriching = false
                self.enrichProgress = (0, 0)
                self.enrichPhase = 0
                self.stopEnrichTimer()
                self.updateFilteredTracks()
                self.saveTracksToCache()
                self.recalculateLibraryStatistics()

                if self.folderQueue.isEmpty {
                    NotificationCenter.default.post(name: .enrichmentComplete, object: nil)
                    NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)
                }

                self.processQueue()
            }
        }
    }
    
    // MARK: - Playlists
    
    /// Removes a user playlist at the specified index and updates persisted library state.
    func removePlaylist(at index: Int) {
        guard index < playlists.count else { return }
        let playlistName = playlists[index].name
        playlists.remove(at: index)
        
        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )
        state.playlistPaths.removeAll { path in
            URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent == playlistName
        }
        state.savedPlaylists.removeAll { $0.name == playlistName }
        state.cachedPlaylists.removeAll { $0.name == playlistName }
        PlayerStateManager.shared.saveLibrary(state)
    }

    /// Removes the given tracks from the named user playlist and saves the updated library cache.
    func removeTracks(_ tracksToRemove: [Track], fromPlaylistNamed playlistName: String) {
        guard let idx = playlists.firstIndex(where: { $0.name == playlistName }) else { return }
        let ids = Set(tracksToRemove.map(\.id))
        playlists[idx].tracks.removeAll { ids.contains($0.id) }
        savePlaylistsToCache()
    }

    /// Creates a new user playlist if the name is non-empty and does not already exist.
    @discardableResult
    func createPlaylist(name: String, tracks: [Track]) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !playlists.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return false
        }
        playlists.append((name: trimmed, tracks: tracks))
        savePlaylistsToCache()
        return true
    }

    /// Replaces the track list of an existing user playlist and saves the updated library cache.
    @discardableResult
    func updatePlaylist(named name: String, tracks: [Track]) -> Bool {
        guard let idx = playlists.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return false
        }
        playlists[idx].tracks = tracks
        savePlaylistsToCache()
        return true
    }

    /// Renames an existing user playlist and updates persisted library state.
    @discardableResult
    func renamePlaylist(from oldName: String, to newName: String) -> Bool {
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty else { return false }
        guard let idx = playlists.firstIndex(where: { $0.name.caseInsensitiveCompare(oldName) == .orderedSame }) else {
            return false
        }
        let actualOldName = playlists[idx].name
        if playlists.enumerated().contains(where: { $0.offset != idx && $0.element.name.caseInsensitiveCompare(trimmedNew) == .orderedSame }) {
            return false
        }
        playlists[idx].name = trimmedNew

        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )
        for i in 0..<state.savedPlaylists.count {
            if state.savedPlaylists[i].name == actualOldName {
                state.savedPlaylists[i] = SavedPlaylist(name: trimmedNew, m3uContent: state.savedPlaylists[i].m3uContent)
            }
        }
        for i in 0..<state.cachedPlaylists.count {
            if state.cachedPlaylists[i].name == actualOldName {
                state.cachedPlaylists[i] = CachedPlaylist(
                    name: trimmedNew,
                    trackPaths: state.cachedPlaylists[i].trackPaths,
                    totalTrackCount: state.cachedPlaylists[i].totalTrackCount
                )
            }
        }
        PlayerStateManager.shared.saveLibrary(state)
        savePlaylistsToCache()
        return true
    }

    /// Removes a user playlist by name (case-insensitive) and updates persisted library state.
    @discardableResult
    func removePlaylist(named name: String) -> Bool {
        guard let idx = playlists.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return false
        }
        removePlaylist(at: idx)
        return true
    }

    /// Synchronizes written audio tags across library tracks, playlists, player state, and metadata cache.
    @discardableResult
    func applyWrittenTags(
        for track: Track,
        payload: TagEditPayload,
        newSmartHash: String?,
        playerVM: PlayerViewModel?
    ) -> Track {
        let parsedYear = TrackTags.parseYearInt(payload.year)
        let parsedTrackNumber = TrackTags.parseTrackNumberInt(payload.trackNumber)
        let normalizedAlbumArtist = payload.albumArtist.isEmpty ? nil : payload.albumArtist
        let normalizedGenre = payload.genre.isEmpty ? nil : payload.genre

        func applyFields(to target: inout Track) {
            target.title = payload.title
            target.artist = payload.artist
            target.album = payload.album
            target.albumArtist = normalizedAlbumArtist
            target.year = parsedYear
            target.genre = normalizedGenre
            target.trackNumber = parsedTrackNumber
            if let newSmartHash {
                target.smartHash = newSmartHash
            }
        }

        var updatedTrack = track
        for idx in 0..<tracks.count where tracks[idx].id == track.id || tracks[idx].url == track.url {
            applyFields(to: &tracks[idx])
            updatedTrack = tracks[idx]
        }

        var playlistChanged = false
        for pIdx in 0..<playlists.count {
            for tIdx in 0..<playlists[pIdx].tracks.count {
                if playlists[pIdx].tracks[tIdx].id == track.id || playlists[pIdx].tracks[tIdx].url == track.url {
                    applyFields(to: &playlists[pIdx].tracks[tIdx])
                    playlistChanged = true
                }
            }
        }

        updateFilteredTracks()
        saveTracksToCache()
        if playlistChanged {
            savePlaylistsToCache()
        }

        if let playerVM {
            if var current = playerVM.currentTrack, current.id == track.id || current.url == track.url {
                applyFields(to: &current)
                playerVM.currentTrack = current
            }
            var favChanged = false
            for i in 0..<playerVM.favorites.count where playerVM.favorites[i].id == track.id || playerVM.favorites[i].url == track.url {
                applyFields(to: &playerVM.favorites[i])
                favChanged = true
            }
            if favChanged {
                playerVM.saveState()
            }
            for i in 0..<playerVM.queue.count where playerVM.queue[i].track.id == track.id || playerVM.queue[i].track.url == track.url {
                var itemTrack = playerVM.queue[i].track
                applyFields(to: &itemTrack)
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: itemTrack)
            }
            for i in 0..<playerVM.playerTracks.count where playerVM.playerTracks[i].id == track.id || playerVM.playerTracks[i].url == track.url {
                applyFields(to: &playerVM.playerTracks[i])
            }
        }

        let oldHash = track.smartHash
        let effectiveNewHash = newSmartHash ?? track.smartHash ?? ""
        Task {
            await TrackMetadataCacheService.shared.updateTags(
                oldHash: oldHash,
                newHash: effectiveNewHash,
                title: payload.title,
                artist: payload.artist,
                albumArtist: normalizedAlbumArtist,
                album: payload.album,
                year: parsedYear,
                trackNumber: parsedTrackNumber,
                genre: normalizedGenre,
                fallbackTrack: updatedTrack
            )
        }

        return updatedTrack
    }

    /// Updates a track's sidecar LRC lyrics URL across library tracks, playlists, player state, and metadata cache.
    func applyTrackLyricsURL(
        _ lrcURL: URL?,
        for track: Track,
        playerVM: PlayerViewModel?
    ) {
        func apply(to target: inout Track) {
            target.lyricsURL = lrcURL
        }

        for idx in tracks.indices where tracks[idx].id == track.id || tracks[idx].url == track.url {
            apply(to: &tracks[idx])
        }
        var playlistChanged = false
        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices where playlists[pIdx].tracks[tIdx].id == track.id || playlists[pIdx].tracks[tIdx].url == track.url {
                apply(to: &playlists[pIdx].tracks[tIdx])
                playlistChanged = true
            }
        }
        updateFilteredTracks()
        saveTracksToCache()
        if playlistChanged { savePlaylistsToCache() }

        if let playerVM {
            if var current = playerVM.currentTrack, current.id == track.id || current.url == track.url {
                apply(to: &current)
                playerVM.currentTrack = current
            }
            var favChanged = false
            for i in playerVM.favorites.indices where playerVM.favorites[i].id == track.id || playerVM.favorites[i].url == track.url {
                apply(to: &playerVM.favorites[i])
                favChanged = true
            }
            if favChanged { playerVM.saveState() }
            for i in playerVM.queue.indices where playerVM.queue[i].track.id == track.id || playerVM.queue[i].track.url == track.url {
                var itemTrack = playerVM.queue[i].track
                apply(to: &itemTrack)
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: itemTrack)
            }
            for i in playerVM.playerTracks.indices where playerVM.playerTracks[i].id == track.id || playerVM.playerTracks[i].url == track.url {
                apply(to: &playerVM.playerTracks[i])
            }
        }

        NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)
        if let hash = track.smartHash, !hash.isEmpty {
            let path = lrcURL?.path
            Task {
                await TrackMetadataCacheService.shared.updateLyricsURL(path, for: hash)
            }
        }
    }

    /// Updates a track's ReplayGain values across library tracks, playlists, player state, and metadata cache.
    func applyTrackReplayGain(
        gain: Float?,
        peak: Float?,
        albumGain: Float?,
        albumPeak: Float?,
        for track: Track,
        playerVM: PlayerViewModel?
    ) {
        func apply(to target: inout Track) {
            target.replayGain = gain
            target.replayGainPeak = peak
            target.replayGainAlbum = albumGain
            target.replayGainAlbumPeak = albumPeak
        }

        var updatedTrack = track
        for idx in tracks.indices where tracks[idx].id == track.id || tracks[idx].url == track.url {
            apply(to: &tracks[idx])
            updatedTrack = tracks[idx]
        }
        var playlistChanged = false
        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices where playlists[pIdx].tracks[tIdx].id == track.id || playlists[pIdx].tracks[tIdx].url == track.url {
                apply(to: &playlists[pIdx].tracks[tIdx])
                playlistChanged = true
            }
        }
        updateFilteredTracks()
        saveTracksToCache()
        if playlistChanged { savePlaylistsToCache() }

        if let playerVM {
            if var current = playerVM.currentTrack, current.id == track.id || current.url == track.url {
                apply(to: &current)
                playerVM.currentTrack = current
            }
            var favChanged = false
            for i in playerVM.favorites.indices where playerVM.favorites[i].id == track.id || playerVM.favorites[i].url == track.url {
                apply(to: &playerVM.favorites[i])
                favChanged = true
            }
            if favChanged { playerVM.saveState() }
            for i in playerVM.queue.indices where playerVM.queue[i].track.id == track.id || playerVM.queue[i].track.url == track.url {
                var itemTrack = playerVM.queue[i].track
                apply(to: &itemTrack)
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: itemTrack)
            }
            for i in playerVM.playerTracks.indices where playerVM.playerTracks[i].id == track.id || playerVM.playerTracks[i].url == track.url {
                apply(to: &playerVM.playerTracks[i])
            }
        }

        NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)
        let hash = track.smartHash ?? SmartTrackIDService.makeHash(for: track.url) ?? ""
        if !hash.isEmpty {
            Task {
                await TrackMetadataCacheService.shared.updateReplayGain(
                    for: hash,
                    gain: gain,
                    peak: peak,
                    albumGain: albumGain,
                    albumPeak: albumPeak,
                    fallbackTrack: updatedTrack
                )
            }
        }
    }

    /// Updates a track's artwork URL across library tracks, playlists, and player state.
    func applyTrackAlbumArtURL(
        _ artURL: URL?,
        for track: Track,
        playerVM: PlayerViewModel?
    ) {
        for idx in tracks.indices where tracks[idx].id == track.id || tracks[idx].url == track.url {
            tracks[idx].albumArtURL = artURL
        }
        var playlistChanged = false
        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices where playlists[pIdx].tracks[tIdx].id == track.id || playlists[pIdx].tracks[tIdx].url == track.url {
                playlists[pIdx].tracks[tIdx].albumArtURL = artURL
                playlistChanged = true
            }
        }
        updateFilteredTracks()
        saveTracksToCache()
        if playlistChanged { savePlaylistsToCache() }

        if let playerVM {
            if var current = playerVM.currentTrack, current.id == track.id || current.url == track.url {
                current.albumArtURL = artURL
                playerVM.currentTrack = current
            }
            var favChanged = false
            for i in playerVM.favorites.indices where playerVM.favorites[i].id == track.id || playerVM.favorites[i].url == track.url {
                playerVM.favorites[i].albumArtURL = artURL
                favChanged = true
            }
            if favChanged { playerVM.saveState() }
            for i in playerVM.queue.indices where playerVM.queue[i].track.id == track.id || playerVM.queue[i].track.url == track.url {
                var itemTrack = playerVM.queue[i].track
                itemTrack.albumArtURL = artURL
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: itemTrack)
            }
            for i in playerVM.playerTracks.indices where playerVM.playerTracks[i].id == track.id || playerVM.playerTracks[i].url == track.url {
                playerVM.playerTracks[i].albumArtURL = artURL
            }
        }

        ImageCache.shared.clearMemory()
        NotificationCenter.default.post(name: NSNotification.Name("UserArtworkDidChange"), object: nil)
    }

    /// Invalidates cached metadata and artwork for a track and re-reads all metadata fresh from disk.
    func refreshTrackMetadata(
        for track: Track,
        playerVM: PlayerViewModel?
    ) async -> Track? {
        let oldHash = track.smartHash
        let currentHash = SmartTrackIDService.makeHash(for: track.url)
        MediaFormatDetector.invalidateCache(for: track.url)
        MetadataReader.invalidateCachedArtwork(for: track.url)
        if let oldHash, !oldHash.isEmpty {
            await TrackMetadataCacheService.shared.remove(for: oldHash)
        }
        if let currentHash, !currentHash.isEmpty, currentHash != oldHash {
            await TrackMetadataCacheService.shared.remove(for: currentHash)
        }

        let folderURL = watchedFolders.first(where: { track.url.path.hasPrefix($0.url.path) })?.url
        let startedFolder = folderURL.map { SecurityScopeManager.shared.startAccessing($0) } ?? false
        let startedFile = SecurityScopeManager.shared.startAccessing(track.url)
        defer {
            if startedFile { SecurityScopeManager.shared.stopAccessing(track.url) }
            if let folderURL, startedFolder { SecurityScopeManager.shared.stopAccessing(folderURL) }
        }

        guard var fresh = await MetadataReader.readTrack(from: track.url) else {
            return nil
        }
        fresh.albumArtURL = await MetadataReader.enrichArtwork(for: fresh)

        let preservedID = track.id
        let preservedRating = fresh.rating ?? track.rating

        func copyFresh(into target: inout Track) {
            target = Track(
                id: target.id,
                url: fresh.url,
                fileName: fresh.fileName,
                title: fresh.title,
                artist: fresh.artist,
                albumArtist: fresh.albumArtist,
                album: fresh.album,
                year: fresh.year,
                duration: fresh.duration,
                trackNumber: fresh.trackNumber,
                genre: fresh.genre,
                rating: fresh.rating ?? target.rating,
                albumArtURL: fresh.albumArtURL,
                replayGain: fresh.replayGain,
                replayGainPeak: fresh.replayGainPeak,
                replayGainAlbum: fresh.replayGainAlbum,
                replayGainAlbumPeak: fresh.replayGainAlbumPeak,
                lyricsURL: fresh.lyricsURL,
                unsyncedLyrics: fresh.unsyncedLyrics,
                cueStartTime: target.cueStartTime,
                smartHash: fresh.smartHash,
                videoURL: fresh.videoURL
            )
        }

        var updatedTrack = Track(
            id: preservedID,
            url: fresh.url,
            fileName: fresh.fileName,
            title: fresh.title,
            artist: fresh.artist,
            albumArtist: fresh.albumArtist,
            album: fresh.album,
            year: fresh.year,
            duration: fresh.duration,
            trackNumber: fresh.trackNumber,
            genre: fresh.genre,
            rating: preservedRating,
            albumArtURL: fresh.albumArtURL,
            replayGain: fresh.replayGain,
            replayGainPeak: fresh.replayGainPeak,
            replayGainAlbum: fresh.replayGainAlbum,
            replayGainAlbumPeak: fresh.replayGainAlbumPeak,
            lyricsURL: fresh.lyricsURL,
            unsyncedLyrics: fresh.unsyncedLyrics,
            cueStartTime: track.cueStartTime,
            smartHash: fresh.smartHash,
            videoURL: fresh.videoURL
        )

        for idx in tracks.indices where tracks[idx].id == track.id || tracks[idx].url == track.url {
            copyFresh(into: &tracks[idx])
            updatedTrack = tracks[idx]
        }
        var playlistChanged = false
        for pIdx in playlists.indices {
            for tIdx in playlists[pIdx].tracks.indices where playlists[pIdx].tracks[tIdx].id == track.id || playlists[pIdx].tracks[tIdx].url == track.url {
                copyFresh(into: &playlists[pIdx].tracks[tIdx])
                playlistChanged = true
            }
        }
        updateFilteredTracks()
        saveTracksToCache()
        if playlistChanged { savePlaylistsToCache() }

        if let playerVM {
            if var current = playerVM.currentTrack, current.id == track.id || current.url == track.url {
                copyFresh(into: &current)
                playerVM.currentTrack = current
            }
            var favChanged = false
            for i in playerVM.favorites.indices where playerVM.favorites[i].id == track.id || playerVM.favorites[i].url == track.url {
                copyFresh(into: &playerVM.favorites[i])
                favChanged = true
            }
            if favChanged { playerVM.saveState() }
            for i in playerVM.queue.indices where playerVM.queue[i].track.id == track.id || playerVM.queue[i].track.url == track.url {
                var itemTrack = playerVM.queue[i].track
                copyFresh(into: &itemTrack)
                playerVM.queue[i] = QueueItem(id: playerVM.queue[i].id, track: itemTrack)
            }
            for i in playerVM.playerTracks.indices where playerVM.playerTracks[i].id == track.id || playerVM.playerTracks[i].url == track.url {
                copyFresh(into: &playerVM.playerTracks[i])
            }
        }

        NotificationCenter.default.post(name: .smartPlaylistsNeedRefresh, object: nil)
        return updatedTrack
    }

    /// Cancels background tasks and resets all in-memory library state for a full app reset.
    func resetLibraryState() {
        activeScanTask?.cancel()
        activeScanTask = nil
        activeEnrichTask?.cancel()
        activeEnrichTask = nil
        stopEnrichTimer()
        isLoading = false
        isScanning = false
        isEnriching = false
        isIncrementalScanRunning = false
        isRestoring = false
        folderQueue.removeAll()
        folderQueueCount = 0
        enrichProgress = (0, 0)
        enrichPhase = 1
        enrichElapsedTime = 0
        enrichFormattedTime = ""
        tracks.removeAll()
        filteredTracks.removeAll()
        albumGroups.removeAll()
        artistGroups.removeAll()
        genreGroups.removeAll()
        playlists.removeAll()
        watchedFolders.removeAll()
        cueAlbums.removeAll()
        watchModes.removeAll()
        searchText = ""
    }
    
    func importM3UList(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        for url in urls {
            await importM3UInternal(url)
        }
    }

    func importM3UInternal(_ url: URL) async {
        let (name, trackURLs) = M3UParser.parse(url)
        guard !trackURLs.isEmpty else { return }

        let content = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1))

        let (tracksByPath, tracksByName, cueTracksByPath) = await MainActor.run { () -> ([String: Track], [String: Track], [String: Track]) in
            let byPath = Dictionary(self.tracks.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
            let byName = Dictionary(self.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
            let cueTracks = self.cueAlbums.flatMap { $0.makeTracks() }
            let cueByPath = Dictionary(cueTracks.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
            return (byPath, byName, cueByPath)
        }

        var loaded: [Track] = []
        var missingURLs: [URL] = []

        for tURL in trackURLs {
            if let track = tracksByPath[tURL.path] ?? tracksByName[tURL.lastPathComponent] ?? cueTracksByPath[tURL.path] {
                loaded.append(track)
            } else {
                missingURLs.append(tURL)
            }
        }

        for tURL in missingURLs {
            if FileManager.default.fileExists(atPath: tURL.path) {
                if let track = await MetadataReader.readTrack(from: tURL) {
                    loaded.append(track)
                }
            }
        }

        guard !loaded.isEmpty else { return }

        await MainActor.run {
            var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
                lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
            )
            state.savedPlaylists.removeAll { $0.name == name }
            if let content = content {
                state.savedPlaylists.append(SavedPlaylist(name: name, m3uContent: content))
            }
            if !state.playlistPaths.contains(url.path) {
                state.playlistPaths.append(url.path)
            }
            PlayerStateManager.shared.saveLibrary(state)

            let existingTrackPaths = Set(self.tracks.map { $0.url.path })
            for track in loaded {
                if !existingTrackPaths.contains(track.url.path) && track.cueStartTime == nil {
                    self.tracks.append(track)
                }
            }

            self.playlists.removeAll { $0.name == name }
            self.playlists.append((name: name, tracks: loaded))
            self.updateFilteredTracks()
            self.savePlaylistsToCache()
        }
    }

    func importM3U(_ url: URL) {
        Task.detached(priority: .userInitiated) {
            await self.importM3UInternal(url)
        }
    }

    func savePlaylistsToCache() {
        var state = PlayerStateManager.shared.loadLibrary() ?? LibraryState(
            lastFolderPath: nil, playlistPaths: [], savedPlaylists: []
        )

        state.cachedPlaylists = playlists.map {
            CachedPlaylist(
                name: $0.name,
                trackPaths: $0.tracks.map { $0.smartHash ?? $0.url.path },
                totalTrackCount: $0.tracks.count
            )
        }

        PlayerStateManager.shared.saveLibrary(state)
    }

    func loadPlaylistsFromCache() {
        guard let state = PlayerStateManager.shared.loadLibrary() else { return }

        let watchedPaths = watchedFolders.map {
            $0.url.path.hasSuffix("/") ? $0.url.path : $0.url.path + "/"
        }

        playlists = state.cachedPlaylists.compactMap { cached -> (String, [Track])? in
            let trackList: [Track] = cached.trackPaths.compactMap { path in

                // 1. Match by smartHash
                if let track = self.tracks.first(where: { $0.smartHash == path }) {
                    return track
                }

                // 2. Match by file path
                if let track = self.tracks.first(where: { $0.url.path == path }) {
                    if watchedPaths.isEmpty { return track }
                    if watchedPaths.contains(where: { track.url.path.hasPrefix($0) }) { return track }
                }

                // 3. Match by file name
                if let track = self.tracks.first(where: {
                    $0.url.lastPathComponent == URL(fileURLWithPath: path).lastPathComponent
                }) {
                    if watchedPaths.isEmpty { return track }
                    if watchedPaths.contains(where: { track.url.path.hasPrefix($0) }) { return track }
                }

                return nil
            }

            return (cached.name, trackList)
        }

        if playlists.isEmpty && !state.savedPlaylists.isEmpty {
            for saved in state.savedPlaylists {
                let baseDir = watchedFolders.first?.url ?? AppStoragePaths.documentsURL
                let (name, trackURLs) = M3UParser.parseContent(saved.m3uContent, baseDir: baseDir, defaultName: saved.name)
                var list: [Track] = []
                for tURL in trackURLs {
                    if let track = self.tracks.first(where: { $0.url.path == tURL.path })
                        ?? self.tracks.first(where: { $0.url.lastPathComponent == tURL.lastPathComponent }) {
                        list.append(track)
                    }
                }
                if !list.isEmpty {
                    playlists.append((name: name, tracks: list))
                }
            }
        }
    }
    
    func restoreLastFolder() -> URL? {
        guard let state = PlayerStateManager.shared.loadLibrary() else { return nil }
        if let bookmarkData = state.lastFolderBookmark,
           let (url, _) = SecurityScopeManager.shared.resolveBookmark(data: bookmarkData) {
            _ = SecurityScopeManager.shared.startAccessing(url)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return url
            }
        }
        guard let path = state.lastFolderPath else { return nil }
        let url = URL(fileURLWithPath: path)
        _ = SecurityScopeManager.shared.startAccessing(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return url
    }
    private func recalculateLibraryStatistics() {
        let allTracks = self.tracks
        Task { @MainActor in
            LibraryStatisticsService.shared.rebuildAndSave(tracks: allTracks)
        }
    }
}
extension LibraryViewModel {
    /// Sorted list of available non-unknown genres for rule pickers.
    var availableGenres: [String] {
        let unknown = NSLocalizedString("unknown_genre", comment: "")
        return genreGroups
            .map(\.genre)
            .filter { !$0.isEmpty && $0 != unknown }
            .sorted()
    }
}
