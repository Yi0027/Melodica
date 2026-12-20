// Components,IOSArtworkView.swift
// Cached artwork image view for iOS with automatic sandbox container re-anchoring and embedded tag fallback.

#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

/// Renders album or track artwork asynchronously using `ImageCache` with a music note placeholder.
struct IOSArtworkView: View {
    let artURL: URL?
    var trackURL: URL? = nil
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 8
    var showShadow: Bool = false

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage? = nil
    @State private var loadTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                placeholderView
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(
            color: showShadow ? Color.black.opacity(0.18) : .clear,
            radius: showShadow ? 12 : 0,
            x: 0,
            y: showShadow ? 6 : 0
        )
        .onAppear {
            loadImage()
        }
        .onChange(of: artURL) {
            loadImage()
        }
        .onChange(of: trackURL) {
            loadImage()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private var placeholderView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(uiColor: .secondarySystemBackground),
                    Color(uiColor: .tertiarySystemBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: "music.note")
                .font(.system(size: max(size * 0.42, 10), weight: .medium))
                .foregroundColor(Color(uiColor: .tertiaryLabel))
        }
    }

    /// Loads the image from memory/disk cache or falls back to extracting embedded track metadata.
    private func loadImage() {
        loadTask?.cancel()

        let maxPixel = max(size * displayScale, 64)

        if let url = artURL {
            let resolved = resolveValidURL(url)
            if let cached = ImageCache.shared.cachedImage(for: resolved, maxPixelSize: maxPixel) {
                self.image = cached
                return
            }

            loadTask = Task {
                let loaded = await ImageCache.shared.loadImage(for: resolved, maxPixelSize: maxPixel)
                if !Task.isCancelled, let loaded {
                    await MainActor.run {
                        withAnimation(.easeIn(duration: 0.15)) {
                            self.image = loaded
                        }
                    }
                    return
                }

                // Fallback: extract from trackURL if disk artwork is missing
                if let track = trackURL {
                    await extractFromTrack(track, maxPixel: maxPixel)
                } else if !Task.isCancelled {
                    await MainActor.run {
                        self.image = nil
                    }
                }
            }
        } else if let track = trackURL {
            let resolvedTrack = resolveValidURL(MediaFormatDetector.realFileURL(from: track))
            if let cached = ImageCache.shared.cachedImage(for: resolvedTrack, maxPixelSize: maxPixel) {
                self.image = cached
                return
            }
            loadTask = Task {
                await extractFromTrack(track, maxPixel: maxPixel)
            }
        } else {
            image = nil
        }
    }

    /// Extracts embedded artwork directly from the audio file via `AVURLAsset` and caches it for fast reuse.
    private func extractFromTrack(_ url: URL, maxPixel: CGFloat) async {
        let resolved = resolveValidURL(MediaFormatDetector.realFileURL(from: url))

        if let cached = ImageCache.shared.cachedImage(for: resolved, maxPixelSize: maxPixel) {
            if !Task.isCancelled {
                await MainActor.run {
                    self.image = cached
                }
            }
            return
        }

        if let diskArtURL = MetadataReader.cachedArtworkURL(for: resolved),
           let loaded = await ImageCache.shared.loadImage(for: diskArtURL, maxPixelSize: maxPixel) {
            ImageCache.shared.storeImage(loaded, for: resolved, maxPixelSize: maxPixel)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeIn(duration: 0.15)) {
                        self.image = loaded
                    }
                }
            }
            return
        }

        guard FileManager.default.fileExists(atPath: resolved.path) else {
            if !Task.isCancelled {
                await MainActor.run { self.image = nil }
            }
            return
        }

        let needsSecurity = SecurityScopeManager.shared.startAccessing(resolved)
        defer { if needsSecurity { SecurityScopeManager.shared.stopAccessing(resolved) } }

        let readableURL = MediaFormatDetector.preferredReadableURL(for: resolved)
        let asset = AVURLAsset(url: readableURL)
        guard let items = try? await asset.load(.metadata) else {
            if !Task.isCancelled {
                await MainActor.run { self.image = nil }
            }
            return
        }

        for item in items {
            if item.commonKey?.rawValue == AVMetadataKey.commonKeyArtwork.rawValue {
                if let data = try? await item.load(.dataValue) {
                    if let savedURL = MetadataReader.saveArtworkFromData(data, for: resolved),
                       let downsampled = await ImageCache.shared.loadImage(for: savedURL, maxPixelSize: maxPixel) {
                        ImageCache.shared.storeImage(downsampled, for: resolved, maxPixelSize: maxPixel)
                        if !Task.isCancelled {
                            await MainActor.run {
                                withAnimation(.easeIn(duration: 0.15)) {
                                    self.image = downsampled
                                }
                            }
                        }
                        return
                    } else if let img = UIImage(data: data) {
                        ImageCache.shared.storeImage(img, for: resolved, maxPixelSize: maxPixel)
                        if !Task.isCancelled {
                            await MainActor.run {
                                withAnimation(.easeIn(duration: 0.15)) {
                                    self.image = img
                                }
                            }
                        }
                        return
                    }
                }
            }
        }

        if !Task.isCancelled {
            await MainActor.run { self.image = nil }
        }
    }

    /// Re-anchors cached or Document paths if the iOS app container UUID changed.
    private func resolveValidURL(_ url: URL) -> URL {
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let path = url.path
        if let r = path.range(of: "/ArtworkCache/") {
            let rel = String(path[r.upperBound...])
            let cand = ImageCache.cacheDirectory().appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: cand.path) {
                return cand
            }
        }
        if let r = path.range(of: "/Documents/") {
            let rel = String(path[r.upperBound...])
            let cand = AppStoragePaths.documentsURL.appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: cand.path) {
                return cand
            }
        }
        return url
    }
}
#endif
