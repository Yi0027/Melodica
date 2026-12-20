// Services,MelodicaDatabase.swift
// Unified SQLite3 schema, migrations, and typed DAO operations for Melodica library and cache storage.

#if os(macOS) || os(iOS)
import Foundation

/// Lightweight loudness cache record stored in `melodica_cache.sqlite`.
nonisolated struct AutoVolumeRecord: Sendable {
    let gain: Float
    let peak: Float
    let integratedLUFS: Float
    let modificationDate: TimeInterval?
    let fileSize: Int64?
}

/// Encodable non-scalar fields of `TrackStatistics` stored in `details_json`.
nonisolated private struct TrackStatisticsDetailsDTO: Codable, Sendable {
    var timeOfDay: [Int]
    var dayOfWeek: [Int]
    var playbackContext: [String: Int]
    var playHistory: [Date]
    var skipHistory: [Date]
    var contextStats: [String: ContextStatistics]
    var genrePenalties: [String: Date]
}

/// Manages `melodica_library.sqlite` (Application Support) and `melodica_cache.sqlite` (Caches).
nonisolated final class MelodicaDatabase: @unchecked Sendable {
    static let shared = MelodicaDatabase()

    private let libraryDB: SQLiteDatabase
    private let cacheDB: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        let libraryURL = AppStoragePaths.applicationSupportURL.appendingPathComponent("melodica_library.sqlite")
        let cacheURL = AppStoragePaths.cachesURL.appendingPathComponent("melodica_cache.sqlite")

        self.libraryDB = SQLiteDatabase(
            url: libraryURL,
            label: "com.melodica.sqlite.library",
            schemaVersion: 2,
            migrations: [
                (1, Self.migrateLibraryV1),
                (2, Self.migrateLibraryV2)
            ]
        )

        self.cacheDB = SQLiteDatabase(
            url: cacheURL,
            label: "com.melodica.sqlite.cache",
            schemaVersion: 1,
            migrations: [
                (1, Self.migrateCacheV1)
            ]
        )
    }

    // MARK: - Schema Migrations

    private static func migrateCacheV1(_ conn: SQLiteConnection) throws {
        try conn.exec("""
            CREATE TABLE IF NOT EXISTS waveform_cache (
                cache_key TEXT PRIMARY KEY,
                samples_blob BLOB NOT NULL,
                duration REAL NOT NULL,
                sample_count INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS metadata_cache (
                smart_hash TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                album_artist TEXT,
                album TEXT NOT NULL,
                year INTEGER,
                track_number INTEGER,
                genre TEXT,
                rating INTEGER,
                replay_gain REAL,
                replay_gain_peak REAL,
                replay_gain_album REAL,
                replay_gain_album_peak REAL,
                lyrics_url TEXT,
                unsynced_lyrics TEXT,
                duration REAL NOT NULL,
                video_url TEXT
            );

            CREATE TABLE IF NOT EXISTS auto_volume_cache (
                cache_key TEXT PRIMARY KEY,
                gain REAL NOT NULL,
                peak REAL NOT NULL,
                integrated_lufs REAL NOT NULL,
                modification_date REAL,
                file_size INTEGER
            );

            CREATE TABLE IF NOT EXISTS media_format_cache (
                file_path TEXT PRIMARY KEY,
                container TEXT NOT NULL,
                content_kind TEXT NOT NULL,
                file_size INTEGER NOT NULL,
                modification_time REAL NOT NULL
            );
        """)
    }

    private static func migrateLibraryV1(_ conn: SQLiteConnection) throws {
        try conn.exec("""
            CREATE TABLE IF NOT EXISTS tracks (
                id TEXT PRIMARY KEY,
                url TEXT NOT NULL,
                file_name TEXT NOT NULL,
                title TEXT NOT NULL,
                artist TEXT NOT NULL,
                album_artist TEXT,
                album TEXT NOT NULL,
                year INTEGER,
                duration REAL NOT NULL,
                track_number INTEGER,
                genre TEXT,
                rating INTEGER,
                album_art_url TEXT,
                replay_gain REAL,
                replay_gain_peak REAL,
                replay_gain_album REAL,
                replay_gain_album_peak REAL,
                lyrics_url TEXT,
                unsynced_lyrics TEXT,
                cue_start_time REAL,
                smart_hash TEXT,
                video_url TEXT,
                sort_order INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_tracks_url ON tracks(url);
            CREATE INDEX IF NOT EXISTS idx_tracks_smart_hash ON tracks(smart_hash);
            CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album);
            CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist);
            CREATE INDEX IF NOT EXISTS idx_tracks_genre ON tracks(genre);
            CREATE INDEX IF NOT EXISTS idx_tracks_sort_order ON tracks(sort_order);

            CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
                title, artist, album, genre,
                content='tracks', content_rowid='rowid'
            );

            CREATE TRIGGER IF NOT EXISTS tracks_ai AFTER INSERT ON tracks BEGIN
                INSERT INTO tracks_fts(rowid, title, artist, album, genre)
                VALUES (new.rowid, new.title, new.artist, new.album, COALESCE(new.genre, ''));
            END;

            CREATE TRIGGER IF NOT EXISTS tracks_ad AFTER DELETE ON tracks BEGIN
                INSERT INTO tracks_fts(tracks_fts, rowid, title, artist, album, genre)
                VALUES ('delete', old.rowid, old.title, old.artist, old.album, COALESCE(old.genre, ''));
            END;

            CREATE TRIGGER IF NOT EXISTS tracks_au AFTER UPDATE ON tracks BEGIN
                INSERT INTO tracks_fts(tracks_fts, rowid, title, artist, album, genre)
                VALUES ('delete', old.rowid, old.title, old.artist, old.album, COALESCE(old.genre, ''));
                INSERT INTO tracks_fts(rowid, title, artist, album, genre)
                VALUES (new.rowid, new.title, new.artist, new.album, COALESCE(new.genre, ''));
            END;

            CREATE TABLE IF NOT EXISTS cue_albums (
                id TEXT PRIMARY KEY,
                file_path TEXT NOT NULL,
                payload_json BLOB NOT NULL,
                sort_order INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS track_statistics (
                track_hash TEXT PRIMARY KEY,
                play_count INTEGER NOT NULL,
                skip_count INTEGER NOT NULL,
                last_played_at REAL,
                first_played_at REAL,
                last_skip_at REAL,
                total_time_listened REAL NOT NULL,
                library_added_at REAL,
                blocked_until REAL,
                details_json BLOB NOT NULL
            );
        """)
    }

    private static func migrateLibraryV2(_ conn: SQLiteConnection) throws {
        try conn.exec("""
            CREATE TABLE IF NOT EXISTS mcp_snapshots (
                id TEXT PRIMARY KEY,
                created_at REAL NOT NULL,
                tool_name TEXT NOT NULL,
                kind TEXT NOT NULL,
                summary TEXT NOT NULL,
                target_count INTEGER NOT NULL,
                payload_json BLOB NOT NULL,
                restored_at REAL
            );

            CREATE INDEX IF NOT EXISTS idx_mcp_snapshots_created ON mcp_snapshots(created_at DESC);

            CREATE TABLE IF NOT EXISTS mcp_activity_log (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                tool_name TEXT NOT NULL,
                args_summary TEXT NOT NULL,
                status TEXT NOT NULL,
                message TEXT NOT NULL,
                duration_ms INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_mcp_activity_timestamp ON mcp_activity_log(timestamp DESC);
        """)
    }

    // MARK: - Lifecycle

    func checkpointAll() {
        try? libraryDB.sync { $0.checkpoint() }
        try? cacheDB.sync { $0.checkpoint() }
    }

    func resetAll() {
        libraryDB.closeAndRemoveFiles()
        cacheDB.closeAndRemoveFiles()
    }

    // MARK: - Waveform Cache

    private static func encodeSamplesBlob(_ samples: [Float]) -> Data {
        samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return Data() }
            return Data(bytes: baseAddress, count: buffer.count * MemoryLayout<Float>.stride)
        }
    }

    private static func decodeSamplesBlob(_ data: Data) -> [Float] {
        let stride = MemoryLayout<Float>.stride
        guard !data.isEmpty, data.count % stride == 0 else { return [] }
        let count = data.count / stride
        var result = [Float](repeating: 0, count: count)
        result.withUnsafeMutableBytes { dst in
            _ = data.copyBytes(to: dst)
        }
        return result
    }

    func fetchWaveform(forKey key: String) -> WaveformCacheEntry? {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT cache_key, samples_blob, duration, sample_count
                FROM waveform_cache
                WHERE cache_key = ? LIMIT 1;
            """)
            stmt.bind(key, at: 1)
            guard try stmt.step(),
                  let k = stmt.columnString(0),
                  let blob = stmt.columnData(1) else {
                return nil
            }
            let samples = Self.decodeSamplesBlob(blob)
            let duration = stmt.columnDouble(2) ?? 0
            let count = stmt.columnInt(3) ?? samples.count
            return WaveformCacheEntry(url: k, samples: samples, duration: duration, sampleCount: count)
        }) ?? nil
    }

    func upsertWaveforms(_ entries: [WaveformCacheEntry]) {
        guard !entries.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("""
                    INSERT INTO waveform_cache (cache_key, samples_blob, duration, sample_count)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(cache_key) DO UPDATE SET
                        samples_blob = excluded.samples_blob,
                        duration = excluded.duration,
                        sample_count = excluded.sample_count;
                """)
                for entry in entries {
                    stmt.reset()
                    stmt.bind(entry.url, at: 1)
                    stmt.bind(Self.encodeSamplesBlob(entry.samples), at: 2)
                    stmt.bind(entry.duration, at: 3)
                    stmt.bind(entry.sampleCount, at: 4)
                    _ = try stmt.step()
                }
            }
        }
    }

    func deleteWaveforms(keys: [String]) {
        guard !keys.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("DELETE FROM waveform_cache WHERE cache_key = ?;")
                for key in keys {
                    stmt.reset()
                    stmt.bind(key, at: 1)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearWaveforms() {
        try? cacheDB.sync { conn in
            try conn.exec("DELETE FROM waveform_cache;")
        }
    }

    func waveformCount() -> Int {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("SELECT COUNT(*) FROM waveform_cache;")
            guard try stmt.step() else { return 0 }
            return stmt.columnInt(0) ?? 0
        }) ?? 0
    }

    // MARK: - Metadata Cache

    func fetchMetadata(forHash hash: String) -> TrackMetadataCache? {
        guard !hash.isEmpty else { return nil }
        return (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT title, artist, album_artist, album, year, track_number, genre, rating,
                       replay_gain, replay_gain_peak, replay_gain_album, replay_gain_album_peak,
                       lyrics_url, unsynced_lyrics, duration, video_url
                FROM metadata_cache
                WHERE smart_hash = ? LIMIT 1;
            """)
            stmt.bind(hash, at: 1)
            guard try stmt.step() else { return nil }
            return Self.readMetadataRow(stmt, startCol: 0)
        }) ?? nil
    }

    func fetchAllMetadata() -> [String: TrackMetadataCache] {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT smart_hash, title, artist, album_artist, album, year, track_number, genre, rating,
                       replay_gain, replay_gain_peak, replay_gain_album, replay_gain_album_peak,
                       lyrics_url, unsynced_lyrics, duration, video_url
                FROM metadata_cache;
            """)
            var result: [String: TrackMetadataCache] = [:]
            while try stmt.step() {
                guard let hash = stmt.columnString(0) else { continue }
                result[hash] = Self.readMetadataRow(stmt, startCol: 1)
            }
            return result
        }) ?? [:]
    }

    private static func readMetadataRow(_ stmt: SQLiteStatement, startCol c: Int32) -> TrackMetadataCache {
        TrackMetadataCache(
            title: stmt.columnString(c) ?? "",
            artist: stmt.columnString(c + 1) ?? "",
            albumArtist: stmt.columnString(c + 2),
            album: stmt.columnString(c + 3) ?? "",
            year: stmt.columnInt(c + 4),
            trackNumber: stmt.columnInt(c + 5),
            genre: stmt.columnString(c + 6),
            rating: stmt.columnInt(c + 7),
            replayGain: stmt.columnFloat(c + 8),
            replayGainPeak: stmt.columnFloat(c + 9),
            replayGainAlbum: stmt.columnFloat(c + 10),
            replayGainAlbumPeak: stmt.columnFloat(c + 11),
            lyricsURL: stmt.columnString(c + 12),
            unsyncedLyrics: stmt.columnString(c + 13),
            duration: stmt.columnDouble(c + 14) ?? 0,
            videoURL: stmt.columnString(c + 15)
        )
    }

    func upsertMetadataBatch(_ items: [(hash: String, metadata: TrackMetadataCache)]) {
        let valid = items.filter { !$0.hash.isEmpty }
        guard !valid.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("""
                    INSERT INTO metadata_cache (
                        smart_hash, title, artist, album_artist, album, year, track_number, genre, rating,
                        replay_gain, replay_gain_peak, replay_gain_album, replay_gain_album_peak,
                        lyrics_url, unsynced_lyrics, duration, video_url
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(smart_hash) DO UPDATE SET
                        title = excluded.title,
                        artist = excluded.artist,
                        album_artist = excluded.album_artist,
                        album = excluded.album,
                        year = excluded.year,
                        track_number = excluded.track_number,
                        genre = excluded.genre,
                        rating = excluded.rating,
                        replay_gain = excluded.replay_gain,
                        replay_gain_peak = excluded.replay_gain_peak,
                        replay_gain_album = excluded.replay_gain_album,
                        replay_gain_album_peak = excluded.replay_gain_album_peak,
                        lyrics_url = excluded.lyrics_url,
                        unsynced_lyrics = excluded.unsynced_lyrics,
                        duration = excluded.duration,
                        video_url = excluded.video_url;
                """)
                for item in valid {
                    let m = item.metadata
                    stmt.reset()
                    stmt.bind(item.hash, at: 1)
                    stmt.bind(m.title, at: 2)
                    stmt.bind(m.artist, at: 3)
                    stmt.bind(m.albumArtist, at: 4)
                    stmt.bind(m.album, at: 5)
                    stmt.bind(m.year, at: 6)
                    stmt.bind(m.trackNumber, at: 7)
                    stmt.bind(m.genre, at: 8)
                    stmt.bind(m.rating, at: 9)
                    stmt.bind(m.replayGain, at: 10)
                    stmt.bind(m.replayGainPeak, at: 11)
                    stmt.bind(m.replayGainAlbum, at: 12)
                    stmt.bind(m.replayGainAlbumPeak, at: 13)
                    stmt.bind(m.lyricsURL, at: 14)
                    stmt.bind(m.unsyncedLyrics, at: 15)
                    stmt.bind(m.duration, at: 16)
                    stmt.bind(m.videoURL, at: 17)
                    _ = try stmt.step()
                }
            }
        }
    }

    func deleteMetadata(hashes: [String]) {
        guard !hashes.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("DELETE FROM metadata_cache WHERE smart_hash = ?;")
                for hash in hashes {
                    stmt.reset()
                    stmt.bind(hash, at: 1)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearMetadataCache() {
        try? cacheDB.sync { conn in
            try conn.exec("DELETE FROM metadata_cache;")
        }
    }

    func hasMetadataCacheRows() -> Bool {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("SELECT 1 FROM metadata_cache LIMIT 1;")
            return try stmt.step()
        }) ?? false
    }

    // MARK: - Auto Volume Cache

    func fetchAutoVolume(forKey key: String) -> AutoVolumeRecord? {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT gain, peak, integrated_lufs, modification_date, file_size
                FROM auto_volume_cache
                WHERE cache_key = ? LIMIT 1;
            """)
            stmt.bind(key, at: 1)
            guard try stmt.step(),
                  let gain = stmt.columnFloat(0),
                  let peak = stmt.columnFloat(1),
                  let lufs = stmt.columnFloat(2) else {
                return nil
            }
            return AutoVolumeRecord(
                gain: gain,
                peak: peak,
                integratedLUFS: lufs,
                modificationDate: stmt.columnDouble(3),
                fileSize: stmt.columnInt64(4)
            )
        }) ?? nil
    }

    func upsertAutoVolumeBatch(_ items: [(key: String, record: AutoVolumeRecord)]) {
        guard !items.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("""
                    INSERT INTO auto_volume_cache (cache_key, gain, peak, integrated_lufs, modification_date, file_size)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(cache_key) DO UPDATE SET
                        gain = excluded.gain,
                        peak = excluded.peak,
                        integrated_lufs = excluded.integrated_lufs,
                        modification_date = excluded.modification_date,
                        file_size = excluded.file_size;
                """)
                for item in items {
                    let r = item.record
                    stmt.reset()
                    stmt.bind(item.key, at: 1)
                    stmt.bind(r.gain, at: 2)
                    stmt.bind(r.peak, at: 3)
                    stmt.bind(r.integratedLUFS, at: 4)
                    stmt.bind(r.modificationDate, at: 5)
                    stmt.bind(r.fileSize, at: 6)
                    _ = try stmt.step()
                }
            }
        }
    }

    func deleteAutoVolume(keys: [String]) {
        guard !keys.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("DELETE FROM auto_volume_cache WHERE cache_key = ?;")
                for key in keys {
                    stmt.reset()
                    stmt.bind(key, at: 1)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearAutoVolumeCache() {
        try? cacheDB.sync { conn in
            try conn.exec("DELETE FROM auto_volume_cache;")
        }
    }

    func hasAutoVolumeRows() -> Bool {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("SELECT 1 FROM auto_volume_cache LIMIT 1;")
            return try stmt.step()
        }) ?? false
    }

    // MARK: - Media Format Cache

    func fetchMediaFormat(forPath path: String) -> MediaInspectionResult? {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT container, content_kind, file_size, modification_time
                FROM media_format_cache
                WHERE file_path = ? LIMIT 1;
            """)
            stmt.bind(path, at: 1)
            guard try stmt.step(),
                  let containerRaw = stmt.columnString(0),
                  let kindRaw = stmt.columnString(1),
                  let container = MediaContainerFormat(rawValue: containerRaw),
                  let kind = MediaContentKind(rawValue: kindRaw),
                  let size = stmt.columnInt64(2),
                  let mtime = stmt.columnDouble(3) else {
                return nil
            }
            return MediaInspectionResult(
                container: container,
                contentKind: kind,
                fileSize: size,
                modificationTime: mtime
            )
        }) ?? nil
    }

    func upsertMediaFormatBatch(_ items: [(path: String, result: MediaInspectionResult)]) {
        guard !items.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("""
                    INSERT INTO media_format_cache (file_path, container, content_kind, file_size, modification_time)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(file_path) DO UPDATE SET
                        container = excluded.container,
                        content_kind = excluded.content_kind,
                        file_size = excluded.file_size,
                        modification_time = excluded.modification_time;
                """)
                for item in items {
                    stmt.reset()
                    stmt.bind(item.path, at: 1)
                    stmt.bind(item.result.container.rawValue, at: 2)
                    stmt.bind(item.result.contentKind.rawValue, at: 3)
                    stmt.bind(item.result.fileSize, at: 4)
                    stmt.bind(item.result.modificationTime, at: 5)
                    _ = try stmt.step()
                }
            }
        }
    }

    func deleteMediaFormats(paths: [String]) {
        guard !paths.isEmpty else { return }
        try? cacheDB.sync { conn in
            try conn.inTransaction {
                let stmt = try conn.prepare("DELETE FROM media_format_cache WHERE file_path = ?;")
                for path in paths {
                    stmt.reset()
                    stmt.bind(path, at: 1)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearMediaFormatCache() {
        try? cacheDB.sync { conn in
            try conn.exec("DELETE FROM media_format_cache;")
        }
    }

    func hasMediaFormatRows() -> Bool {
        (try? cacheDB.sync { conn in
            let stmt = try conn.prepare("SELECT 1 FROM media_format_cache LIMIT 1;")
            return try stmt.step()
        }) ?? false
    }

    // MARK: - Track Statistics

    func loadAllTrackStatistics() -> [String: TrackStatistics] {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT track_hash, play_count, skip_count, last_played_at, first_played_at,
                       last_skip_at, total_time_listened, library_added_at, blocked_until, details_json
                FROM track_statistics;
            """)
            var result: [String: TrackStatistics] = [:]
            while try stmt.step() {
                guard let hash = stmt.columnString(0) else { continue }
                var stats = TrackStatistics(trackHash: hash)
                stats.playCount = stmt.columnInt(1) ?? 0
                stats.skipCount = stmt.columnInt(2) ?? 0
                stats.lastPlayedDate = stmt.columnDouble(3).map { Date(timeIntervalSince1970: $0) }
                stats.firstPlayedDate = stmt.columnDouble(4).map { Date(timeIntervalSince1970: $0) }
                stats.lastSkipDate = stmt.columnDouble(5).map { Date(timeIntervalSince1970: $0) }
                stats.totalTimeListened = stmt.columnDouble(6) ?? 0
                stats.libraryAddedDate = stmt.columnDouble(7).map { Date(timeIntervalSince1970: $0) }
                stats.blockedUntil = stmt.columnDouble(8).map { Date(timeIntervalSince1970: $0) }

                if let jsonData = stmt.columnData(9),
                   !jsonData.isEmpty,
                   let details = try? decoder.decode(TrackStatisticsDetailsDTO.self, from: jsonData) {
                    stats.timeOfDay = details.timeOfDay
                    stats.dayOfWeek = details.dayOfWeek
                    stats.playbackContext = details.playbackContext
                    stats.playHistory = details.playHistory
                    stats.skipHistory = details.skipHistory
                    stats.contextStats = details.contextStats
                    stats.genrePenalties = details.genrePenalties
                }
                result[hash] = stats
            }
            return result
        }) ?? [:]
    }

    private func upsertStatistics(_ items: [TrackStatistics], on conn: SQLiteConnection) throws {
        let stmt = try conn.prepare("""
            INSERT INTO track_statistics (
                track_hash, play_count, skip_count, last_played_at, first_played_at,
                last_skip_at, total_time_listened, library_added_at, blocked_until, details_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(track_hash) DO UPDATE SET
                play_count = excluded.play_count,
                skip_count = excluded.skip_count,
                last_played_at = excluded.last_played_at,
                first_played_at = excluded.first_played_at,
                last_skip_at = excluded.last_skip_at,
                total_time_listened = excluded.total_time_listened,
                library_added_at = excluded.library_added_at,
                blocked_until = excluded.blocked_until,
                details_json = excluded.details_json;
        """)
        for s in items {
            let details = TrackStatisticsDetailsDTO(
                timeOfDay: s.timeOfDay,
                dayOfWeek: s.dayOfWeek,
                playbackContext: s.playbackContext,
                playHistory: s.playHistory,
                skipHistory: s.skipHistory,
                contextStats: s.contextStats,
                genrePenalties: s.genrePenalties
            )
            let detailsData = (try? encoder.encode(details)) ?? Data()
            stmt.reset()
            stmt.bind(s.trackHash, at: 1)
            stmt.bind(s.playCount, at: 2)
            stmt.bind(s.skipCount, at: 3)
            stmt.bind(s.lastPlayedDate?.timeIntervalSince1970, at: 4)
            stmt.bind(s.firstPlayedDate?.timeIntervalSince1970, at: 5)
            stmt.bind(s.lastSkipDate?.timeIntervalSince1970, at: 6)
            stmt.bind(s.totalTimeListened, at: 7)
            stmt.bind(s.libraryAddedDate?.timeIntervalSince1970, at: 8)
            stmt.bind(s.blockedUntil?.timeIntervalSince1970, at: 9)
            stmt.bind(detailsData, at: 10)
            _ = try stmt.step()
        }
    }

    func upsertTrackStatisticsBatch(_ items: [TrackStatistics]) {
        guard !items.isEmpty else { return }
        try? libraryDB.sync { conn in
            try conn.inTransaction {
                try upsertStatistics(items, on: conn)
            }
        }
    }

    func replaceAllTrackStatistics(_ map: [String: TrackStatistics]) {
        try? libraryDB.sync { conn in
            try conn.inTransaction {
                try conn.exec("DELETE FROM track_statistics;")
                if !map.isEmpty {
                    try upsertStatistics(Array(map.values), on: conn)
                }
            }
        }
    }

    func clearTrackStatistics() {
        try? libraryDB.sync { conn in
            try conn.exec("DELETE FROM track_statistics;")
        }
    }

    func hasTrackStatisticsRows() -> Bool {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("SELECT 1 FROM track_statistics LIMIT 1;")
            return try stmt.step()
        }) ?? false
    }

    // MARK: - Tracks Library

    private static func parseStoredURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("file://"), let url = URL(string: raw) {
            return url
        }
        return URL(fileURLWithPath: raw)
    }

    func loadAllTracks() -> [Track] {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT id, url, file_name, title, artist, album_artist, album, year, duration,
                       track_number, genre, rating, album_art_url, replay_gain, replay_gain_peak,
                       replay_gain_album, replay_gain_album_peak, lyrics_url, unsynced_lyrics,
                       cue_start_time, smart_hash, video_url
                FROM tracks
                ORDER BY sort_order ASC;
            """)
            var result: [Track] = []
            while try stmt.step() {
                guard let idStr = stmt.columnString(0),
                      let urlStr = stmt.columnString(1),
                      let url = Self.parseStoredURL(urlStr) else {
                    continue
                }
                let id = UUID(uuidString: idStr) ?? UUID()
                let fileName = stmt.columnString(2) ?? url.lastPathComponent
                let track = Track(
                    id: id,
                    url: url,
                    fileName: fileName,
                    title: stmt.columnString(3) ?? fileName,
                    artist: stmt.columnString(4) ?? "",
                    albumArtist: stmt.columnString(5),
                    album: stmt.columnString(6) ?? "",
                    year: stmt.columnInt(7),
                    duration: stmt.columnDouble(8) ?? 0,
                    trackNumber: stmt.columnInt(9),
                    genre: stmt.columnString(10),
                    rating: stmt.columnInt(11),
                    albumArtURL: Self.parseStoredURL(stmt.columnString(12)),
                    replayGain: stmt.columnFloat(13),
                    replayGainPeak: stmt.columnFloat(14),
                    replayGainAlbum: stmt.columnFloat(15),
                    replayGainAlbumPeak: stmt.columnFloat(16),
                    lyricsURL: Self.parseStoredURL(stmt.columnString(17)),
                    unsyncedLyrics: stmt.columnString(18),
                    cueStartTime: stmt.columnDouble(19),
                    smartHash: stmt.columnString(20),
                    videoURL: Self.parseStoredURL(stmt.columnString(21))
                )
                result.append(track)
            }
            return result
        }) ?? []
    }

    func trackCount() -> Int {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("SELECT COUNT(*) FROM tracks;")
            guard try stmt.step() else { return 0 }
            return stmt.columnInt(0) ?? 0
        }) ?? 0
    }

    private static func writeTracks(_ tracks: [Track], on conn: SQLiteConnection) throws {
        try conn.exec("DELETE FROM tracks;")
        guard !tracks.isEmpty else { return }

        let stmt = try conn.prepare("""
            INSERT INTO tracks (
                id, url, file_name, title, artist, album_artist, album, year, duration,
                track_number, genre, rating, album_art_url, replay_gain, replay_gain_peak,
                replay_gain_album, replay_gain_album_peak, lyrics_url, unsynced_lyrics,
                cue_start_time, smart_hash, video_url, sort_order
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
        for (index, t) in tracks.enumerated() {
            stmt.reset()
            stmt.bind(t.id.uuidString, at: 1)
            stmt.bind(t.url.absoluteString, at: 2)
            stmt.bind(t.fileName, at: 3)
            stmt.bind(t.title, at: 4)
            stmt.bind(t.artist, at: 5)
            stmt.bind(t.albumArtist, at: 6)
            stmt.bind(t.album, at: 7)
            stmt.bind(t.year, at: 8)
            stmt.bind(t.duration.isFinite ? t.duration : 0, at: 9)
            stmt.bind(t.trackNumber, at: 10)
            stmt.bind(t.genre, at: 11)
            stmt.bind(t.rating, at: 12)
            stmt.bind(t.albumArtURL?.absoluteString, at: 13)
            stmt.bind(t.replayGain, at: 14)
            stmt.bind(t.replayGainPeak, at: 15)
            stmt.bind(t.replayGainAlbum, at: 16)
            stmt.bind(t.replayGainAlbumPeak, at: 17)
            stmt.bind(t.lyricsURL?.absoluteString, at: 18)
            stmt.bind(t.unsyncedLyrics, at: 19)
            stmt.bind(t.cueStartTime, at: 20)
            stmt.bind(t.smartHash, at: 21)
            stmt.bind(t.videoURL?.absoluteString, at: 22)
            stmt.bind(index, at: 23)
            _ = try stmt.step()
        }
    }

    func replaceAllTracks(_ tracks: [Track]) {
        try? libraryDB.sync { conn in
            try conn.inTransaction {
                try Self.writeTracks(tracks, on: conn)
            }
        }
    }

    func replaceAllTracksAsync(_ tracks: [Track]) {
        libraryDB.asyncWrite { conn in
            try? conn.inTransaction {
                try Self.writeTracks(tracks, on: conn)
            }
        }
    }

    func updateTrackRatingAsync(id: UUID, smartHash: String?, rating: Int?) {
        let idStr = id.uuidString
        libraryDB.asyncWrite { conn in
            try? conn.inTransaction {
                if let smartHash, !smartHash.isEmpty {
                    let stmt = try conn.prepare("UPDATE tracks SET rating = ? WHERE id = ? OR smart_hash = ?;")
                    stmt.bind(rating, at: 1)
                    stmt.bind(idStr, at: 2)
                    stmt.bind(smartHash, at: 3)
                    _ = try stmt.step()
                } else {
                    let stmt = try conn.prepare("UPDATE tracks SET rating = ? WHERE id = ?;")
                    stmt.bind(rating, at: 1)
                    stmt.bind(idStr, at: 2)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearTracks() {
        try? libraryDB.sync { conn in
            try conn.exec("DELETE FROM tracks;")
        }
    }

    // MARK: - CUE Albums

    func loadAllCUEAlbums() -> [CUEAlbum] {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("SELECT payload_json FROM cue_albums ORDER BY sort_order ASC;")
            var albums: [CUEAlbum] = []
            while try stmt.step() {
                if let data = stmt.columnData(0),
                   let album = try? decoder.decode(CUEAlbum.self, from: data) {
                    albums.append(album)
                }
            }
            return albums
        }) ?? []
    }

    func replaceAllCUEAlbums(_ albums: [CUEAlbum]) {
        try? libraryDB.sync { conn in
            try conn.inTransaction {
                try conn.exec("DELETE FROM cue_albums;")
                guard !albums.isEmpty else { return }
                let stmt = try conn.prepare("""
                    INSERT INTO cue_albums (id, file_path, payload_json, sort_order)
                    VALUES (?, ?, ?, ?);
                """)
                for (index, album) in albums.enumerated() {
                    guard let data = try? encoder.encode(album) else { continue }
                    let key = "\(album.file.path)|\(index)|\(album.title)"
                    stmt.reset()
                    stmt.bind(key, at: 1)
                    stmt.bind(album.file.path, at: 2)
                    stmt.bind(data, at: 3)
                    stmt.bind(index, at: 4)
                    _ = try stmt.step()
                }
            }
        }
    }

    func clearCUEAlbums() {
        try? libraryDB.sync { conn in
            try conn.exec("DELETE FROM cue_albums;")
        }
    }

    func hasCUEAlbumRows() -> Bool {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("SELECT 1 FROM cue_albums LIMIT 1;")
            return try stmt.step()
        }) ?? false
    }

    // MARK: - FTS5 Search

    /// Queries `tracks_fts` with sanitized prefix tokens and returns matching track IDs ordered by BM25 rank.
    func searchTrackIDsFTS(query: String, limit: Int = 100) -> [String] {
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        let sanitized = tokens
            .map { token -> String in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
            .joined(separator: " AND ")

        return (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT tracks.id
                FROM tracks_fts
                JOIN tracks ON tracks.rowid = tracks_fts.rowid
                WHERE tracks_fts MATCH ?
                ORDER BY bm25(tracks_fts)
                LIMIT ?;
            """)
            stmt.bind(sanitized, at: 1)
            stmt.bind(max(1, limit), at: 2)
            var ids: [String] = []
            while try stmt.step() {
                if let id = stmt.columnString(0) {
                    ids.append(id)
                }
            }
            return ids
        }) ?? []
    }

    // MARK: - MCP Snapshots & Activity Log

    struct MCPSnapshotDBRow: Sendable {
        let id: String
        let createdAt: TimeInterval
        let toolName: String
        let kind: String
        let summary: String
        let targetCount: Int
        let payloadJSON: Data
        let restoredAt: TimeInterval?
    }

    struct MCPActivityDBRow: Sendable {
        let id: String
        let timestamp: TimeInterval
        let toolName: String
        let argsSummary: String
        let status: String
        let message: String
        let durationMs: Int
    }

    func insertMCPSnapshot(_ row: MCPSnapshotDBRow) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                INSERT INTO mcp_snapshots (
                    id, created_at, tool_name, kind, summary, target_count, payload_json, restored_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    created_at = excluded.created_at,
                    tool_name = excluded.tool_name,
                    kind = excluded.kind,
                    summary = excluded.summary,
                    target_count = excluded.target_count,
                    payload_json = excluded.payload_json,
                    restored_at = excluded.restored_at;
            """)
            stmt.bind(row.id, at: 1)
            stmt.bind(row.createdAt, at: 2)
            stmt.bind(row.toolName, at: 3)
            stmt.bind(row.kind, at: 4)
            stmt.bind(row.summary, at: 5)
            stmt.bind(row.targetCount, at: 6)
            stmt.bind(row.payloadJSON, at: 7)
            stmt.bind(row.restoredAt, at: 8)
            _ = try stmt.step()
        }
    }

    func loadMCPSnapshots(limit: Int = 100) -> [MCPSnapshotDBRow] {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT id, created_at, tool_name, kind, summary, target_count, payload_json, restored_at
                FROM mcp_snapshots
                ORDER BY created_at DESC
                LIMIT ?;
            """)
            stmt.bind(max(1, limit), at: 1)
            var result: [MCPSnapshotDBRow] = []
            while try stmt.step() {
                guard let id = stmt.columnString(0),
                      let toolName = stmt.columnString(2),
                      let kind = stmt.columnString(3),
                      let summary = stmt.columnString(4),
                      let payloadJSON = stmt.columnData(6) else {
                    continue
                }
                result.append(MCPSnapshotDBRow(
                    id: id,
                    createdAt: stmt.columnDouble(1) ?? 0,
                    toolName: toolName,
                    kind: kind,
                    summary: summary,
                    targetCount: stmt.columnInt(5) ?? 0,
                    payloadJSON: payloadJSON,
                    restoredAt: stmt.columnDouble(7)
                ))
            }
            return result
        }) ?? []
    }

    func markMCPSnapshotRestored(id: String, at date: Date) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("UPDATE mcp_snapshots SET restored_at = ? WHERE id = ?;")
            stmt.bind(date.timeIntervalSince1970, at: 1)
            stmt.bind(id, at: 2)
            _ = try stmt.step()
        }
    }

    func deleteMCPSnapshot(id: String) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("DELETE FROM mcp_snapshots WHERE id = ?;")
            stmt.bind(id, at: 1)
            _ = try stmt.step()
        }
    }

    func clearMCPSnapshots() {
        try? libraryDB.sync { conn in
            try conn.exec("DELETE FROM mcp_snapshots;")
        }
    }

    func pruneMCPSnapshots(keepLast: Int = 100) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                DELETE FROM mcp_snapshots
                WHERE id NOT IN (
                    SELECT id FROM mcp_snapshots ORDER BY created_at DESC LIMIT ?
                );
            """)
            stmt.bind(max(0, keepLast), at: 1)
            _ = try stmt.step()
        }
    }

    func insertMCPActivity(_ row: MCPActivityDBRow) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                INSERT INTO mcp_activity_log (
                    id, timestamp, tool_name, args_summary, status, message, duration_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?);
            """)
            stmt.bind(row.id, at: 1)
            stmt.bind(row.timestamp, at: 2)
            stmt.bind(row.toolName, at: 3)
            stmt.bind(row.argsSummary, at: 4)
            stmt.bind(row.status, at: 5)
            stmt.bind(row.message, at: 6)
            stmt.bind(row.durationMs, at: 7)
            _ = try stmt.step()
        }
    }

    func loadMCPActivity(limit: Int = 500) -> [MCPActivityDBRow] {
        (try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                SELECT id, timestamp, tool_name, args_summary, status, message, duration_ms
                FROM mcp_activity_log
                ORDER BY timestamp DESC
                LIMIT ?;
            """)
            stmt.bind(max(1, limit), at: 1)
            var result: [MCPActivityDBRow] = []
            while try stmt.step() {
                guard let id = stmt.columnString(0),
                      let toolName = stmt.columnString(2),
                      let argsSummary = stmt.columnString(3),
                      let status = stmt.columnString(4),
                      let message = stmt.columnString(5) else {
                    continue
                }
                result.append(MCPActivityDBRow(
                    id: id,
                    timestamp: stmt.columnDouble(1) ?? 0,
                    toolName: toolName,
                    argsSummary: argsSummary,
                    status: status,
                    message: message,
                    durationMs: stmt.columnInt(6) ?? 0
                ))
            }
            return result
        }) ?? []
    }

    func clearMCPActivity() {
        try? libraryDB.sync { conn in
            try conn.exec("DELETE FROM mcp_activity_log;")
        }
    }

    func pruneMCPActivity(keepLast: Int = 500) {
        try? libraryDB.sync { conn in
            let stmt = try conn.prepare("""
                DELETE FROM mcp_activity_log
                WHERE id NOT IN (
                    SELECT id FROM mcp_activity_log ORDER BY timestamp DESC LIMIT ?
                );
            """)
            stmt.bind(max(0, keepLast), at: 1)
            _ = try stmt.step()
        }
    }
}
#endif
