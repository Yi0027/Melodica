// Services,MediaKeysHandler.swift
// Handles system media remote commands (MPRemoteCommandCenter) and Now Playing Info Center updates.

import Foundation
import SwiftUI
import MediaPlayer
import AVFoundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Coordinates system media key events, Bluetooth/headphone controls, and Lock Screen/Control Center Now Playing metadata.
@MainActor
final class MediaKeysHandler {
    static let shared = MediaKeysHandler()
    
    private weak var playerVM: PlayerViewModel?
    private var tracksProvider: (() -> [Track])?
    private var isObserverRegistered = false
    private var artworkObserver: NSObjectProtocol?
    private var currentTrackID: UUID?
    private var cachedNowPlayingInfo: [String: Any] = [:]
    private var cachedArtwork: MPMediaItemArtwork?
    private var cachedArtworkTrackID: UUID?
    private var artworkRequestGeneration: UInt64 = 0
    
    /// Registers remote command handlers and starts syncing playback state with the system.
    func startMonitoring(
        playerVM: PlayerViewModel,
        tracks: @escaping () -> [Track],
        playTrack: @escaping (Track, @escaping () -> Void) -> Void,
        stopPlayer: @escaping () -> Void
    ) {
        self.playerVM = playerVM
        self.tracksProvider = tracks
        
        setupRemoteCommands()
        registerObservers()
    }
    
    private func registerObservers() {
        guard !isObserverRegistered else { return }
        isObserverRegistered = true
        
        artworkObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("UserArtworkDidChange"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, let playerVM = self.playerVM, let track = playerVM.currentTrack else { return }
                self.updateTrackInfo(track: track, isPlaying: playerVM.isPlaying, currentTime: playerVM.currentTime)
            }
        }
    }
    
    // MARK: - Headphones / Bluetooth / Touch Bar / System Menu Bar Controls
    
    /// Configures `MPRemoteCommandCenter` targets for play, pause, skip, seek, and favorite actions.
    private func setupRemoteCommands() {
        #if os(iOS)
        UIApplication.shared.beginReceivingRemoteControlEvents()
        #endif

        let center = MPRemoteCommandCenter.shared()
                
        // Clear previous commands
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.stopCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)
        center.likeCommand.removeTarget(nil)
        
        // Play
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.playerVM?.playFromRemote()
            }
            return .success
        }
        
        // Pause
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.playerVM?.pauseFromRemote()
            }
            return .success
        }
        
        // Toggle Play/Pause
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.handleTogglePlayPause()
            }
            return .success
        }

        // Like / Favorite
        center.likeCommand.isEnabled = true
        center.likeCommand.localizedTitle = "Favorite"
        center.likeCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                guard let playerVM = self.playerVM, let track = playerVM.currentTrack else { return }
                playerVM.toggleFavorite(track)
                center.likeCommand.isActive = playerVM.isFavorite(track)
            }
            return .success
        }
        
        // Stop
        center.stopCommand.isEnabled = true
        center.stopCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.playerVM?.stop()
            }
            return .success
        }
        
        // Next Track
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.handleNext()
            }
            return .success
        }
        
        // Previous Track
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            guard let self = self else { return .commandFailed }
            self.executeOnMain {
                self.handlePrevious()
            }
            return .success
        }
        
        // Change Playback Position
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent,
                  let self = self else {
                return .commandFailed
            }
            self.executeOnMain {
                guard let playerVM = self.playerVM, playerVM.duration > 0 else {
                    return
                }
                let fraction = event.positionTime / playerVM.duration
                playerVM.seek(to: fraction)
            }
            return .success
        }
        
        if let playerVM = playerVM {
            updateTrackInfo(track: playerVM.currentTrack, isPlaying: playerVM.isPlaying, currentTime: playerVM.currentTime)
        }
    }
    
    private func handleTogglePlayPause() {
        guard let playerVM = playerVM else { return }
        playerVM.togglePlayPause()
    }
    
    private func handleNext() {
        guard let playerVM = playerVM else { return }
        playerVM.skipToNextTrack()
    }

    private func handlePrevious() {
        guard let playerVM = playerVM else { return }
        playerVM.playPreviousTrack()
    }
    
    /// Safely executes a block on the `@MainActor` without risking a `DispatchQueue.main.sync` deadlock.
    nonisolated private func executeOnMain(_ block: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                block()
            }
        } else {
            Task { @MainActor in
                block()
            }
        }
    }

    // MARK: - Now Playing Info Synchronization
    
    /// Updates playback rate and elapsed time in `MPNowPlayingInfoCenter`.
    func updatePlaybackState(isPlaying: Bool, currentTime: TimeInterval) {
        applyPlaybackState(isPlaying: isPlaying, currentTime: currentTime)
    }

    private func applyPlaybackState(isPlaying: Bool, currentTime: TimeInterval) {
        guard let currentTrack = self.playerVM?.currentTrack else {
            self.clear()
            return
        }
        
        if currentTrackID != currentTrack.id {
            currentTrackID = currentTrack.id
            cachedArtwork = nil
            cachedArtworkTrackID = nil
            cachedNowPlayingInfo.removeAll()
        }

        var info = cachedNowPlayingInfo
        if info[MPMediaItemPropertyTitle] == nil {
            info[MPMediaItemPropertyTitle] = currentTrack.title
            info[MPMediaItemPropertyArtist] = currentTrack.artist
            info[MPMediaItemPropertyAlbumTitle] = currentTrack.album
            info[MPMediaItemPropertyPlaybackDuration] = currentTrack.duration
        }
        if info[MPMediaItemPropertyArtwork] == nil,
           cachedArtworkTrackID == currentTrack.id,
           let artwork = cachedArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0

        cachedNowPlayingInfo = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true

        if cachedArtworkTrackID != currentTrack.id {
            updateTrackInfo(track: currentTrack, isPlaying: isPlaying, currentTime: currentTime)
        }
    }
    
    /// Updates full track metadata and artwork in `MPNowPlayingInfoCenter`.
    func updateTrackInfo(track: Track?, isPlaying: Bool, currentTime: TimeInterval) {
        guard let currentTrack = track else {
            clear()
            return
        }

        artworkRequestGeneration &+= 1
        let requestGen = artworkRequestGeneration

        if currentTrackID != currentTrack.id {
            currentTrackID = currentTrack.id
            cachedArtwork = nil
            cachedArtworkTrackID = nil
        }
        
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = currentTrack.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = currentTrack.artist
        nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = currentTrack.album
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = currentTrack.duration
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        let center = MPRemoteCommandCenter.shared()
        center.likeCommand.isActive = playerVM?.isFavorite(currentTrack) ?? false
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        
        // 1. Reuse already built artwork for this track if present, or load fast synchronously
        if cachedArtworkTrackID == currentTrack.id, let cachedArt = cachedArtwork {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = cachedArt
            cachedNowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        } else if let fastImage = getFastArtworkImage(for: currentTrack) {
            let artwork = Self.makeMediaItemArtwork(from: fastImage)
            cachedArtwork = artwork
            cachedArtworkTrackID = currentTrack.id
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
            cachedNowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        } else {
            // Apply text metadata immediately
            cachedNowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
            MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
            
            // Asynchronously resolve and attach artwork (embedded tags, async download/read)
            let trackId = currentTrack.id
            Task { [weak self] in
                guard let image = await self?.resolveArtworkImage(for: currentTrack) else { return }
                guard let self = self,
                      self.artworkRequestGeneration == requestGen,
                      let playingTrack = self.playerVM?.currentTrack,
                      playingTrack.id == trackId else { return }
                
                let artwork = Self.makeMediaItemArtwork(from: image)
                self.cachedArtwork = artwork
                self.cachedArtworkTrackID = trackId

                var updated = self.cachedNowPlayingInfo
                if updated[MPMediaItemPropertyTitle] == nil {
                    updated[MPMediaItemPropertyTitle] = playingTrack.title
                    updated[MPMediaItemPropertyArtist] = playingTrack.artist
                    updated[MPMediaItemPropertyAlbumTitle] = playingTrack.album
                    updated[MPMediaItemPropertyPlaybackDuration] = playingTrack.duration
                    updated[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
                }
                updated[MPMediaItemPropertyArtwork] = artwork
                let currentIsPlaying = self.playerVM?.isPlaying ?? false
                updated[MPNowPlayingInfoPropertyElapsedPlaybackTime] = self.playerVM?.currentTime ?? currentTime
                updated[MPNowPlayingInfoPropertyPlaybackRate] = currentIsPlaying ? 1.0 : 0.0
                self.cachedNowPlayingInfo = updated
                MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                MPNowPlayingInfoCenter.default().playbackState = currentIsPlaying ? .playing : .paused
            }
        }
    }
    
    // MARK: - Artwork Resolution

    /// Re-anchors sandboxed iOS `/ArtworkCache/` or `/Documents/` file paths when the container UUID changes.
    private func resolveValidURL(_ url: URL) -> URL {
        var candidate = url
        if candidate.fragment != nil {
            var components = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            if let stripped = components?.url {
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
    
    /// Attempts to synchronously load cached or folder artwork for immediate Now Playing display.
    private func getFastArtworkImage(for track: Track) -> PlatformImage? {
        // 1. Pre-rendered high-res thumbnail from cache directory
        if let thumbURL = track.thumbURL(size: "400") {
            let resolvedThumb = resolveValidURL(thumbURL)
            if FileManager.default.fileExists(atPath: resolvedThumb.path),
               let img = PlatformImage.from(contentsOf: resolvedThumb) {
                return img
            }
        }
        
        // 2. Extracted albumArtURL (in memory cache or local file)
        if let artURL = track.albumArtURL {
            let resolvedArt = resolveValidURL(artURL)
            if let cached = ImageCache.shared.cachedImage(for: resolvedArt, maxPixelSize: 512) {
                return cached
            }
            if FileManager.default.fileExists(atPath: resolvedArt.path),
               let img = PlatformImage.from(contentsOf: resolvedArt) {
                return img
            }
        }
        
        // 3. Folder image in audio file directory
        let folder = resolveValidURL(track.url).deletingLastPathComponent()
        let coverNames = [
            "cover.jpg", "cover.png", "cover.jpeg",
            "folder.jpg", "folder.png", "folder.jpeg",
            "front.jpg", "front.png", "front.jpeg",
            "artwork.jpg", "artwork.png", "artwork.jpeg",
            "AlbumArtSmall.jpg", "Folder.jpg"
        ]
        for name in coverNames {
            let coverURL = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: coverURL.path),
               let img = PlatformImage.from(contentsOf: coverURL) {
                return img
            }
        }
        
        // 4. Custom user artwork
        if let userArt = UserArtworkManager.load(for: .artist(track.artist)) {
            return userArt
        }
        
        return nil
    }
    
    /// Asynchronously resolves or extracts embedded track artwork.
    private func resolveArtworkImage(for track: Track) async -> PlatformImage? {
        if let fast = getFastArtworkImage(for: track) {
            return fast
        }
        
        // Downsample albumArtURL if available
        if let artURL = track.albumArtURL {
            let resolved = resolveValidURL(artURL)
            if let loaded = await ImageCache.shared.loadImage(for: resolved, maxPixelSize: 512) {
                return loaded
            }
        }
        
        // Extract embedded artwork on the fly
        if let extractedURL = await MetadataReader.enrichArtwork(for: track) {
            let resolved = resolveValidURL(extractedURL)
            if let img = PlatformImage.from(contentsOf: resolved) {
                return img
            }
        }

        // Direct AVAsset fallback if artwork cache write failed or path was re-anchored
        let realTrackURL = MediaFormatDetector.realFileURL(from: track.url)
        let resolvedTrackURL = resolveValidURL(realTrackURL)
        if FileManager.default.fileExists(atPath: resolvedTrackURL.path) {
            let needsSecurity = SecurityScopeManager.shared.startAccessing(resolvedTrackURL)
            defer { if needsSecurity { SecurityScopeManager.shared.stopAccessing(resolvedTrackURL) } }

            let readableURL = MediaFormatDetector.preferredReadableURL(for: resolvedTrackURL)
            let asset = AVURLAsset(url: readableURL)
            if let metadata = try? await asset.load(.metadata) {
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue),
                       let img = PlatformImage(data: data) {
                        return img
                    }
                }
            }
        }
        
        return nil
    }
    
    /// Wraps a platform image in `MPMediaItemArtwork` for the system Now Playing center.
    private nonisolated static func makeMediaItemArtwork(from image: PlatformImage) -> MPMediaItemArtwork {
        #if os(macOS)
        let repWidth = image.representations.first?.pixelsWide ?? 0
        let repHeight = image.representations.first?.pixelsHigh ?? 0
        let width = repWidth > 0 ? CGFloat(repWidth) : max(image.size.width, 512)
        let height = repHeight > 0 ? CGFloat(repHeight) : max(image.size.height, 512)
        let boundsSize = CGSize(width: max(width, 1), height: max(height, 1))
        return MPMediaItemArtwork(boundsSize: boundsSize) { (_: CGSize) -> NSImage in
            return image
        }
        #elseif os(iOS)
        let srcSize = image.size
        let maxSide: CGFloat = 600
        let normalizedSize: CGSize
        if srcSize.width > 0 && srcSize.height > 0 {
            let scaleRatio = min(1.0, maxSide / max(srcSize.width, srcSize.height))
            normalizedSize = CGSize(
                width: max(1, (srcSize.width * scaleRatio).rounded()),
                height: max(1, (srcSize.height * scaleRatio).rounded())
            )
        } else {
            normalizedSize = CGSize(width: 512, height: 512)
        }

        let normFormat = UIGraphicsImageRendererFormat()
        normFormat.scale = 1.0
        normFormat.opaque = true
        let normalizedImage = UIGraphicsImageRenderer(size: normalizedSize, format: normFormat).image { _ in
            image.draw(in: CGRect(origin: .zero, size: normalizedSize))
        }

        return MPMediaItemArtwork(boundsSize: normalizedSize) { (requestedSize: CGSize) -> UIImage in
            guard requestedSize.width > 0 && requestedSize.height > 0 else {
                return normalizedImage
            }
            let targetSize = CGSize(
                width: max(1, requestedSize.width.rounded()),
                height: max(1, requestedSize.height.rounded())
            )
            if abs(normalizedImage.size.width - targetSize.width) > 4 ||
               abs(normalizedImage.size.height - targetSize.height) > 4 {
                let reqFormat = UIGraphicsImageRendererFormat()
                reqFormat.scale = 1.0
                reqFormat.opaque = true
                let renderer = UIGraphicsImageRenderer(size: targetSize, format: reqFormat)
                return renderer.image { _ in
                    normalizedImage.draw(in: CGRect(origin: .zero, size: targetSize))
                }
            }
            return normalizedImage
        }
        #endif
    }
    
    /// Updates only the elapsed playback time in `MPNowPlayingInfoCenter`.
    func updateElapsedPlaybackTime(_ time: TimeInterval) {
        guard let currentTrack = self.playerVM?.currentTrack else { return }
        let currentIsPlaying = self.playerVM?.isPlaying ?? false
        if currentTrackID != currentTrack.id || cachedNowPlayingInfo.isEmpty {
            updateTrackInfo(track: currentTrack, isPlaying: currentIsPlaying, currentTime: time)
            return
        }
        cachedNowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        cachedNowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = currentIsPlaying ? 1.0 : 0.0
        if cachedNowPlayingInfo[MPMediaItemPropertyArtwork] == nil,
           cachedArtworkTrackID == currentTrack.id,
           let artwork = cachedArtwork {
            cachedNowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = cachedNowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = currentIsPlaying ? .playing : .paused
    }
    
    /// Clears Now Playing info and marks playback as stopped.
    func clear() {
        artworkRequestGeneration &+= 1
        currentTrackID = nil
        cachedNowPlayingInfo.removeAll()
        cachedArtwork = nil
        cachedArtworkTrackID = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
    
    /// Unregisters all remote command targets and notifications.
    func stopMonitoring() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.stopCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)
        center.likeCommand.removeTarget(nil)
        
        clear()
        
        if let token = artworkObserver {
            NotificationCenter.default.removeObserver(token)
            artworkObserver = nil
            isObserverRegistered = false
        }
        
        playerVM = nil
        tracksProvider = nil
    }
}
