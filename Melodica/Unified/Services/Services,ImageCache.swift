// Services,ImageCache.swift
// Downsampling in-memory and disk artwork cache with a SwiftUI CachedImage view.

import Foundation
import SwiftUI
import ImageIO
import CryptoKit

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Thread-safe artwork image cache that downsamples images via ImageIO to match target display dimensions.
nonisolated final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    /// Computes a stable SHA-256 hash or extracts the existing hash from a cached artwork URL.
    static func artworkHash(for url: URL) -> String {
        let rawName = url.deletingPathExtension().lastPathComponent
        if rawName.hasPrefix("melodica_art_") {
            return rawName.replacingOccurrences(of: "melodica_art_", with: "")
        }
        let digest = SHA256.hash(data: Data(url.path.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // Cache key = (URL, maxPixelSize).
    private final class CacheKey: NSObject {
        let url: NSURL
        let size: CGFloat
        init(_ url: NSURL, _ size: CGFloat) { self.url = url; self.size = size }
        override var hash: Int { url.hash ^ Int(size) }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return other.url == url && other.size == size
        }
    }

    private let cache = NSCache<CacheKey, PlatformImage>()
    private let queue = DispatchQueue(
        label: "melodica.imagecache.downsample",
        qos: .userInitiated
    )

    private init() {
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 80
    }

    /// Returns the directory used for persisted artwork and thumbnail caches.
    static func cacheDirectory() -> URL {
        let dir = AppStoragePaths.cachesURL.appendingPathComponent("ArtworkCache")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Retrieves a cached image for the exact target pixel size to avoid upscaling blur.
    func cachedImage(for url: URL, maxPixelSize: CGFloat) -> PlatformImage? {
        cache.object(forKey: CacheKey(url as NSURL, maxPixelSize))
    }

    /// Stores an in-memory image under the given URL and target pixel size.
    func storeImage(_ image: PlatformImage, for url: URL, maxPixelSize: CGFloat) {
        let key = CacheKey(url as NSURL, maxPixelSize)
        let cost: Int
        if let cg = image.platformCGImage {
            cost = cg.bytesPerRow * cg.height
        } else {
            cost = Int(image.size.width * image.size.height * 4)
        }
        cache.setObject(image, forKey: key, cost: cost)
    }

    /// Asynchronously loads and downsamples an image from disk to `maxPixelSize`.
    func loadImage(for url: URL, maxPixelSize: CGFloat) async -> PlatformImage? {
        let key = CacheKey(url as NSURL, maxPixelSize)

        if let cached = cache.object(forKey: key) {
            return cached
        }

        let image: PlatformImage? = await withCheckedContinuation { cont in
            queue.async {
                let img = Self.downsample(url: url, maxPixelSize: maxPixelSize)
                cont.resume(returning: img)
            }
        }

        if Task.isCancelled { return nil }

        if let image {
            let cost: Int
            if let cg = image.platformCGImage {
                cost = cg.bytesPerRow * cg.height
            } else {
                cost = Int(image.size.width * image.size.height * 4)
            }
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// Uses ImageIO to decode a downsampled thumbnail directly without loading the full-size image into memory.
    private static func downsample(url: URL, maxPixelSize: CGFloat) -> PlatformImage? {
        let maxPx = max(maxPixelSize, 1)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPx
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        #if os(macOS)
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #elseif os(iOS)
        return UIImage(cgImage: cgImage)
        #endif
    }

    func clearMemory() { cache.removeAllObjects() }
    func clearDiskCache() {
        let dir = Self.cacheDirectory()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    func clearAll() {
        clearMemory()
        clearDiskCache()
    }
}

/// SwiftUI view that asynchronously loads and displays a downsampled image from ImageCache.
struct CachedImage: View {
    let url: URL?
    let size: CGSize
    var trackId: UUID? = nil

    @State private var image: PlatformImage?

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholderView
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: size.width > 50 ? 8 : 5))
        .task(id: url) {
            guard let url else { image = nil; return }

            let maxPixel = max(size.width, size.height) * 2

            if let cached = ImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixel) {
                image = cached
                return
            }

            let loaded = await ImageCache.shared.loadImage(for: url, maxPixelSize: maxPixel)

            if Task.isCancelled { return }
            image = loaded
        }
    }

    @ViewBuilder
    private var placeholderView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size.width > 50 ? 8 : 5)
                .fill(Color.darkSurface)
            Image(systemName: "music.note")
                .font(.system(size: size.width * 0.25))
                .foregroundColor(.textMuted)
        }
    }
}
