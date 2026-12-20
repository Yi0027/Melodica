// Services,UserArtworkManager.swift
// Manages custom user-assigned cover artwork for artists, genres, playlists, and smart playlists.

import Foundation
import SwiftUI
import CryptoKit

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Saves, downsamples, and deletes custom artwork images for library categories.
enum UserArtworkManager {

    /// Identifies the entity type and key to which custom artwork is assigned.
    enum ArtworkType: Identifiable {
        case artist(String)
        case genre(String)
        case playlist(String)
        case smartPlaylist(UUID)
        case track(String)
        case album(String)

        var id: String { identifier }

        var folderName: String {
            switch self {
            case .artist: return "artist"
            case .genre: return "genre"
            case .playlist: return "playlist"
            case .smartPlaylist: return "smart"
            case .track: return "track"
            case .album: return "album"
            }
        }

        var identifier: String {
            switch self {
            case .artist(let name): return "artist:\(name)"
            case .genre(let name): return "genre:\(name)"
            case .playlist(let name): return "playlist:\(name)"
            case .smartPlaylist(let id): return "smart:\(id.uuidString)"
            case .track(let key): return "track:\(key)"
            case .album(let name): return "album:\(name.lowercased())"
            }
        }
    }

    static func trackArtworkKey(for track: Track) -> String {
        track.smartHash ?? track.url.path
    }

    // MARK: - Save
    
    @discardableResult
    static func save(_ image: PlatformImage, for type: ArtworkType) -> URL? {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        return saveData(data, for: type)
    }

    @discardableResult
    static func saveData(_ data: Data, for type: ArtworkType) -> URL? {
        let url = fileURL(for: type)
        do {
            try data.write(to: url, options: .atomicWrite)
        } catch {
            return nil
        }
        ImageCache.shared.clearMemory()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("UserArtworkDidChange"), object: type)
        }
        return url
    }

    // MARK: - Load

    /// Loads and downsamples the custom artwork image for the specified category type.
    static func load(for type: ArtworkType) -> PlatformImage? {
        let url = fileURL(for: type)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Downsample via ImageIO so the full-resolution image is not loaded into memory
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #elseif os(iOS)
        return UIImage(cgImage: cg)
        #endif
    }

    // MARK: - Delete

    /// Deletes the custom artwork file for the specified category type and clears the image cache.
    static func delete(for type: ArtworkType) {
        let url = fileURL(for: type)
        try? FileManager.default.removeItem(at: url)
        ImageCache.shared.clearMemory()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("UserArtworkDidChange"), object: type)
        }
    }

    // MARK: - Helpers
    /// Returns the file URL of the custom artwork if it exists on disk, used by grid and list views.
    static func imageURL(for type: ArtworkType) -> URL? {
        let url = fileURL(for: type)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func fileURL(for type: ArtworkType) -> URL {
        let folder = baseFolder().appendingPathComponent(type.folderName)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let hash = SHA256.hash(data: Data(type.identifier.utf8))
            .compactMap { String(format: "%02x", $0) }
            .joined()

        return folder.appendingPathComponent("\(hash).jpg")
    }

    private static func baseFolder() -> URL {
        let folder = AppStoragePaths.applicationSupportURL.appendingPathComponent("artwork")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
