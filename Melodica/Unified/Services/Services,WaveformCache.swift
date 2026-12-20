// Services,WaveformCache.swift
// Persistent and in-memory cache storing precomputed audio waveform sample arrays in SQLite3.

import Foundation
import os

/// Represents a cached waveform entry containing normalized amplitude samples and track duration.
nonisolated struct WaveformCacheEntry: Codable, Sendable {
    let url: String
    let samples: [Float]
    let duration: TimeInterval
    let sampleCount: Int
}

/// Thread-safe actor managing bounded in-memory LRU caching and WAL SQLite3 persistence of track waveforms.
actor WaveformCache {
    static let shared = WaveformCache()

    private final class Storage: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock()
        var memoryCache: [String: WaveformCacheEntry] = [:]
        var accessOrder: [String] = []
        var pendingWrites: [String: WaveformCacheEntry] = [:]
        var pendingRemovals: Set<String> = []
        var didMigrateLegacyJSON = false
    }

    private let storage = Storage()
    private var saveTask: Task<Void, Never>?
    private static let maxMemoryEntries = 512

    private nonisolated static var legacyCacheURL: URL {
        AppStoragePaths.cachesURL.appendingPathComponent("waveform_cache.json")
    }

    private nonisolated func cacheKey(for url: URL) -> String {
        if let fragment = url.fragment, !fragment.isEmpty {
            return "\(url.path)#\(fragment)"
        }
        return url.path
    }

    private nonisolated static func migrateLegacyJSONIfNeeded(_ storage: Storage) {
        let shouldCheck = storage.lock.withLock { () -> Bool in
            guard !storage.didMigrateLegacyJSON else { return false }
            storage.didMigrateLegacyJSON = true
            return true
        }
        guard shouldCheck else { return }

        let legacyURL = legacyCacheURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyURL.path) else { return }

        if MelodicaDatabase.shared.waveformCount() == 0,
           let data = try? Data(contentsOf: legacyURL),
           let entries = try? JSONDecoder().decode([WaveformCacheEntry].self, from: data),
           !entries.isEmpty {
            MelodicaDatabase.shared.upsertWaveforms(entries)
        }
        try? fm.removeItem(at: legacyURL)
    }

    private nonisolated static func touchMemoryKey(_ key: String, storage: Storage) {
        if let idx = storage.accessOrder.firstIndex(of: key) {
            storage.accessOrder.remove(at: idx)
        }
        storage.accessOrder.append(key)
        while storage.accessOrder.count > maxMemoryEntries {
            let evicted = storage.accessOrder.removeFirst()
            storage.memoryCache.removeValue(forKey: evicted)
        }
    }

    private func scheduleSave(debounce: TimeInterval = 1.0) {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            if !Task.isCancelled {
                await self?.flush()
            }
        }
    }

    private nonisolated static func writePendingToDatabase(_ storage: Storage) {
        let (writes, removals): ([WaveformCacheEntry], [String]) = storage.lock.withLock {
            let w = Array(storage.pendingWrites.values)
            let r = Array(storage.pendingRemovals)
            storage.pendingWrites.removeAll()
            storage.pendingRemovals.removeAll()
            return (w, r)
        }
        if !removals.isEmpty {
            MelodicaDatabase.shared.deleteWaveforms(keys: removals)
        }
        if !writes.isEmpty {
            MelodicaDatabase.shared.upsertWaveforms(writes)
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        Self.writePendingToDatabase(storage)
    }

    nonisolated func flushSync() {
        Self.writePendingToDatabase(storage)
    }

    nonisolated func get(for url: URL) -> WaveformCacheEntry? {
        Self.migrateLegacyJSONIfNeeded(storage)
        let key = cacheKey(for: url)
        let pathKey = url.path

        if let cached = storage.lock.withLock({ () -> WaveformCacheEntry? in
            if let hit = storage.memoryCache[key] {
                Self.touchMemoryKey(key, storage: storage)
                return hit
            }
            if key != pathKey, let hit = storage.memoryCache[pathKey] {
                Self.touchMemoryKey(pathKey, storage: storage)
                return hit
            }
            return nil
        }) {
            return cached
        }

        let wasRemoved = storage.lock.withLock { storage.pendingRemovals.contains(key) }
        if wasRemoved { return nil }

        let fetched = MelodicaDatabase.shared.fetchWaveform(forKey: key)
            ?? (key != pathKey ? MelodicaDatabase.shared.fetchWaveform(forKey: pathKey) : nil)
        if let fetched {
            storage.lock.withLock {
                storage.memoryCache[fetched.url] = fetched
                Self.touchMemoryKey(fetched.url, storage: storage)
            }
        }
        return fetched
    }

    func set(for url: URL, samples: [Float], duration: TimeInterval) {
        Self.migrateLegacyJSONIfNeeded(storage)
        let key = cacheKey(for: url)
        let entry = WaveformCacheEntry(
            url: key,
            samples: samples,
            duration: duration,
            sampleCount: samples.count
        )
        storage.lock.withLock {
            storage.memoryCache[key] = entry
            Self.touchMemoryKey(key, storage: storage)
            storage.pendingRemovals.remove(key)
            storage.pendingWrites[key] = entry
        }
        scheduleSave()
    }

    func remove(for url: URL) {
        Self.migrateLegacyJSONIfNeeded(storage)
        let key = cacheKey(for: url)
        let pathKey = url.path
        storage.lock.withLock {
            storage.memoryCache.removeValue(forKey: key)
            storage.memoryCache.removeValue(forKey: pathKey)
            storage.accessOrder.removeAll { $0 == key || $0 == pathKey }
            storage.pendingWrites.removeValue(forKey: key)
            storage.pendingWrites.removeValue(forKey: pathKey)
            storage.pendingRemovals.insert(key)
            if pathKey != key {
                storage.pendingRemovals.insert(pathKey)
            }
        }
        scheduleSave()
    }

    func clearAll() {
        saveTask?.cancel()
        saveTask = nil
        storage.lock.withLock {
            storage.memoryCache.removeAll()
            storage.accessOrder.removeAll()
            storage.pendingWrites.removeAll()
            storage.pendingRemovals.removeAll()
            storage.didMigrateLegacyJSON = true
        }
        MelodicaDatabase.shared.clearWaveforms()
        try? FileManager.default.removeItem(at: Self.legacyCacheURL)
    }

    func cacheSize() -> Int {
        Self.migrateLegacyJSONIfNeeded(storage)
        flush()
        return MelodicaDatabase.shared.waveformCount()
    }
}
