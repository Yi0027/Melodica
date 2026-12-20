// Models,LiveActivityAttributes.swift
// Defines ActivityKit attributes and dynamic content state for iOS Lock Screen and Dynamic Island Live Activities.

#if os(iOS)

import Foundation
import ActivityKit

/// ActivityKit attributes and mutable state payload for Melodica's Now Playing Live Activity.
nonisolated public struct MelodicaLiveActivityAttributes: ActivityAttributes, Sendable {
    /// Dynamic state of the Live Activity containing track metadata, progress, audio badges, and artwork.
    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var isPlaying: Bool
        
        public var playbackStartDate: Date
        public var playbackDuration: Double
        public var elapsedSeconds: Double
        
        public var audioFormat: String
        public var bitrateText: String
        public var replayGainText: String
        
        public var isFavorite: Bool
        public var isCrossfadeEnabled: Bool
        public var crossfadeSeconds: Int
        public var isGaplessEnabled: Bool
        public var eqPresetName: String
        public var spatialAlgorithm: String
        
        public var waveformSamples: [Float]
        public var currentLyricsLine: String?
        public var nextLyricsLine: String?
        
        // Settings Toggles
        public var showsWaveform: Bool
        public var showsSpecs: Bool
        public var showsCrossfade: Bool
        public var showsGapless: Bool
        public var showsEQ: Bool
        public var showsSpatial: Bool
        public var showsFavorite: Bool

        // Dynamic Island Toggles
        public var islandShowsWaveform: Bool
        public var islandShowsSpecs: Bool
        public var islandShowsControls: Bool
        public var islandShowsTrailingBars: Bool
        
        // Artwork & Dynamic Styling
        public var artworkData: Data?
        public var accentHex: String

        public init(
            title: String = "",
            artist: String = "",
            album: String = "",
            isPlaying: Bool = false,
            playbackStartDate: Date = Date(),
            playbackDuration: Double = 0,
            elapsedSeconds: Double = 0,
            audioFormat: String = "",
            bitrateText: String = "",
            replayGainText: String = "",
            isFavorite: Bool = false,
            isCrossfadeEnabled: Bool = false,
            crossfadeSeconds: Int = 0,
            isGaplessEnabled: Bool = false,
            eqPresetName: String = "",
            spatialAlgorithm: String = "",
            waveformSamples: [Float] = [],
            currentLyricsLine: String? = nil,
            nextLyricsLine: String? = nil,
            showsWaveform: Bool = true,
            showsSpecs: Bool = true,
            showsCrossfade: Bool = true,
            showsGapless: Bool = true,
            showsEQ: Bool = true,
            showsSpatial: Bool = true,
            showsFavorite: Bool = true,
            islandShowsWaveform: Bool = true,
            islandShowsSpecs: Bool = true,
            islandShowsControls: Bool = true,
            islandShowsTrailingBars: Bool = true,
            artworkData: Data? = nil,
            accentHex: String = "#FF3366"
        ) {
            self.title = title
            self.artist = artist
            self.album = album
            self.isPlaying = isPlaying
            self.playbackStartDate = playbackStartDate
            self.playbackDuration = playbackDuration
            self.elapsedSeconds = elapsedSeconds
            self.audioFormat = audioFormat
            self.bitrateText = bitrateText
            self.replayGainText = replayGainText
            self.isFavorite = isFavorite
            self.isCrossfadeEnabled = isCrossfadeEnabled
            self.crossfadeSeconds = crossfadeSeconds
            self.isGaplessEnabled = isGaplessEnabled
            self.eqPresetName = eqPresetName
            self.spatialAlgorithm = spatialAlgorithm
            self.waveformSamples = waveformSamples
            self.currentLyricsLine = currentLyricsLine
            self.nextLyricsLine = nextLyricsLine
            self.showsWaveform = showsWaveform
            self.showsSpecs = showsSpecs
            self.showsCrossfade = showsCrossfade
            self.showsGapless = showsGapless
            self.showsEQ = showsEQ
            self.showsSpatial = showsSpatial
            self.showsFavorite = showsFavorite
            self.islandShowsWaveform = islandShowsWaveform
            self.islandShowsSpecs = islandShowsSpecs
            self.islandShowsControls = islandShowsControls
            self.islandShowsTrailingBars = islandShowsTrailingBars
            self.artworkData = artworkData
            self.accentHex = accentHex
        }
    }

    public var trackIdString: String

    public init(trackIdString: String = "") {
        self.trackIdString = trackIdString
    }
}

#endif
