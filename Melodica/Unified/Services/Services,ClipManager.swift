// Services,ClipManager.swift
// Discovers sidecar music video clips for tracks, generates/caches 16:9 video thumbnails, and persists clip preferences.

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Manages music video sidecar discovery, thumbnail/duration caching, and user clip playback preferences.
@MainActor
final class ClipManager: ObservableObject {
    static let shared = ClipManager()

    nonisolated static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    nonisolated private static let extensionPriority: [String] = ["mp4", "m4v", "mov", "m4a"]
    nonisolated private static let clipSubfolderNames: [String] = ["Clips", "clips", "Videos", "videos"]

    // MARK: - Published Global Preferences

    @Published var globalAudioSource: ClipAudioSource = .videoFile {
        didSet {
            guard !isRestoring, oldValue != globalAudioSource else { return }
            store.audioSource = globalAudioSource
            scheduleSave()
        }
    }

    @Published var globalSubtitlesEnabled: Bool = true {
        didSet {
            guard !isRestoring, oldValue != globalSubtitlesEnabled else { return }
            store.subtitlesEnabled = globalSubtitlesEnabled
            scheduleSave()
        }
    }

    @Published var globalPreferredSubtitleKind: ClipSubtitleKind = .trackLRC {
        didSet {
            guard !isRestoring, oldValue != globalPreferredSubtitleKind else { return }
            store.preferredSubtitleKind = globalPreferredSubtitleKind
            scheduleSave()
        }
    }

    @Published var globalRepeatOne: Bool = false {
        didSet {
            guard !isRestoring, oldValue != globalRepeatOne else { return }
            store.repeatOne = globalRepeatOne
            scheduleSave()
        }
    }

    // MARK: - Internal State & Caches

    private var store = ClipSettingsStore()
    private var isRestoring = false
    private let settingsFileURL: URL
    private var saveTask: Task<Void, Never>?

    private let thumbnailCache = NSCache<NSString, PlatformImage>()
    private var durationCache: [String: TimeInterval] = [:]
    private var inFlightThumbnails: [String: Task<PlatformImage?, Never>] = [:]
    private var inFlightDurations: [String: Task<TimeInterval?, Never>] = [:]

    private init() {
        settingsFileURL = AppStoragePaths.applicationSupportURL.appendingPathComponent("clip_settings.json")
        thumbnailCache.totalCostLimit = 64 * 1024 * 1024
        thumbnailCache.countLimit = 120
        loadSettings()
    }

    // MARK: - Preferences API

    nonisolated static func trackPreferenceKey(for track: Track) -> String {
        if let hash = track.smartHash, !hash.isEmpty {
            return hash
        }
        return track.url.standardizedFileURL.path
    }

    func audioOffset(for track: Track) -> TimeInterval {
        let key = Self.trackPreferenceKey(for: track)
        return store.trackOverrides[key]?.audioOffset ?? 0
    }

    func setAudioOffset(_ offset: TimeInterval, for track: Track) {
        let clamped = min(max(offset, -60.0), 60.0)
        let rounded = (clamped * 20.0).rounded() / 20.0
        let key = Self.trackPreferenceKey(for: track)

        if abs(rounded) < 0.001 {
            if store.trackOverrides[key] != nil {
                store.trackOverrides.removeValue(forKey: key)
                scheduleSave()
            }
        } else {
            var override = store.trackOverrides[key] ?? TrackClipOverrides()
            if abs(override.audioOffset - rounded) >= 0.001 {
                override.audioOffset = rounded
                store.trackOverrides[key] = override
                scheduleSave()
            }
        }
    }

    func clearMemoryCache() {
        thumbnailCache.removeAllObjects()
        durationCache.removeAll()
    }

    func resetSettings() {
        saveTask?.cancel()
        saveTask = nil
        for task in inFlightThumbnails.values { task.cancel() }
        for task in inFlightDurations.values { task.cancel() }
        inFlightThumbnails.removeAll()
        inFlightDurations.removeAll()
        clearMemoryCache()

        store = ClipSettingsStore()
        isRestoring = true
        globalAudioSource = store.audioSource
        globalSubtitlesEnabled = store.subtitlesEnabled
        globalPreferredSubtitleKind = store.preferredSubtitleKind
        globalRepeatOne = store.repeatOne
        isRestoring = false

        try? FileManager.default.removeItem(at: settingsFileURL)
        try? FileManager.default.removeItem(at: Self.thumbnailCacheDirectory())
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsFileURL),
              let decoded = try? JSONDecoder().decode(ClipSettingsStore.self, from: data) else {
            return
        }
        store = decoded
        isRestoring = true
        globalAudioSource = decoded.audioSource
        globalSubtitlesEnabled = decoded.subtitlesEnabled
        globalPreferredSubtitleKind = decoded.preferredSubtitleKind
        globalRepeatOne = decoded.repeatOne
        isRestoring = false
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = store
        let destination = settingsFileURL
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                let dir = destination.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: destination, options: .atomicWrite)
            }.value
        }
    }

    // MARK: - Thumbnail & Duration Loading

    nonisolated static func thumbnailCacheDirectory() -> URL {
        let dir = AppStoragePaths.cachesURL.appendingPathComponent("ClipThumbnails", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    nonisolated private static func thumbnailDiskURL(for videoURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(videoURL.standardizedFileURL.path.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        return thumbnailCacheDirectory().appendingPathComponent("clip_thumb_\(hash).jpg")
    }

    /// Returns a cached or asynchronously generated 16:9 thumbnail preview for a video file.
    func thumbnail(for videoURL: URL) async -> PlatformImage? {
        let cacheKey = videoURL.standardizedFileURL.path as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) {
            return cached
        }

        let keyString = videoURL.standardizedFileURL.path
        if let existing = inFlightThumbnails[keyString] {
            return await existing.value
        }

        let task = Task<PlatformImage?, Never> { [weak self] in
            let jpegData = await Task.detached(priority: .utility) {
                await Self.loadOrGenerateThumbnailData(for: videoURL)
            }.value

            guard let self else {
                return jpegData.flatMap { PlatformImage(data: $0) }
            }
            let image = jpegData.flatMap { PlatformImage(data: $0) }
            if let image {
                let cost: Int
                if let cg = image.platformCGImage {
                    cost = cg.bytesPerRow * cg.height
                } else {
                    cost = Int(image.size.width * image.size.height * 4)
                }
                self.thumbnailCache.setObject(image, forKey: cacheKey, cost: cost)
            }
            self.inFlightThumbnails.removeValue(forKey: keyString)
            return image
        }

        inFlightThumbnails[keyString] = task
        return await task.value
    }

    /// Returns a cached or asynchronously loaded duration (in seconds) for a video file.
    func videoDuration(for videoURL: URL) async -> TimeInterval? {
        let key = videoURL.standardizedFileURL.path
        if let cached = durationCache[key] {
            return cached
        }

        if let existing = inFlightDurations[key] {
            return await existing.value
        }

        let task = Task<TimeInterval?, Never> { [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                await Self.extractDuration(for: videoURL)
            }.value

            guard let self else { return loaded }
            if let dur = loaded, dur > 0 {
                self.durationCache[key] = dur
            }
            self.inFlightDurations.removeValue(forKey: key)
            return loaded
        }

        inFlightDurations[key] = task
        return await task.value
    }

    nonisolated private static func loadOrGenerateThumbnailData(for videoURL: URL) async -> Data? {
        let needsSecurity = SecurityScopeManager.shared.startAccessing(videoURL)
        defer { if needsSecurity { SecurityScopeManager.shared.stopAccessing(videoURL) } }

        let diskURL = thumbnailDiskURL(for: videoURL)
        if FileManager.default.fileExists(atPath: diskURL.path) {
            let videoMod = (try? videoURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let thumbMod = (try? diskURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let isFresh: Bool
            if let v = videoMod, let t = thumbMod {
                isFresh = t >= v
            } else {
                isFresh = true
            }

            if isFresh, let data = try? Data(contentsOf: diskURL), !data.isEmpty {
                return data
            }
        }

        let readableURL = MediaFormatDetector.preferredReadableURL(for: videoURL)
        let asset = AVURLAsset(url: readableURL)
        var targetTime = CMTime.zero
        if let cmDuration = try? await asset.load(.duration) {
            let seconds = cmDuration.seconds
            if seconds.isFinite && seconds > 2.0 {
                targetTime = CMTime(seconds: min(seconds * 0.15, 10.0), preferredTimescale: 600)
            }
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)

        var cgImage: CGImage?
        if let result = try? await generator.image(at: targetTime) {
            cgImage = result.image
        } else if targetTime != .zero, let fallback = try? await generator.image(at: .zero) {
            cgImage = fallback.image
        }

        guard let finalCG = cgImage else { return nil }

        #if os(macOS)
        let rep = NSBitmapImageRep(cgImage: finalCG)
        let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        #elseif os(iOS)
        let jpegData = UIImage(cgImage: finalCG).jpegData(compressionQuality: 0.82)
        #endif

        if let jpegData {
            try? jpegData.write(to: diskURL, options: .atomicWrite)
        }
        return jpegData
    }

    nonisolated private static func extractDuration(for videoURL: URL) async -> TimeInterval? {
        let needsSecurity = SecurityScopeManager.shared.startAccessing(videoURL)
        defer { if needsSecurity { SecurityScopeManager.shared.stopAccessing(videoURL) } }

        let readableURL = MediaFormatDetector.preferredReadableURL(for: videoURL)
        let asset = AVURLAsset(url: readableURL)
        guard let cmDuration = try? await asset.load(.duration) else { return nil }
        let seconds = cmDuration.seconds
        return (seconds.isFinite && seconds > 0) ? seconds : nil
    }
}

// MARK: - Nonisolated Clip Matching Helpers

nonisolated extension ClipManager {

    /// Strips any virtual `#cue_...` URL fragment to obtain the underlying file URL on disk.
    static func realFileURL(from url: URL) -> URL {
        if let fragment = url.fragment, fragment.hasPrefix("cue_") {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.url ?? url
        }
        return url
    }

    /// Indexes discovered video URLs by their standardized parent directory path for fast incremental matching.
    static func indexVideosByDirectory(_ videoURLs: [URL]) -> [String: [URL]] {
        var map: [String: [URL]] = [:]
        for url in videoURLs {
            let dirPath = url.standardizedFileURL.deletingLastPathComponent().path
            map[dirPath, default: []].append(url)
        }
        return map
    }

    /// Searches for a matching video file for the given audio track URL and optional track title.
    static func findClip(
        for audioURL: URL,
        title: String? = nil,
        indexedVideosByDir: [String: [URL]]? = nil
    ) -> URL? {
        let realURL = realFileURL(from: audioURL)
        let baseDir = realURL.deletingLastPathComponent()
        let exactStem = realURL.deletingPathExtension().lastPathComponent

        var candidateStems: [String] = []
        if !exactStem.isEmpty {
            candidateStems.append(exactStem)
        }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidateStems.append(contentsOf: sanitizedStemVariants(for: title))
        }
        candidateStems = deduplicatedPreservingOrder(candidateStems)
        guard !candidateStems.isEmpty else { return nil }

        return matchClip(inBaseDirectory: baseDir, candidateStems: candidateStems, indexedVideosByDir: indexedVideosByDir)
    }

    /// Searches for a matching video file for CUE tracks using multiple candidate names.
    static func findClip(
        inDirectory dir: URL,
        candidateNames: [String],
        indexedVideosByDir: [String: [URL]]? = nil
    ) -> URL? {
        var stems: [String] = []
        for raw in candidateNames {
            stems.append(contentsOf: sanitizedStemVariants(for: raw))
        }
        stems = deduplicatedPreservingOrder(stems)
        guard !stems.isEmpty else { return nil }

        return matchClip(inBaseDirectory: dir, candidateStems: stems, indexedVideosByDir: indexedVideosByDir)
    }

    /// Re-anchors a previously saved clip URL after iOS sandbox container UUID changes, falling back to rediscovery.
    static func reanchorClipURL(_ url: URL, trackURL: URL, title: String?) -> URL? {
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #if os(iOS)
        if let range = url.path.range(of: "/Documents/") {
            let relative = String(url.path[range.upperBound...])
            let reanchored = AppStoragePaths.documentsURL.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: reanchored.path) {
                return reanchored
            }
        }
        #endif
        return findClip(for: trackURL, title: title)
    }

    // MARK: - Private Matching Mechanics

    private static func matchClip(
        inBaseDirectory baseDir: URL,
        candidateStems: [String],
        indexedVideosByDir: [String: [URL]]?
    ) -> URL? {
        let candidateDirs = [baseDir] + clipSubfolderNames.map { baseDir.appendingPathComponent($0, isDirectory: true) }

        // Pass 1: Look for exact filename stem match across track dir, Clips/, and Videos/
        // Pass 2: Fallback to sanitized title stem variants in priority order
        for stem in candidateStems {
            let normalizedStem = stem.lowercased()
            for dir in candidateDirs {
                let videos = listVideos(in: dir, indexedVideosByDir: indexedVideosByDir)
                guard !videos.isEmpty else { continue }

                let matches = videos.filter {
                    $0.deletingPathExtension().lastPathComponent.lowercased() == normalizedStem
                }
                if let best = selectBestVideoMatch(from: matches) {
                    return best
                }
            }
        }
        return nil
    }

    private static func listVideos(in dir: URL, indexedVideosByDir: [String: [URL]]?) -> [URL] {
        if let indexedVideosByDir {
            return indexedVideosByDir[dir.standardizedFileURL.path] ?? []
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path),
              let items = try? fm.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        return items.filter { url in
            supportedVideoExtensions.contains(url.pathExtension.lowercased())
        }
    }

    private static func selectBestVideoMatch(from candidates: [URL]) -> URL? {
        guard !candidates.isEmpty else { return nil }
        return candidates.min { lhs, rhs in
            let lExt = lhs.pathExtension.lowercased()
            let rExt = rhs.pathExtension.lowercased()
            let lPrio = extensionPriority.firstIndex(of: lExt) ?? Int.max
            let rPrio = extensionPriority.firstIndex(of: rExt) ?? Int.max
            if lPrio != rPrio {
                return lPrio < rPrio
            }
            return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
        }
    }

    private static func sanitizedStemVariants(for raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let illegal = CharacterSet(charactersIn: "/:\\*?\"<>|")
        let stripped = trimmed
            .components(separatedBy: illegal)
            .joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let spaced = trimmed
            .components(separatedBy: illegal)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let underscored = trimmed
            .components(separatedBy: illegal)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return [trimmed, stripped, spaced, underscored].filter { !$0.isEmpty }
    }

    private static func deduplicatedPreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items {
            let key = item.lowercased()
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }
}
