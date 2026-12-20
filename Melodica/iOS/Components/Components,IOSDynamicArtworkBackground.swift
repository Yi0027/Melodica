// Components,IOSDynamicArtworkBackground.swift
// Full-screen ambient background gradient derived from the active track or album artwork palette on iOS.

#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

/// Renders a smooth edge-to-edge ambient background matching the dominant hue of the artwork.
struct IOSDynamicArtworkBackground: View {
    let artURL: URL?
    var trackURL: URL? = nil

    @State private var backgroundColor: Color = Color(red: 0.07, green: 0.08, blue: 0.10)
    @State private var ambientGlow: Color = Color(red: 0.11, green: 0.13, blue: 0.17)
    @State private var loadTask: Task<Void, Never>? = nil

    var body: some View {
        ZStack {
            // 1. Monolithic deep ambient canvas (solid, uniform from top to bottom)
            backgroundColor
                .ignoresSafeArea()

            // 2. Ultra-soft ambient bloom centered without any horizontal lines or seams
            RadialGradient(
                colors: [ambientGlow.opacity(0.35), Color.clear],
                center: .center,
                startRadius: 40,
                endRadius: 520
            )
            .ignoresSafeArea()
        }
        .animation(.easeInOut(duration: 0.45), value: backgroundColor)
        .onAppear {
            extractColors()
        }
        .onChange(of: artURL) {
            extractColors()
        }
        .onChange(of: trackURL) {
            extractColors()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    /// Asynchronously loads the artwork image and extracts its ambient base and glow colors.
    private func extractColors() {
        loadTask?.cancel()

        if let artURL {
            let resolvedURL = resolveURL(artURL)
            if let cached = ImageCache.shared.cachedImage(for: resolvedURL, maxPixelSize: 200)
                ?? UIImage(contentsOfFile: resolvedURL.path) {
                loadTask = Task.detached(priority: .userInitiated) {
                    let extracted = Self.extractPalette(from: cached)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self.backgroundColor = extracted.base
                        self.ambientGlow = extracted.glow
                    }
                }
                return
            }
        }

        if let trackURL {
            let resolvedTrackURL = resolveURL(trackURL)
            loadTask = Task.detached(priority: .userInitiated) {
                let image = await Self.loadEmbeddedArtwork(from: resolvedTrackURL)
                guard !Task.isCancelled else { return }
                if let image {
                    let extracted = Self.extractPalette(from: image)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self.backgroundColor = extracted.base
                        self.ambientGlow = extracted.glow
                    }
                } else {
                    await MainActor.run {
                        self.resetDefaultColors()
                    }
                }
            }
            return
        }

        resetDefaultColors()
    }

    /// Reads embedded artwork from an audio file URL when no cached cover URL exists.
    private static func loadEmbeddedArtwork(from url: URL) async -> UIImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        for item in items {
            if item.commonKey?.rawValue == AVMetadataKey.commonKeyArtwork.rawValue,
               let data = try? await item.load(.dataValue),
               let img = UIImage(data: data) {
                return img
            }
        }
        return nil
    }

    /// Re-anchors stale iOS container paths to the current ArtworkCache or Documents folder.
    private func resolveURL(_ url: URL) -> URL {
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let path = url.path
        if let r = path.range(of: "/ArtworkCache/") {
            let relative = String(path[r.upperBound...])
            let candidate = ImageCache.cacheDirectory().appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        if let r = path.range(of: "/Documents/") {
            let relative = String(path[r.upperBound...])
            let candidate = AppStoragePaths.documentsURL.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return url
    }

    private func resetDefaultColors() {
        backgroundColor = Color(red: 0.07, green: 0.08, blue: 0.10)
        ambientGlow = Color(red: 0.11, green: 0.13, blue: 0.17)
    }

    /// Downsamples the image to 16x16 using CoreGraphics and computes deep ambient base and glow colors.
    private nonisolated static func extractPalette(from image: UIImage) -> (base: Color, glow: Color) {
        guard let cgImage = image.cgImage else {
            return (
                Color(red: 0.07, green: 0.08, blue: 0.10),
                Color(red: 0.11, green: 0.13, blue: 0.17)
            )
        }

        let width = 16
        let height = 16
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var rawData = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return (
                Color(red: 0.07, green: 0.08, blue: 0.10),
                Color(red: 0.11, green: 0.13, blue: 0.17)
            )
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var totalR = 0.0, totalG = 0.0, totalB = 0.0
        var count = 0.0
        for i in stride(from: 0, to: rawData.count, by: bytesPerPixel) {
            let r = Double(rawData[i]) / 255.0
            let g = Double(rawData[i + 1]) / 255.0
            let b = Double(rawData[i + 2]) / 255.0
            totalR += r
            totalG += g
            totalB += b
            count += 1.0
        }
        guard count > 0 else {
            return (
                Color(red: 0.07, green: 0.08, blue: 0.10),
                Color(red: 0.11, green: 0.13, blue: 0.17)
            )
        }

        let avgR = totalR / count
        let avgG = totalG / count
        let avgB = totalB / count

        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let uiColor = UIColor(red: avgR, green: avgG, blue: avgB, alpha: 1.0)
        uiColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        let baseSat = min(max(s * 0.55, 0.12), 0.45)
        let baseBri = min(max(b * 0.22, 0.06), 0.12)
        let base = Color(UIColor(hue: h, saturation: baseSat, brightness: baseBri, alpha: 1.0))

        let glowSat = min(max(s * 0.70, 0.18), 0.55)
        let glowBri = min(max(b * 0.35, 0.09), 0.20)
        let glow = Color(UIColor(hue: h, saturation: glowSat, brightness: glowBri, alpha: 1.0))

        return (base, glow)
    }
}
#endif
