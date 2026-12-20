// Services,LiveActivityManager.swift
// Manages the lifecycle and state updates of Lock Screen Live Activities, Dynamic Island, and Home Screen widgets.

#if os(iOS)
import Foundation
import UIKit
import ActivityKit
import WidgetKit
import AudioToolbox

/// Coordinates Live Activity, Dynamic Island, and Home Screen widget updates on iOS.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private var currentActivity: Activity<MelodicaLiveActivityAttributes>? = nil
    private var lastTrackID: UUID? = nil
    private var lastIsPlaying: Bool? = nil
    private var lastFavorite: Bool? = nil
    private var lastUpdatedTime: TimeInterval = -1
    private var lastArtworkTrackID: UUID? = nil
    private var lastSavedDiskArtTrackID: UUID? = nil
    private var cachedArtworkData: Data? = nil
    private var cachedLyricsTrackID: UUID? = nil
    private var cachedLyricsLines: [LyricsLine] = []
    private var cachedWaveformTrackID: UUID? = nil
    private var cachedWaveformBars: [Float] = []
    private var cachedBitrateTrackID: UUID? = nil
    private var cachedBitrateText: String = ""
    private var updateGeneration: UInt64 = 0

    private init() {}

    /// Schedules an asynchronous update of the Live Activity and Home Screen widgets.
    func startOrUpdate(
        track: Track,
        isPlaying: Bool,
        currentTime: TimeInterval,
        duration: TimeInterval,
        isFavorite: Bool
    ) {
        Task { @MainActor in
            await self.startOrUpdateAsync(
                track: track,
                isPlaying: isPlaying,
                currentTime: currentTime,
                duration: duration,
                isFavorite: isFavorite
            )
        }
    }

    /// Asynchronously updates shared widget defaults and the active Live Activity content state.
    func startOrUpdateAsync(
        track: Track,
        isPlaying: Bool,
        currentTime: TimeInterval,
        duration: TimeInterval,
        isFavorite: Bool
    ) async {
        updateGeneration &+= 1
        let myGeneration = updateGeneration

        let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
        suite.set(track.title.isEmpty ? track.fileName : track.title, forKey: "widget_title")
        suite.set(track.artist.isEmpty ? "Unknown Artist" : track.artist, forKey: "widget_artist")
        suite.set(track.album, forKey: "widget_album")
        suite.set(isPlaying, forKey: "widget_isPlaying")
        let ext = track.url.pathExtension.uppercased()
        suite.set(ext.isEmpty ? "AUDIO" : ext, forKey: "widget_format")
        suite.set(IOSThemeManager.shared.accentHex, forKey: "widget_accentHex")
        suite.set(true, forKey: "widget_hasTrack")

        let trackChangedForWidget = (track.id != lastSavedDiskArtTrackID)
        let stateChangedForWidget = (track.id != lastTrackID || isPlaying != lastIsPlaying)

        // Precompute track-specific file I/O (artwork thumbnail, bitrate, LRC lines) off the main thread
        let needArtwork = (lastArtworkTrackID != track.id)
        let needBitrate = (cachedBitrateTrackID != track.id)
        let needLyrics = SettingsManager.shared.liveActivityShowsLyrics && (cachedLyricsTrackID != track.id)

        if needArtwork || needBitrate || needLyrics || trackChangedForWidget {
            let trackCopy = track
            let customArtistArt = UserArtworkManager.load(for: .artist(track.artist))
            let precomputed = await Task.detached(priority: .utility) { () -> (art: Data?, bitrate: String?, lyrics: [LyricsLine]?) in
                let rawImage: PlatformImage? = (needArtwork || trackChangedForWidget)
                    ? await Self.resolveRawArtworkImageNonisolated(for: trackCopy, customArtistArt: customArtistArt)
                    : nil
                let art: Data? = (needArtwork || trackChangedForWidget)
                    ? Self.compressArtworkDataNonisolated(from: rawImage)
                    : nil
                let bitrate: String? = needBitrate
                    ? Self.resolveBitrateText(for: trackCopy)
                    : nil
                let lyrics: [LyricsLine]? = {
                    guard needLyrics else { return nil }
                    if let lrcURL = trackCopy.lyricsURL ?? LyricsParser.findLyrics(for: trackCopy.url) {
                        return LyricsParser.parseLinesOnly(lrcURL)
                    }
                    return []
                }()
                if trackChangedForWidget {
                    Self.saveArtworkToSharedStorage(rawImage: rawImage, fallbackData: art)
                }
                return (art, bitrate, lyrics)
            }.value

            guard myGeneration == self.updateGeneration else { return }

            if needArtwork || trackChangedForWidget {
                cachedArtworkData = precomputed.art
                lastArtworkTrackID = track.id
            }
            if trackChangedForWidget {
                lastSavedDiskArtTrackID = track.id
            }
            if let bitrate = precomputed.bitrate {
                cachedBitrateText = bitrate
                cachedBitrateTrackID = track.id
            }
            if let lyrics = precomputed.lyrics {
                cachedLyricsLines = lyrics
                cachedLyricsTrackID = track.id
            }
        } else if stateChangedForWidget {
            DispatchQueue.global(qos: .utility).async {
                WidgetCenter.shared.reloadTimelines(ofKind: "MelodicaWidgets")
            }
        }

        guard SettingsManager.shared.liveActivityEnabled else {
            endActivity(clearWidget: false)
            lastTrackID = track.id
            lastIsPlaying = isPlaying
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastTrackID = track.id
            lastIsPlaying = isPlaying
            return
        }

        let state = buildContentState(
            track: track,
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration,
            isFavorite: isFavorite
        )

        guard myGeneration == self.updateGeneration else { return }

        lastTrackID = track.id
        lastIsPlaying = isPlaying
        lastFavorite = isFavorite
        lastUpdatedTime = currentTime

        if let existing = currentActivity, existing.activityState == .active {
            lastTrackID = track.id
            nonisolated(unsafe) let target = existing
            await target.update(ActivityContent(state: state, staleDate: nil))
        } else if let activeExisting = Activity<MelodicaLiveActivityAttributes>.activities.first(where: { $0.activityState == .active }) {
            self.currentActivity = activeExisting
            self.lastTrackID = track.id
            nonisolated(unsafe) let target = activeExisting
            await target.update(ActivityContent(state: state, staleDate: nil))
        } else {
            for stale in Activity<MelodicaLiveActivityAttributes>.activities {
                nonisolated(unsafe) let target = stale
                await target.end(nil, dismissalPolicy: .immediate)
            }

            let attributes = MelodicaLiveActivityAttributes(trackIdString: "melodica_now_playing")
            do {
                let activity = try Activity<MelodicaLiveActivityAttributes>.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                self.currentActivity = activity
                self.lastTrackID = track.id
            } catch {
                print("Melodica LiveActivity request failed: \(error)")
            }
        }
    }

    /// Updates playback state and elapsed time on the Live Activity with 1 Hz throttling.
    func updatePlaybackState(isPlaying: Bool, currentTime: TimeInterval) {
        guard let playerVM = PlayerViewModel.shared,
              let track = playerVM.currentTrack else {
            endActivity()
            return
        }
        let isFav = playerVM.favorites.contains(where: { $0.id == track.id })
        if track.id == lastTrackID,
           isPlaying == lastIsPlaying,
           isFav == lastFavorite,
           abs(currentTime - lastUpdatedTime) < 1.0 {
            return
        }
        startOrUpdate(
            track: track,
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: playerVM.duration,
            isFavorite: isFav
        )
    }

    /// Triggers an immediate refresh of the current Now Playing Live Activity.
    func updateNowPlaying() {
        Task { @MainActor in
            await self.updateNowPlayingAsync()
        }
    }

    /// Asynchronously refreshes the current Now Playing Live Activity state.
    func updateNowPlayingAsync() async {
        guard let playerVM = PlayerViewModel.shared,
              let track = playerVM.currentTrack else {
            endActivity()
            return
        }
        await startOrUpdateAsync(
            track: track,
            isPlaying: playerVM.isPlaying,
            currentTime: playerVM.currentTime,
            duration: playerVM.duration,
            isFavorite: playerVM.favorites.contains(where: { $0.id == track.id })
        )
    }

    /// Ends all running Live Activities and optionally clears shared widget defaults.
    func endActivity(clearWidget: Bool = true) {
        updateGeneration &+= 1
        if clearWidget {
            let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
            suite.set(false, forKey: "widget_isPlaying")
            suite.set(false, forKey: "widget_hasTrack")
            suite.set("", forKey: "widget_title")
            suite.set("", forKey: "widget_artist")
            suite.set("", forKey: "widget_album")
            suite.set("", forKey: "widget_format")
            WidgetCenter.shared.reloadAllTimelines()
            lastTrackID = nil
            lastIsPlaying = nil
            lastFavorite = nil
            lastUpdatedTime = -1
            cachedArtworkData = nil
            lastArtworkTrackID = nil
            lastSavedDiskArtTrackID = nil
            cachedLyricsTrackID = nil
            cachedLyricsLines = []
            cachedWaveformTrackID = nil
            cachedWaveformBars = []
            cachedBitrateTrackID = nil
            cachedBitrateText = ""
        }

        let activitiesToEnd = Activity<MelodicaLiveActivityAttributes>.activities
        currentActivity = nil
        for activity in activitiesToEnd {
            nonisolated(unsafe) let target = activity
            Task {
                await target.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Assembles the ActivityKit `ContentState` payload from pre-cached track and DSP properties.
    private func buildContentState(
        track: Track,
        isPlaying: Bool,
        currentTime: TimeInterval,
        duration: TimeInterval,
        isFavorite: Bool
    ) -> MelodicaLiveActivityAttributes.ContentState {
        let settings = SettingsManager.shared

        // Codec & Audio Format
        let ext = track.url.pathExtension.uppercased()
        let formatText = ext.isEmpty ? "AUDIO" : ext

        let bitrateText = (cachedBitrateTrackID == track.id) ? cachedBitrateText : ""

        let replayGainText: String = {
            if let gain = track.replayGain {
                return String(format: "%+.1f dB", gain)
            }
            return ""
        }()

        // Active EQ Preset name
        let eqName: String = {
            if let id = EQPresetManager.shared.activePresetID,
               let preset = EQPresetManager.shared.presets.first(where: { $0.id == id }) {
                return preset.name
            }
            return EqualizerManager.shared.isEnabled ? "Custom" : "Flat"
        }()

        // Spatial Audio status
        let spatialName: String = {
            if settings.spatialAudioEnabled {
                switch settings.spatialAlgorithm {
                case "hrtf": return "HRTF"
                case "hrtfHQ": return "HRTF HQ"
                case "spherical": return "Spherical"
                case "soundField": return "Sound Field"
                default: return "Spatial"
                }
            } else {
                return "Off"
            }
        }()

        // Waveform: 36 bars (Real audio waveform or dynamic)
        var waveformBars: [Float] = []
        if settings.liveActivityShowsWaveform {
            if settings.liveActivityShowsRealWaveform {
                if cachedWaveformTrackID == track.id && !cachedWaveformBars.isEmpty {
                    waveformBars = cachedWaveformBars
                } else if let cached = WaveformCache.shared.get(for: track.url), !cached.samples.isEmpty {
                    let bars = resample(cached.samples.map { abs($0) }, to: 36)
                    cachedWaveformTrackID = track.id
                    cachedWaveformBars = bars
                    waveformBars = bars
                } else {
                    let trackToProcess = track
                    Task { [weak self] in
                        let samples = await VisualizationEngine.shared.generateWaveformSamples(
                            for: trackToProcess.url,
                            duration: trackToProcess.duration,
                            track: trackToProcess
                        )
                        if !samples.isEmpty {
                            await WaveformCache.shared.set(for: trackToProcess.url, samples: samples, duration: trackToProcess.duration)
                            let bars = self?.resample(samples.map { abs($0) }, to: 36) ?? []
                            await MainActor.run {
                                guard let self = self else { return }
                                guard PlayerViewModel.shared?.currentTrack?.id == trackToProcess.id else { return }
                                self.cachedWaveformTrackID = trackToProcess.id
                                self.cachedWaveformBars = bars
                                self.updateNowPlaying()
                            }
                        }
                    }

                    // Fallback to active engine samples or pleasant contour
                    let rawSamples = VisualizationEngine.shared.waveformData
                    if !rawSamples.isEmpty && rawSamples.contains(where: { abs($0) > 0.001 }) {
                        waveformBars = resample(rawSamples.map { abs($0) }, to: 36)
                    } else {
                        waveformBars = (0..<36).map { i in
                            let angle = Double(i) / 36.0 * .pi * 2.0
                            return Float(0.25 + 0.55 * abs(sin(angle * 1.5) * cos(angle * 2.5)))
                        }
                    }
                }
            } else {
                let rawSamples = VisualizationEngine.shared.waveformData
                if !rawSamples.isEmpty && rawSamples.contains(where: { abs($0) > 0.001 }) {
                    waveformBars = resample(rawSamples.map { abs($0) }, to: 36)
                } else {
                    waveformBars = (0..<36).map { i in
                        let angle = Double(i) / 36.0 * .pi * 2.0
                        return Float(0.25 + 0.55 * abs(sin(angle * 1.5) * cos(angle * 2.5)))
                    }
                }
            }
        }

        // Live lyrics snippet if enabled
        var currentLine: String? = nil
        var nextLine: String? = nil
        if settings.liveActivityShowsLyrics {
            let lines = (cachedLyricsTrackID == track.id) ? cachedLyricsLines : []
            if let idx = lines.lastIndex(where: { $0.time <= currentTime }) {
                currentLine = String(lines[idx].text.prefix(100))
                if idx + 1 < lines.count {
                    nextLine = String(lines[idx + 1].text.prefix(100))
                }
            }
        }

        // Playback dates for native zero-overhead 60fps SpringBoard timer
        let startDate = Date().addingTimeInterval(-currentTime)

        return MelodicaLiveActivityAttributes.ContentState(
            title: track.title.isEmpty ? track.fileName : track.title,
            artist: track.artist.isEmpty ? "Unknown Artist" : track.artist,
            album: track.album,
            isPlaying: isPlaying,
            playbackStartDate: startDate,
            playbackDuration: max(1, duration),
            elapsedSeconds: currentTime,
            audioFormat: formatText,
            bitrateText: bitrateText,
            replayGainText: replayGainText,
            isFavorite: isFavorite,
            isCrossfadeEnabled: settings.crossfadeEnabled,
            crossfadeSeconds: Int(settings.crossfadeDuration),
            isGaplessEnabled: settings.gaplessEnabled,
            eqPresetName: eqName,
            spatialAlgorithm: spatialName,
            waveformSamples: waveformBars,
            currentLyricsLine: currentLine,
            nextLyricsLine: nextLine,
            showsWaveform: settings.liveActivityShowsWaveform,
            showsSpecs: settings.liveActivityShowsSpecs,
            showsCrossfade: settings.liveActivityShowsCrossfade,
            showsGapless: settings.liveActivityShowsGapless,
            showsEQ: settings.liveActivityShowsEQ,
            showsSpatial: settings.liveActivityShowsSpatial,
            showsFavorite: settings.liveActivityShowsFavorite,
            islandShowsWaveform: settings.dynamicIslandShowsWaveform,
            islandShowsSpecs: settings.dynamicIslandShowsSpecs,
            islandShowsControls: settings.dynamicIslandShowsControls,
            islandShowsTrailingBars: settings.dynamicIslandShowsTrailingBars,
            artworkData: (lastArtworkTrackID == track.id) ? cachedArtworkData : nil,
            accentHex: IOSThemeManager.shared.accentHex
        )
    }

    /// Re-anchors cached or Document paths if the iOS sandbox container UUID changed.
    private nonisolated static func resolveValidArtworkPath(_ url: URL) -> URL {
        var candidate = url
        if candidate.fragment != nil {
            var comps = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
            comps?.fragment = nil
            if let stripped = comps?.url {
                candidate = stripped
            }
        }
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let path = candidate.path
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
        return candidate
    }

    /// Resolves track artwork sequentially across thumbnails, extracted cache, folder covers, embedded metadata, and user overrides.
    private nonisolated static func resolveRawArtworkImageNonisolated(
        for track: Track,
        customArtistArt: PlatformImage?
    ) async -> PlatformImage? {
        var rawImage: PlatformImage? = nil

        if let thumbURL = track.thumbURL(size: "400") {
            let resolved = resolveValidArtworkPath(thumbURL)
            if FileManager.default.fileExists(atPath: resolved.path),
               let img = PlatformImage.from(contentsOf: resolved) {
                rawImage = img
            }
        }

        if rawImage == nil, let artURL = track.albumArtURL {
            let resolved = resolveValidArtworkPath(artURL)
            if let cached = ImageCache.shared.cachedImage(for: resolved, maxPixelSize: 300) {
                rawImage = cached
            } else if FileManager.default.fileExists(atPath: resolved.path),
                      let img = PlatformImage.from(contentsOf: resolved) {
                rawImage = img
            }
        }

        if rawImage == nil, let userArt = customArtistArt {
            rawImage = userArt
        }

        if rawImage == nil {
            let folder = resolveValidArtworkPath(track.url).deletingLastPathComponent()
            let coverNames = [
                "cover.jpg", "cover.png", "cover.jpeg",
                "folder.jpg", "folder.png", "folder.jpeg",
                "front.jpg", "front.png", "artwork.jpg"
            ]
            for name in coverNames {
                let coverURL = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: coverURL.path),
                   let img = PlatformImage.from(contentsOf: coverURL) {
                    rawImage = img
                    break
                }
            }
        }

        if rawImage == nil, let extractedURL = await MetadataReader.enrichArtwork(for: track) {
            let resolved = resolveValidArtworkPath(extractedURL)
            if FileManager.default.fileExists(atPath: resolved.path),
               let img = PlatformImage.from(contentsOf: resolved) {
                rawImage = img
            }
        }

        return rawImage
    }

    /// Compresses resolved track artwork to a <= 2 KB JPEG thumbnail suitable for ActivityKit payloads.
    private nonisolated static func compressArtworkDataNonisolated(from rawImage: PlatformImage?) -> Data? {
        guard let img = rawImage else { return nil }

        #if os(iOS)
        func compress(image: UIImage, dimension: Int, quality: CGFloat) -> Data? {
            let width = dimension
            let height = dimension
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return nil }

            guard let cgSource = image.cgImage else { return nil }
            context.interpolationQuality = .medium
            context.draw(cgSource, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let outputCGImage = context.makeImage() else { return nil }

            let mutableData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(mutableData as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality
            ]
            CGImageDestinationAddImage(dest, outputCGImage, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return mutableData as Data
        }

        if let data = compress(image: img, dimension: 48, quality: 0.35), data.count <= 2048 {
            return data
        }
        if let fallback = compress(image: img, dimension: 40, quality: 0.20), fallback.count <= 2048 {
            return fallback
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Writes a 250x250 artwork JPEG into the App Group shared container for Home Screen widgets.
    private nonisolated static func saveArtworkToSharedStorage(rawImage: PlatformImage?, fallbackData: Data?) {
        guard let container = AppStoragePaths.sharedContainerURL else { return }
        let artURL = container.appendingPathComponent("now_playing_art.jpg")

        if let img = rawImage {
            #if os(iOS)
            let targetSize = CGSize(width: 250, height: 250)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let fullArt = renderer.image { _ in
                img.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            if let data = fullArt.jpegData(compressionQuality: 0.8) {
                try? data.write(to: artURL, options: .atomicWrite)
                WidgetCenter.shared.reloadTimelines(ofKind: "MelodicaWidgets")
                return
            }
            #endif
        } else if let fallbackData {
            try? fallbackData.write(to: artURL, options: .atomicWrite)
            WidgetCenter.shared.reloadTimelines(ofKind: "MelodicaWidgets")
            return
        }

        try? FileManager.default.removeItem(at: artURL)
        WidgetCenter.shared.reloadTimelines(ofKind: "MelodicaWidgets")
    }

    /// Reads or estimates the audio bitrate string (e.g. `"320 kbps"`) for a track off the main thread.
    private nonisolated static func resolveBitrateText(for track: Track) -> String {
        let url = track.url
        var fileID: AudioFileID?
        if AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID) == noErr, let fid = fileID {
            defer { AudioFileClose(fid) }
            var bitrate: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(fid, kAudioFilePropertyBitRate, &sz, &bitrate) == noErr, bitrate > 0 {
                let kbps = Int((Double(bitrate) / 1000.0).rounded())
                if kbps > 0 { return "\(kbps) kbps" }
            }
            var bytes: UInt64 = 0
            var bsz = UInt32(MemoryLayout<UInt64>.size)
            var duration: Double = 0
            var dsz = UInt32(MemoryLayout<Double>.size)
            if AudioFileGetProperty(fid, kAudioFilePropertyAudioDataByteCount, &bsz, &bytes) == noErr, bytes > 0,
               AudioFileGetProperty(fid, kAudioFilePropertyEstimatedDuration, &dsz, &duration) == noErr, duration > 0 {
                let kbps = Int((Double(bytes) * 8.0 / duration / 1000.0).rounded())
                if kbps > 0 { return "\(kbps) kbps" }
            }
        }
        if track.cueStartTime == nil, track.duration > 0,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.doubleValue, size > 0 {
            let kbps = Int((size * 8.0 / track.duration / 1000.0).rounded())
            if kbps > 0 { return "\(kbps) kbps" }
        }
        return ""
    }

    /// Downsamples an array of waveform amplitudes to the target bar count.
    private func resample(_ samples: [Float], to targetCount: Int) -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard samples.count > targetCount else { return samples }
        var result: [Float] = []
        let step = Double(samples.count) / Double(targetCount)
        for i in 0..<targetCount {
            let start = Int(Double(i) * step)
            let end = min(Int(Double(i + 1) * step), samples.count)
            let chunk = samples[start..<max(start + 1, end)]
            let maxVal = chunk.max() ?? 0.2
            result.append(max(0.1, min(1.0, maxVal)))
        }
        return result
    }
}
#endif
