// Services,AppStoragePaths.swift
// Centralized directory paths for application support, caches, documents, and App Group storage.

import Foundation

/// Provides canonical sandbox-compliant storage URLs and one-time legacy data migration.
public enum AppStoragePaths: Sendable {
    /// Documents directory for user-visible files (shared via iOS Files app / iTunes File Sharing)
    public nonisolated static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    /// Canonical Application Support directory for Melodica
    public nonisolated static var applicationSupportURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Melodica", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: dir.path
            )
            #endif
        }
        return dir
    }

    /// Canonical Caches directory for Melodica
    public nonisolated static var cachesURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Melodica", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// Shared App Group container URL (if App Group is active) or fallback to applicationSupportURL
    public nonisolated static var sharedContainerURL: URL? {
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.-23.Melodica") {
            return groupURL
        }
        return applicationSupportURL
    }

    /// Temporary working directory for Melodica operations
    public nonisolated static var tmpURL: URL {
        let dir = applicationSupportURL.appendingPathComponent("tmp", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    public nonisolated static let migrationKey = "sandbox_migration_v1_completed"

    /// One-time migration from legacy non-sandboxed ~/Library/Application Support/Melodica (on macOS)
    public nonisolated static func migrateLegacyDataIfNeeded() {
        #if os(macOS)
        // Instant in-memory check — no disk operations on subsequent app launches
        if UserDefaults.standard.bool(forKey: migrationKey) {
            return
        }

        let targetAppSupport = applicationSupportURL
        let targetCaches = cachesURL
        let fm = FileManager.default

        let username = NSUserName()
        guard !username.isEmpty else {
            UserDefaults.standard.set(true, forKey: migrationKey)
            return
        }

        let legacyDir = URL(fileURLWithPath: "/Users/\(username)/Library/Application Support/Melodica", isDirectory: true)
        guard fm.fileExists(atPath: legacyDir.path),
              legacyDir.standardizedFileURL.path != targetAppSupport.standardizedFileURL.path else {
            UserDefaults.standard.set(true, forKey: migrationKey)
            return
        }

        guard let items = try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil) else {
            return
        }

        let cacheFilenames: Set<String> = [
            "metadata_cache.json",
            "waveform_cache.json",
            "auto_volume_cache.json",
            "melodica_cache.sqlite",
            "melodica_cache.sqlite-wal",
            "melodica_cache.sqlite-shm",
            "ArtworkCache"
        ]

        for item in items {
            let filename = item.lastPathComponent
            if filename.hasPrefix(".") { continue }

            let destination = cacheFilenames.contains(filename)
                ? targetCaches.appendingPathComponent(filename)
                : targetAppSupport.appendingPathComponent(filename)

            // If destination already exists, overwrite with the user's legacy version to restore their actual data
            if fm.fileExists(atPath: destination.path) {
                try? fm.removeItem(at: destination)
            }
            try? fm.copyItem(at: item, to: destination)
        }

        UserDefaults.standard.set(true, forKey: migrationKey)
        #endif
    }
}
