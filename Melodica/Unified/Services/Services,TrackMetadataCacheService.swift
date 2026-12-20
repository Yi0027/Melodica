// Services,TrackMetadataCacheService.swift
// Actor managing the persistent SQLite3 cache of parsed track metadata keyed by smartHash.

import Foundation

/// Thread-safe cache service storing and updating parsed track tags, ratings, ReplayGain, and lyrics info.
actor TrackMetadataCacheService {
    static let shared = TrackMetadataCacheService()

    private var cache: [String: TrackMetadataCache] = [:]
    private var missingHashes: Set<String> = []
    private var dirtyHashes: Set<String> = []
    private var removedHashes: Set<String> = []
    private var didMigrateLegacyJSON = false
    private let legacyFileURL: URL
    private var saveTask: Task<Void, Never>?

    private init() {
        legacyFileURL = AppStoragePaths.cachesURL.appendingPathComponent("metadata_cache.json")
    }

    private func migrateLegacyIfNeeded() {
        guard !didMigrateLegacyJSON else { return }
        didMigrateLegacyJSON = true
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyFileURL.path) else { return }

        if !MelodicaDatabase.shared.hasMetadataCacheRows(),
           let data = try? Data(contentsOf: legacyFileURL),
           let decoded = try? JSONDecoder().decode([String: TrackMetadataCache].self, from: data),
           !decoded.isEmpty {
            let items = decoded.map { (hash: $0.key, metadata: $0.value) }
            MelodicaDatabase.shared.upsertMetadataBatch(items)
            for (k, v) in decoded {
                cache[k] = v
            }
        }
        try? fm.removeItem(at: legacyFileURL)
    }

    private func scheduleSave(debounce: TimeInterval = 0.5) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            if !Task.isCancelled {
                await self?.flush()
            }
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil

        let toRemove = Array(removedHashes)
        let toUpsert = dirtyHashes.compactMap { hash -> (hash: String, metadata: TrackMetadataCache)? in
            guard let item = cache[hash] else { return nil }
            return (hash: hash, metadata: item)
        }
        removedHashes.removeAll()
        dirtyHashes.removeAll()

        if !toRemove.isEmpty {
            MelodicaDatabase.shared.deleteMetadata(hashes: toRemove)
        }
        if !toUpsert.isEmpty {
            MelodicaDatabase.shared.upsertMetadataBatch(toUpsert)
        }
    }

    func metadata(for hash: String) -> TrackMetadataCache? {
        guard !hash.isEmpty else { return nil }
        migrateLegacyIfNeeded()
        if let hit = cache[hash] {
            return hit
        }
        if removedHashes.contains(hash) || missingHashes.contains(hash) {
            return nil
        }
        if let fetched = MelodicaDatabase.shared.fetchMetadata(forHash: hash) {
            cache[hash] = fetched
            return fetched
        }
        missingHashes.insert(hash)
        return nil
    }

    /// Loads all persisted metadata entries in a single batch (used at startup for fast library enrichment).
    func allMetadata() -> [String: TrackMetadataCache] {
        migrateLegacyIfNeeded()
        var merged = MelodicaDatabase.shared.fetchAllMetadata()
        for removed in removedHashes {
            merged.removeValue(forKey: removed)
        }
        for dirty in dirtyHashes {
            if let val = cache[dirty] {
                merged[dirty] = val
            }
        }
        for (k, v) in merged {
            cache[k] = v
            missingHashes.remove(k)
        }
        return merged
    }

    func save(_ metadata: TrackMetadataCache, for hash: String) {
        guard !hash.isEmpty else { return }
        migrateLegacyIfNeeded()
        cache[hash] = metadata
        missingHashes.remove(hash)
        removedHashes.remove(hash)
        dirtyHashes.insert(hash)
        scheduleSave()
    }

    func saveBatch(_ items: [(hash: String, metadata: TrackMetadataCache)]) {
        migrateLegacyIfNeeded()
        for item in items where !item.hash.isEmpty {
            cache[item.hash] = item.metadata
            missingHashes.remove(item.hash)
            removedHashes.remove(item.hash)
            dirtyHashes.insert(item.hash)
        }
        scheduleSave()
    }

    func remove(for hash: String) {
        migrateLegacyIfNeeded()
        cache.removeValue(forKey: hash)
        dirtyHashes.remove(hash)
        missingHashes.insert(hash)
        removedHashes.insert(hash)
        scheduleSave()
    }

    func clearAll() {
        saveTask?.cancel()
        saveTask = nil
        didMigrateLegacyJSON = true
        cache.removeAll()
        missingHashes.removeAll()
        dirtyHashes.removeAll()
        removedHashes.removeAll()
        MelodicaDatabase.shared.clearMetadataCache()
        try? FileManager.default.removeItem(at: legacyFileURL)
    }

    func updateRating(for hash: String, rating: Int?) {
        guard !hash.isEmpty else { return }
        if var existing = metadata(for: hash) {
            existing.rating = rating
            save(existing, for: hash)
        } else {
            let minimal = TrackMetadataCache(
                title: "", artist: "", albumArtist: nil, album: "",
                year: nil, trackNumber: nil, genre: nil, rating: rating,
                replayGain: nil, replayGainPeak: nil,
                replayGainAlbum: nil, replayGainAlbumPeak: nil,
                lyricsURL: nil, unsyncedLyrics: nil, duration: 0
            )
            save(minimal, for: hash)
        }
    }

    func updateTags(
        oldHash: String?,
        newHash: String,
        title: String,
        artist: String,
        albumArtist: String?,
        album: String,
        year: Int?,
        trackNumber: Int?,
        genre: String?,
        fallbackTrack: Track? = nil
    ) {
        let existing = oldHash.flatMap { metadata(for: $0) } ?? metadata(for: newHash)

        let duration = existing?.duration ?? fallbackTrack?.duration ?? 0
        let rating = existing?.rating ?? fallbackTrack?.rating
        let replayGain = existing?.replayGain ?? fallbackTrack?.replayGain
        let replayGainPeak = existing?.replayGainPeak ?? fallbackTrack?.replayGainPeak
        let replayGainAlbum = existing?.replayGainAlbum ?? fallbackTrack?.replayGainAlbum
        let replayGainAlbumPeak = existing?.replayGainAlbumPeak ?? fallbackTrack?.replayGainAlbumPeak
        let lyricsURL = existing?.lyricsURL ?? fallbackTrack?.lyricsURL?.path
        let unsyncedLyrics = existing?.unsyncedLyrics ?? fallbackTrack?.unsyncedLyrics
        let videoURL = existing?.videoURL ?? fallbackTrack?.videoURL?.path

        let updated = TrackMetadataCache(
            title: title,
            artist: artist,
            albumArtist: albumArtist,
            album: album,
            year: year,
            trackNumber: trackNumber,
            genre: genre,
            rating: rating,
            replayGain: replayGain,
            replayGainPeak: replayGainPeak,
            replayGainAlbum: replayGainAlbum,
            replayGainAlbumPeak: replayGainAlbumPeak,
            lyricsURL: lyricsURL,
            unsyncedLyrics: unsyncedLyrics,
            duration: duration,
            videoURL: videoURL
        )

        let targetKey = newHash.isEmpty ? (oldHash ?? "") : newHash
        if !targetKey.isEmpty {
            save(updated, for: targetKey)
        }
        if let old = oldHash, !old.isEmpty, old != targetKey {
            remove(for: old)
        }
    }

    func updateTags(
        for hash: String,
        title: String,
        artist: String,
        albumArtist: String?,
        album: String,
        year: Int?,
        trackNumber: Int?,
        genre: String?
    ) {
        if var existing = metadata(for: hash) {
            existing.title = title
            existing.artist = artist
            existing.albumArtist = albumArtist
            existing.album = album
            existing.year = year
            existing.trackNumber = trackNumber
            existing.genre = genre
            save(existing, for: hash)
        } else {
            let minimal = TrackMetadataCache(
                title: title,
                artist: artist,
                albumArtist: albumArtist,
                album: album,
                year: year,
                trackNumber: trackNumber,
                genre: genre,
                rating: nil,
                replayGain: nil,
                replayGainPeak: nil,
                replayGainAlbum: nil,
                replayGainAlbumPeak: nil,
                lyricsURL: nil,
                unsyncedLyrics: nil,
                duration: 0
            )
            save(minimal, for: hash)
        }
    }

    func updateVideoURL(_ videoPath: String?, for hash: String) {
        guard var existing = metadata(for: hash) else { return }
        if existing.videoURL != videoPath {
            existing.videoURL = videoPath
            save(existing, for: hash)
        }
    }

    func updateTrackNumber(_ trackNumber: Int?, for hash: String) {
        guard var existing = metadata(for: hash) else { return }
        if existing.trackNumber != trackNumber {
            existing.trackNumber = trackNumber
            save(existing, for: hash)
        }
    }

    func updateLyricsURL(_ lyricsPath: String?, for hash: String) {
        guard !hash.isEmpty else { return }
        if var existing = metadata(for: hash) {
            if existing.lyricsURL != lyricsPath {
                existing.lyricsURL = lyricsPath
                save(existing, for: hash)
            }
        }
    }

    func updateReplayGain(
        for hash: String,
        gain: Float?,
        peak: Float?,
        albumGain: Float?,
        albumPeak: Float?,
        fallbackTrack: Track? = nil
    ) {
        guard !hash.isEmpty else { return }
        if var existing = metadata(for: hash) {
            existing.replayGain = gain
            existing.replayGainPeak = peak
            existing.replayGainAlbum = albumGain
            existing.replayGainAlbumPeak = albumPeak
            save(existing, for: hash)
        } else if let t = fallbackTrack {
            let entry = TrackMetadataCache(
                title: t.title,
                artist: t.artist,
                albumArtist: t.albumArtist,
                album: t.album,
                year: t.year,
                trackNumber: t.trackNumber,
                genre: t.genre,
                rating: t.rating,
                replayGain: gain,
                replayGainPeak: peak,
                replayGainAlbum: albumGain,
                replayGainAlbumPeak: albumPeak,
                lyricsURL: t.lyricsURL?.path,
                unsyncedLyrics: t.unsyncedLyrics,
                duration: t.duration,
                videoURL: t.videoURL?.path
            )
            save(entry, for: hash)
        }
    }
}
