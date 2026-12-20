// Services,PlayerStateManager.swift
// Manages JSON persistence and backup recovery for playback state, queue, favorites, and library folder bookmarks.

import Foundation

/// Serializable snapshot of playback position, volume, repeat/shuffle modes, queue, and favorites.
struct PlayerState: Codable, Sendable {
    var currentTrackPath: String?
    var currentTime: TimeInterval
    var volume: Float
    var repeatMode: String
    var shuffleMode: Bool
    var queuePaths: [String]
    var favoriteInfos: [FavoriteInfo]?
    var timestamp: Date
    var currentCueStartTime: TimeInterval? 
    var activeContextID: String? = nil
    var playbackQueuePaths: [String]? = nil
}

struct SavedPlaylist: Codable {
    var name: String
    var m3uContent: String
}

/// Serializable snapshot of watched library folders, security bookmarks, and saved playlists.
struct LibraryState: Codable {
    var lastFolderPath: String?
    var lastFolderBookmark: Data?
    var watchedFolderPaths: [String: Bool]?
    var watchedFolderBookmarks: [String: Data]? = nil
    var playlistPaths: [String]
    var savedPlaylists: [SavedPlaylist]
    var cachedPlaylists: [CachedPlaylist] = []
    var folderWatchModes: [String: String]?
}
struct CachedPlaylist: Codable {
    var name: String
    var trackPaths: [String]
    var totalTrackCount: Int? = nil
}
/// Persists and loads PlayerState and LibraryState JSON files with automatic `.bak.json` fallback.
class PlayerStateManager {
    static let shared = PlayerStateManager()
    
    init() {
        AppStoragePaths.migrateLegacyDataIfNeeded()
        migrateFromOldState()
    }
    
    private var baseURL: URL {
        AppStoragePaths.applicationSupportURL
    }
    
    private var playerStateURL: URL {
        baseURL.appendingPathComponent("player_state.json")
    }
    
    private var libraryStateURL: URL {
        baseURL.appendingPathComponent("library_state.json")
    }

    private var jsonEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "+Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return encoder
    }

    private var jsonDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "+Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        return decoder
    }
    
    // MARK: - Player State

    private let saveQueue = DispatchQueue(label: "com.melodica.playerStateSave", qos: .utility)
    
    func savePlayer(_ state: PlayerState) {
        guard let data = try? jsonEncoder.encode(state) else { return }
        let url = playerStateURL
        let bakURL = baseURL.appendingPathComponent("player_state.bak.json")
        saveQueue.async {
            #if os(iOS)
            let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let writeOptions: Data.WritingOptions = .atomic
            #endif
            try? data.write(to: url, options: writeOptions)
            try? data.write(to: bakURL, options: writeOptions)
        }
    }

    func savePlayerSync(_ state: PlayerState) {
        guard let data = try? jsonEncoder.encode(state) else { return }
        let url = playerStateURL
        let bakURL = baseURL.appendingPathComponent("player_state.bak.json")
        saveQueue.sync {
            #if os(iOS)
            let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let writeOptions: Data.WritingOptions = .atomic
            #endif
            try? data.write(to: url, options: writeOptions)
            try? data.write(to: bakURL, options: writeOptions)
        }
    }
    
    func loadPlayer() -> PlayerState? {
        let candidates = [
            playerStateURL,
            baseURL.appendingPathComponent("player_state.bak.json")
        ]
        for url in candidates {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let state = try? jsonDecoder.decode(PlayerState.self, from: data) else {
                continue
            }
            return state
        }
        return nil
    }
    
    func clearPlayer() {
        try? FileManager.default.removeItem(at: playerStateURL)
        try? FileManager.default.removeItem(at: baseURL.appendingPathComponent("player_state.bak.json"))
    }
    
    // MARK: - Library State
    
    func saveLibrary(_ state: LibraryState) {
        do {
            let data = try jsonEncoder.encode(state)
            #if os(iOS)
            let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let writeOptions: Data.WritingOptions = .atomic
            #endif
            try data.write(to: libraryStateURL, options: writeOptions)
            let bakURL = baseURL.appendingPathComponent("library_state.bak.json")
            try? data.write(to: bakURL, options: writeOptions)
        } catch {
        }
    }
    
    func loadLibrary() -> LibraryState? {
        let candidates = [
            libraryStateURL,
            baseURL.appendingPathComponent("library_state.bak.json")
        ]
        for url in candidates {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  let state = try? jsonDecoder.decode(LibraryState.self, from: data) else {
                continue
            }
            return state
        }
        return nil
    }
    
    func clearLibrary() {
        try? FileManager.default.removeItem(at: libraryStateURL)
        try? FileManager.default.removeItem(at: baseURL.appendingPathComponent("library_state.bak.json"))
    }
    
    // MARK: - Migration
    
    private func migrateFromOldState() {
        let oldURL = baseURL.appendingPathComponent("player_state.json")
        guard FileManager.default.fileExists(atPath: oldURL.path) else { return }
        
        if FileManager.default.fileExists(atPath: libraryStateURL.path) { return }
        
        guard let data = try? Data(contentsOf: oldURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        
        var libState = LibraryState(lastFolderPath: nil, playlistPaths: [], savedPlaylists: [])
        var changed = false
        
        if let playlistPaths = json["playlistPaths"] as? [String], !playlistPaths.isEmpty {
            libState.playlistPaths = playlistPaths
            // Attempt to read M3U content for migration
            for path in playlistPaths {
                let url = URL(fileURLWithPath: path)
                if let content = (try? String(contentsOf: url, encoding: .utf8))
                    ?? (try? String(contentsOf: url, encoding: .isoLatin1)) {
                    let name = url.deletingPathExtension().lastPathComponent
                    libState.savedPlaylists.append(SavedPlaylist(name: name, m3uContent: content))
                }
            }
            changed = true
        }
        
        if let lastFolderPath = json["lastFolderPath"] as? String {
            libState.lastFolderPath = lastFolderPath
            changed = true
        }
        
        if changed {
            saveLibrary(libState)
        }
    }
}
struct FavoriteInfo: Codable, Sendable {
    let path: String
    let title: String
    let artist: String
    var smartHash: String? = nil
}
