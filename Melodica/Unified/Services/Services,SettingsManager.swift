// Services,SettingsManager.swift
// Central application settings manager persisting theme, audio, visualization, LRC lyrics, and Live Activity preferences.

import SwiftUI
import Combine
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Stores RGBA color components for custom application themes.
struct ThemeColors: Codable {
    var darkBgR: Double = 0.07
    var darkBgG: Double = 0.07
    var darkBgB: Double = 0.10
    var darkBgAlpha: Double = 1.0
    
    var darkSurfaceR: Double = 0.12
    var darkSurfaceG: Double = 0.12
    var darkSurfaceB: Double = 0.16
    var darkSurfaceAlpha: Double = 1.0
    
    var accentR: Double = 0.95
    var accentG: Double = 0.30
    var accentB: Double = 0.55
    var accentAlpha: Double = 1.0
    
    var textMainR: Double = 1.0
    var textMainG: Double = 1.0
    var textMainB: Double = 1.0
    var textMainAlpha: Double = 1.0
    
    var textMutedR: Double = 1.0
    var textMutedG: Double = 1.0
    var textMutedB: Double = 1.0
    var textMutedAlpha: Double = 0.55
    
    var lyricActiveR: Double = 1.0
    var lyricActiveG: Double = 0.85
    var lyricActiveB: Double = 0.10
    var lyricActiveAlpha: Double = 1.0
    
    var playerControlsR: Double = 1.0
    var playerControlsG: Double = 1.0
    var playerControlsB: Double = 1.0
    var playerControlsAlpha: Double = 1.0
}

/// Visual presets for Liquid Glass surfaces on macOS 26+.
nonisolated enum LiquidGlassSurfacePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "original"
    case clear = "clear"
    case clearTint = "clear_tint"
    case regularTint = "regular_tint"
    case clearBackdrop = "clear_backdrop"
    case custom = "custom"

    var id: String { rawValue }

    var localizedKey: String {
        switch self {
        case .original: return "lg_preset_original"
        case .clear: return "lg_preset_clear"
        case .clearTint: return "lg_preset_clear_tint"
        case .regularTint: return "lg_preset_regular_tint"
        case .clearBackdrop: return "lg_preset_clear_backdrop"
        case .custom: return "lg_preset_custom"
        }
    }
}

/// Configurable Liquid Glass UI surface categories on macOS.
nonisolated enum LiquidGlassElement: String, CaseIterable, Identifiable, Sendable {
    case sidebar = "sidebar"
    case playerBar = "player_bar"
    case searchBar = "search_bar"
    case detailHeader = "detail_header"
    case cards = "cards"
    case controls = "controls"

    var id: String { rawValue }

    var localizedKey: String {
        switch self {
        case .sidebar: return "lg_element_sidebar"
        case .playerBar: return "lg_element_player_bar"
        case .searchBar: return "lg_element_search_bar"
        case .detailHeader: return "lg_element_detail_header"
        case .cards: return "lg_element_cards"
        case .controls: return "lg_element_controls"
        }
    }

    var icon: String {
        switch self {
        case .sidebar: return "sidebar.left"
        case .playerBar: return "play.rectangle"
        case .searchBar: return "magnifyingglass"
        case .detailHeader: return "rectangle.topthird.inset.filled"
        case .cards: return "rectangle.stack"
        case .controls: return "capsule"
        }
    }
}

/// Per-element Liquid Glass surface preset configuration persisted in `settings.json`.
nonisolated struct LiquidGlassSurfaceStyles: Codable, Equatable, Sendable {
    var sidebar: LiquidGlassSurfacePreset = .clearBackdrop
    var playerBar: LiquidGlassSurfacePreset = .original
    var searchBar: LiquidGlassSurfacePreset = .original
    var detailHeader: LiquidGlassSurfacePreset = .original
    var cards: LiquidGlassSurfacePreset = .original
    var controls: LiquidGlassSurfacePreset = .original

    init(
        sidebar: LiquidGlassSurfacePreset = .clearBackdrop,
        playerBar: LiquidGlassSurfacePreset = .original,
        searchBar: LiquidGlassSurfacePreset = .original,
        detailHeader: LiquidGlassSurfacePreset = .original,
        cards: LiquidGlassSurfacePreset = .original,
        controls: LiquidGlassSurfacePreset = .original
    ) {
        self.sidebar = sidebar
        self.playerBar = playerBar
        self.searchBar = searchBar
        self.detailHeader = detailHeader
        self.cards = cards
        self.controls = controls
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sidebar = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .sidebar) ?? .clearBackdrop
        playerBar = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .playerBar) ?? .original
        searchBar = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .searchBar) ?? .original
        detailHeader = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .detailHeader) ?? .original
        cards = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .cards) ?? .original
        controls = try container.decodeIfPresent(LiquidGlassSurfacePreset.self, forKey: .controls) ?? .original
    }

    subscript(element: LiquidGlassElement) -> LiquidGlassSurfacePreset {
        get {
            switch element {
            case .sidebar: return sidebar
            case .playerBar: return playerBar
            case .searchBar: return searchBar
            case .detailHeader: return detailHeader
            case .cards: return cards
            case .controls: return controls
            }
        }
        set {
            switch element {
            case .sidebar: sidebar = newValue
            case .playerBar: playerBar = newValue
            case .searchBar: searchBar = newValue
            case .detailHeader: detailHeader = newValue
            case .cards: cards = newValue
            case .controls: controls = newValue
            }
        }
    }

    mutating func applyToAll(_ preset: LiquidGlassSurfacePreset) {
        sidebar = preset
        playerBar = preset
        searchBar = preset
        detailHeader = preset
        cards = preset
        controls = preset
    }
}

/// Animation behavior mode across Liquid Glass and mobile interfaces.
nonisolated enum AnimationStyleMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "standard"
    case immersive = "immersive"

    var id: String { rawValue }

    var localizedKey: String {
        switch self {
        case .standard: return "animation_style_standard"
        case .immersive: return "animation_style_immersive"
        }
    }
}

/// Codable payload of all persisted user preferences in `settings.json`.
struct SettingsData: Codable {
    var theme: ThemeColors = ThemeColors()
    var activeTheme: String = "default"
    var language: String = SettingsManager.detectSystemLanguage()
    var progressUpdateInterval: Double = 100
    var gaplessEnabled: Bool = false
    var gaplessThreshold: Double = -24
    var crossfadeEnabled: Bool = false
    var crossfadeDuration: Double = 5
    var silenceSkipEnabled: Bool = false
    var silenceSkipThreshold: Double = -50
    var albumGridSize: Double = 150
    var rgMode: String = "off"
    var autoVolumeLevelingEnabled: Bool? = true
    var hapticsEnabled: Bool? = true
    var hapticIntensity: Double? = 1.0
    var thumbnailCreationSpeed: Double = 0.05
    var circularSensitivity: Double = 20.0
    var circularFrequencyRange: String = "sub_bass"
    var spectrumMultiplier: Double = 10.0
    var spectrumProcessingEnabled: Bool = true
    var spectrumSmoothDecayEnabled: Bool? = true
    var spectrumFPSLimit: Int? = 60
    
    var waveformCacheMode: String = "off"
    var lrcEnabledTags: [String: Bool] = [
        "orig": true, "trans": true, "en": true, "ru": true, "inst": true
    ]
    var lrcShowMetadata: Bool = false
    var lrcMetadataPosition: String = "after" // "before" or "after"
    var lrcMetadataColor: String = "#AAAAAA"
    var lrcMetadataFields: [String: Bool] = [
        "title": true, "artist": true, "album": true, "author": false, "length": false
    ]
    var lrcOrigOverride: Bool = true
    var lrcTagColors: [String: String] = [
        // Core
        "orig": "#FFFFFF",        // Original - white
        "trans": "#FFB8A8",       // Translation - warm peach
        
        // Languages
        "ja": "#FFFFFF",          // Japanese - white
        "en": "#CCCCCC",          // English - light gray
        "ko": "#CCCCCC",          // Korean
        "zh": "#CCCCCC",          // Chinese
        "ru": "#CCCCCC",          // Russian
        "uk": "#CCCCCC",          // Ukrainian
        "fr": "#CCCCCC",          // French
        "de": "#CCCCCC",          // German
        "es": "#CCCCCC",          // Spanish
        "it": "#CCCCCC",          // Italian
        "pt": "#CCCCCC",          // Portuguese
        
        // Pronunciation (all identical color - soft bluish gray)
        "ja-rom": "#A8C8E8",      // Romaji
        "ja-furi": "#A8C8E8",     // Furigana
        "ja-hira": "#A8C8E8",     // Hiragana
        "ko-rom": "#A8C8E8",      // Romaja
        "zh-pinyin": "#A8C8E8",   // Pinyin
        "zh-bpmf": "#A8C8E8",     // Bopomofo
        "ru-lat": "#A8C8E8",      // Cyrillic-Latin
        
        // Special
        "inst": "#B8B8D0",        // Instrumental - soft violet-gray
        "bg": "#C8C0A0",          // Background - warm beige
        "rap": "#FFB888",         // Rap - orange
        "chord": "#98D898",       // Chords - green
        "note": "#D0C0E8",        // Notes - lavender
        "lit": "#FFE0A0"          // Literal translation - light yellow
    ]
      var lrcMode: String = "auto"
      var lrcTagOpacity: Double = 100
      var lrcInstColor: String = "#888888"
      var lrcInstOpacity: Double = 100
      var lrcNoteIconColor: String = "#AAAAAA"
      var lrcNoteIconOpacity: Double = 100
      var lrcNoteTextColor: String = "#CCCCCC"
      var lrcNoteBgColor: String = "#1E1E2E"
      var lrcNoteBgOpacity: Double = 90
      var lrcActiveColor: String = "#FFD91A"
      var lrcActiveOpacity: Double = 100
      var lrcInactiveColor: String = "#888888"
      var lrcInactiveOpacity: Double = 100
      var lrcChordsColor: String = "#88CC88"
      var lrcChordsOpacity: Double = 100
      var lrcDimInactive: Bool = true
      var lrcUnlimitedFields: Bool = false
      var visualizationMode: String = "off"
      var trackStatisticsEnabled: Bool = false
      var lrcWordHighlight: Bool = false
      var lrcAutoTranslate: Bool? = false
      var lrcTranslateStandardLRC: Bool? = true
      var spatialAudioEnabled: Bool = false
#if os(iOS)
      var spatialAlgorithm: String = "hrtfHQ"
#else
      var spatialAlgorithm: String = "hrtf"
#endif
      var spatialPan: Float? = 0.0
      var spatialDistance: Float? = 1.0
      var spatialElevation: Float? = 0.0
      var spatialRoomPreset: String? = "off"
      var spatialReverbBlend: Float? = 0.0
      var spatialObstruction: Float? = 0.0
      var spatialOcclusion: Float? = 0.0
      var spatialRolloff: Float? = 0.0
      var spatialStereoSpeakers: Bool? = true
      var spatialSpeakerSpread: Float? = 2.0
      var lastReverbPreset: String? = "mediumRoom"
      var liveActivityEnabled: Bool? = true
      var liveActivityShowsWaveform: Bool? = true
      var liveActivityShowsRealWaveform: Bool? = true
      var liveActivityShowsSpecs: Bool? = true
      var liveActivityShowsLyrics: Bool? = false
      var liveActivityShowsCrossfade: Bool? = false
      var liveActivityShowsGapless: Bool? = false
      var liveActivityShowsEQ: Bool? = false
      var liveActivityShowsSpatial: Bool? = false
      var liveActivityShowsFavorite: Bool? = true
      var dynamicIslandShowsWaveform: Bool? = true
      var dynamicIslandShowsSpecs: Bool? = true
      var dynamicIslandShowsControls: Bool? = true
      var dynamicIslandShowsTrailingBars: Bool? = true
      var developerModeEnabled: Bool? = false
      var selectedAudioDeviceUID: String? = nil
      var autoSampleRateEnabled: Bool? = false
      var hogModeEnabled: Bool? = false
      var directModeEnabled: Bool? = false
      var liquidGlassStyles: LiquidGlassSurfaceStyles? = nil
      var animationStyle: AnimationStyleMode? = nil
  }

/// Observable singleton publishing user settings and persisting modifications to disk.
class SettingsManager: ObservableObject {
    static let shared = SettingsManager()
    
    // MARK: - Supported Languages & Detection
    static let supportedLanguages: [String] = ["en", "ru", "de", "fr", "it", "ja", "zh-Hans"]
    
    static func detectSystemLanguage(preferences: [String] = Locale.preferredLanguages) -> String {
        let matched = Bundle.preferredLocalizations(from: supportedLanguages, forPreferences: preferences)
        if let best = matched.first, supportedLanguages.contains(best) {
            return best
        }
        for pref in preferences {
            let lower = pref.lowercased()
            if lower.hasPrefix("zh-hans") || lower.hasPrefix("zh-cn") {
                return "zh-Hans"
            }
            let code = String(lower.prefix(2))
            if let direct = supportedLanguages.first(where: { $0.lowercased() == code }) {
                return direct
            }
        }
        return "en"
    }
    
    @Published var theme = ThemeColors()
    @Published var activeTheme: String = "default"
    @Published var liquidGlassStyles = LiquidGlassSurfaceStyles()
    @Published var animationStyle: AnimationStyleMode = .immersive

    var isImmersiveAnimationsEnabled: Bool {
        animationStyle == .immersive
    }
    @Published var language: String = SettingsManager.detectSystemLanguage()
    @Published var progressUpdateInterval: Double = 100
    @Published var gaplessEnabled: Bool = false
    @Published var gaplessThreshold: Double = -24
    @Published var crossfadeEnabled: Bool = false
    @Published var crossfadeDuration: Double = 5
    @Published var silenceSkipEnabled: Bool = false
    @Published var silenceSkipThreshold: Double = -50
    @Published var albumGridSize: Double = 150
    @Published var rgMode: String = "off"
    @Published var autoVolumeLevelingEnabled: Bool = true
    @Published var thumbnailCreationSpeed: Double = 0.05
    @Published var circularSensitivity: Double = 20.0
    @Published var circularFrequencyRange: String = "sub_bass"
    @Published var spectrumMultiplier: Double = 10.0
    @Published var spectrumProcessingEnabled: Bool = true
    @Published var spectrumSmoothDecayEnabled: Bool = true
    @Published var spectrumFPSLimit: Int = 60
    @Published var waveformCacheMode: String = "off"
    @Published var lrcEnabledTags: [String: Bool] = [
        "orig": true, "trans": true, "ja": true, "en": true,
        "ja-rom": false, "ko-rom": false, "zh-pinyin": false,
        "inst": true, "bg": false, "rap": false, "chord": false, "note": false
    ]
    @Published var lrcTagColors: [String: String] = [
        "orig": "#FFFFFF", "trans": "#888888", "ja": "#FFFFFF", "en": "#CCCCCC",
        "ja-rom": "#88AACC", "ko-rom": "#88AACC",
        "inst": "#888888", "bg": "#AAAAAA", "rap": "#FFAA55", "chord": "#88CC88"
    ]
    @Published var lrcMode: String = "auto"
    @Published var lrcTagOpacity: Double = 100
    @Published var lrcInstColor: String = "#888888"
    @Published var lrcInstOpacity: Double = 100
    @Published var lrcNoteIconColor: String = "#AAAAAA"
    @Published var lrcNoteIconOpacity: Double = 100
    @Published var lrcNoteTextColor: String = "#CCCCCC"
    @Published var lrcNoteBgColor: String = "#1E1E2E"
    @Published var lrcNoteBgOpacity: Double = 90
    @Published var lrcActiveColor: String = "#FFD91A"
    @Published var lrcActiveOpacity: Double = 100
    @Published var lrcInactiveColor: String = "#888888"
    @Published var lrcInactiveOpacity: Double = 100
    @Published var lrcChordsColor: String = "#88CC88"
    @Published var lrcChordsOpacity: Double = 100
    @Published var lrcDimInactive: Bool = true
    @Published var lrcUnlimitedFields: Bool = false
    @Published var lrcShowMetadata: Bool = false
    @Published var lrcMetadataPosition: String = "after"
    @Published var lrcMetadataColor: String = "#AAAAAA"
    @Published var lrcMetadataFields: [String: Bool] = [
        "title": true, "artist": true, "album": true, "author": false, "length": false
    ]
    @Published var lrcOrigOverride: Bool = true
    enum RGMode: String, CaseIterable {
        case off = "off"
        case track = "track"
        case album = "album"
    }
    @Published var visualizationMode: String = "off"
    @Published var trackStatisticsEnabled: Bool = false
    @Published var lrcWordHighlight: Bool = false
    @Published var lrcAutoTranslate: Bool = false
    @Published var lrcTranslateStandardLRC: Bool = true
    @Published var spatialAudioEnabled: Bool = false
#if os(iOS)
    @Published var spatialAlgorithm: String = "hrtfHQ"
#else
    @Published var spatialAlgorithm: String = "hrtf"
#endif
    @Published var spatialPan: Float = 0.0
    @Published var spatialDistance: Float = 1.0
    @Published var spatialElevation: Float = 0.0
    @Published var spatialRoomPreset: String = "off"
    @Published var spatialReverbBlend: Float = 0.0
    @Published var spatialObstruction: Float = 0.0
    @Published var spatialOcclusion: Float = 0.0
    @Published var spatialRolloff: Float = 0.0
    @Published var spatialStereoSpeakers: Bool = true
    @Published var spatialSpeakerSpread: Float = 2.0
    @Published var lastReverbPreset: String = "mediumRoom"
    @Published var hapticsEnabled: Bool = true
    @Published var hapticIntensity: Double = 1.0
    @Published var liveActivityEnabled: Bool = true
    @Published var liveActivityShowsWaveform: Bool = true
    @Published var liveActivityShowsRealWaveform: Bool = true
    @Published var liveActivityShowsSpecs: Bool = true
    @Published var liveActivityShowsLyrics: Bool = false
    @Published var liveActivityShowsCrossfade: Bool = false
    @Published var liveActivityShowsGapless: Bool = false
    @Published var liveActivityShowsEQ: Bool = false
    @Published var liveActivityShowsSpatial: Bool = false
    @Published var liveActivityShowsFavorite: Bool = true
    @Published var dynamicIslandShowsWaveform: Bool = true
    @Published var dynamicIslandShowsSpecs: Bool = true
    @Published var dynamicIslandShowsControls: Bool = true
    @Published var dynamicIslandShowsTrailingBars: Bool = true
    @Published var developerModeEnabled: Bool = false
    @Published var selectedAudioDeviceUID: String? = nil
    @Published var autoSampleRateEnabled: Bool = false
    @Published var hogModeEnabled: Bool = false
    @Published var directModeEnabled: Bool = false
    
    private var settingsURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("settings.json")
    }
    
    init() {
        load()
    }
    
    private func load() {
        let firstLaunch = !FileManager.default.fileExists(atPath: settingsURL.path)
        
        guard !firstLaunch,
              let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(SettingsData.self, from: data) else {
            // First launch — automatically select language based on system preferences
            if firstLaunch {
                let initialLanguage = SettingsManager.detectSystemLanguage()
                language = initialLanguage
                #if os(iOS)
                Bundle.setAppLanguage(initialLanguage)
                #endif
                UserDefaults.standard.set([initialLanguage], forKey: "AppleLanguages")
                UserDefaults.standard.synchronize()
                save()
            }
            return
        }
        
        theme = decoded.theme
        activeTheme = decoded.activeTheme
        language = decoded.language
        if !SettingsManager.supportedLanguages.contains(decoded.language) {
            language = SettingsManager.detectSystemLanguage()
        }
        #if os(iOS)
        Bundle.setAppLanguage(language)
        #endif
        progressUpdateInterval = decoded.progressUpdateInterval
        gaplessEnabled = decoded.gaplessEnabled
        gaplessThreshold = decoded.gaplessThreshold
        crossfadeEnabled = decoded.crossfadeEnabled
        crossfadeDuration = decoded.crossfadeDuration
        silenceSkipEnabled = decoded.silenceSkipEnabled
        silenceSkipThreshold = decoded.silenceSkipThreshold
        albumGridSize = decoded.albumGridSize
        rgMode = decoded.rgMode
        autoVolumeLevelingEnabled = decoded.autoVolumeLevelingEnabled ?? true
        hapticsEnabled = decoded.hapticsEnabled ?? true
        hapticIntensity = decoded.hapticIntensity ?? 1.0
        thumbnailCreationSpeed = decoded.thumbnailCreationSpeed
        circularSensitivity = decoded.circularSensitivity
        circularFrequencyRange = decoded.circularFrequencyRange
        spectrumMultiplier = decoded.spectrumMultiplier
        spectrumProcessingEnabled = decoded.spectrumProcessingEnabled
        spectrumSmoothDecayEnabled = decoded.spectrumSmoothDecayEnabled ?? true
        spectrumFPSLimit = decoded.spectrumFPSLimit ?? 60
        waveformCacheMode = decoded.waveformCacheMode
        lrcEnabledTags = decoded.lrcEnabledTags
        lrcTagColors = decoded.lrcTagColors
        lrcMode = decoded.lrcMode
        lrcTagOpacity = decoded.lrcTagOpacity
        lrcInstColor = decoded.lrcInstColor
        lrcInstOpacity = decoded.lrcInstOpacity
        lrcNoteIconColor = decoded.lrcNoteIconColor
        lrcNoteIconOpacity = decoded.lrcNoteIconOpacity
        lrcNoteTextColor = decoded.lrcNoteTextColor
        lrcNoteBgColor = decoded.lrcNoteBgColor
        lrcNoteBgOpacity = decoded.lrcNoteBgOpacity
        lrcActiveColor = decoded.lrcActiveColor
        lrcActiveOpacity = decoded.lrcActiveOpacity
        lrcInactiveColor = decoded.lrcInactiveColor
        lrcInactiveOpacity = decoded.lrcInactiveOpacity
        lrcChordsColor = decoded.lrcChordsColor
        lrcChordsOpacity = decoded.lrcChordsOpacity
        lrcDimInactive = decoded.lrcDimInactive
        lrcShowMetadata = decoded.lrcShowMetadata
        lrcMetadataPosition = decoded.lrcMetadataPosition
        lrcMetadataColor = decoded.lrcMetadataColor
        lrcMetadataFields = decoded.lrcMetadataFields
        lrcOrigOverride = decoded.lrcOrigOverride
        lrcUnlimitedFields = decoded.lrcUnlimitedFields
        if !lrcUnlimitedFields {
            let infoTags = ["orig"] + LyricsParser.languageTags.map { $0 } + LyricsParser.pronunciationTags.map { $0 } + ["trans", "lit", "bg", "rap", "chord"]
            var count = 0
            for tag in infoTags {
                if lrcEnabledTags[tag] == true {
                    count += 1
                    if count > 5 {
                        lrcEnabledTags[tag] = false
                    }
                }
            }
        }
        visualizationMode = decoded.visualizationMode
        trackStatisticsEnabled = decoded.trackStatisticsEnabled
        lrcWordHighlight = decoded.lrcWordHighlight
        lrcAutoTranslate = decoded.lrcAutoTranslate ?? false
        lrcTranslateStandardLRC = decoded.lrcTranslateStandardLRC ?? true
        spatialAudioEnabled = decoded.spatialAudioEnabled
        spatialAlgorithm = decoded.spatialAlgorithm
        #if os(iOS)
        if spatialAlgorithm == "hrtf" { spatialAlgorithm = "hrtfHQ" }
        #endif
        spatialPan = decoded.spatialPan ?? 0.0
        spatialDistance = decoded.spatialDistance ?? 1.0
        spatialElevation = decoded.spatialElevation ?? 0.0
        spatialRoomPreset = decoded.spatialRoomPreset ?? "off"
        spatialReverbBlend = decoded.spatialReverbBlend ?? 0.0
        spatialObstruction = decoded.spatialObstruction ?? 0.0
        spatialOcclusion = decoded.spatialOcclusion ?? 0.0
        spatialRolloff = decoded.spatialRolloff ?? 0.0
        spatialStereoSpeakers = decoded.spatialStereoSpeakers ?? true
        spatialSpeakerSpread = decoded.spatialSpeakerSpread ?? 2.0
        lastReverbPreset = decoded.lastReverbPreset ?? "mediumRoom"
        liveActivityEnabled = decoded.liveActivityEnabled ?? true
        liveActivityShowsWaveform = decoded.liveActivityShowsWaveform ?? true
        liveActivityShowsRealWaveform = decoded.liveActivityShowsRealWaveform ?? true
        liveActivityShowsSpecs = decoded.liveActivityShowsSpecs ?? true
        liveActivityShowsLyrics = decoded.liveActivityShowsLyrics ?? false
        liveActivityShowsCrossfade = decoded.liveActivityShowsCrossfade ?? false
        liveActivityShowsGapless = decoded.liveActivityShowsGapless ?? false
        liveActivityShowsEQ = decoded.liveActivityShowsEQ ?? false
        liveActivityShowsSpatial = decoded.liveActivityShowsSpatial ?? false
        liveActivityShowsFavorite = decoded.liveActivityShowsFavorite ?? true
        dynamicIslandShowsWaveform = decoded.dynamicIslandShowsWaveform ?? true
        dynamicIslandShowsSpecs = decoded.dynamicIslandShowsSpecs ?? true
        dynamicIslandShowsControls = decoded.dynamicIslandShowsControls ?? true
        dynamicIslandShowsTrailingBars = decoded.dynamicIslandShowsTrailingBars ?? true
        developerModeEnabled = decoded.developerModeEnabled ?? false
        selectedAudioDeviceUID = decoded.selectedAudioDeviceUID
        autoSampleRateEnabled = decoded.autoSampleRateEnabled ?? false
        hogModeEnabled = decoded.hogModeEnabled ?? false
        directModeEnabled = decoded.directModeEnabled ?? false
        liquidGlassStyles = decoded.liquidGlassStyles ?? LiquidGlassSurfaceStyles()
        animationStyle = decoded.animationStyle ?? .immersive
    }
    
    func save() {
        let data = SettingsData(
            theme: theme,
            activeTheme: activeTheme,
            language: language,
            progressUpdateInterval: progressUpdateInterval,
            gaplessEnabled: gaplessEnabled,
            gaplessThreshold: gaplessThreshold,
            crossfadeEnabled: crossfadeEnabled,
            crossfadeDuration: crossfadeDuration,
            silenceSkipEnabled: silenceSkipEnabled,
            silenceSkipThreshold: silenceSkipThreshold,
            albumGridSize: albumGridSize,
            rgMode: rgMode,
            autoVolumeLevelingEnabled: autoVolumeLevelingEnabled,
            hapticsEnabled: hapticsEnabled,
            hapticIntensity: hapticIntensity,
            thumbnailCreationSpeed: thumbnailCreationSpeed,
            circularSensitivity: circularSensitivity,
            circularFrequencyRange: circularFrequencyRange,
            spectrumMultiplier: spectrumMultiplier,
            spectrumProcessingEnabled: spectrumProcessingEnabled,
            spectrumSmoothDecayEnabled: spectrumSmoothDecayEnabled,
            spectrumFPSLimit: spectrumFPSLimit,
            waveformCacheMode: waveformCacheMode,
            lrcEnabledTags: lrcEnabledTags,
            lrcShowMetadata: lrcShowMetadata,
            lrcMetadataPosition: lrcMetadataPosition,
            lrcMetadataColor: lrcMetadataColor,
            lrcMetadataFields: lrcMetadataFields,
            lrcOrigOverride: lrcOrigOverride,
            lrcTagColors: lrcTagColors,
            lrcMode: lrcMode,
            lrcTagOpacity: lrcTagOpacity,
            lrcInstColor: lrcInstColor,
            lrcInstOpacity: lrcInstOpacity,
            lrcNoteIconColor: lrcNoteIconColor,
            lrcNoteIconOpacity: lrcNoteIconOpacity,
            lrcNoteTextColor: lrcNoteTextColor,
            lrcNoteBgColor: lrcNoteBgColor,
            lrcNoteBgOpacity: lrcNoteBgOpacity,
            lrcActiveColor: lrcActiveColor,
            lrcActiveOpacity: lrcActiveOpacity,
            lrcInactiveColor: lrcInactiveColor,
            lrcInactiveOpacity: lrcInactiveOpacity,
            lrcChordsColor: lrcChordsColor,
            lrcChordsOpacity: lrcChordsOpacity,
            lrcDimInactive: lrcDimInactive,
            lrcUnlimitedFields: lrcUnlimitedFields,
            visualizationMode: visualizationMode,
            trackStatisticsEnabled: trackStatisticsEnabled,
            lrcWordHighlight: lrcWordHighlight,
            lrcAutoTranslate: lrcAutoTranslate,
            lrcTranslateStandardLRC: lrcTranslateStandardLRC,
            spatialAudioEnabled: spatialAudioEnabled,
            spatialAlgorithm: spatialAlgorithm,
            spatialPan: spatialPan,
            spatialDistance: spatialDistance,
            spatialElevation: spatialElevation,
            spatialRoomPreset: spatialRoomPreset,
            spatialReverbBlend: spatialReverbBlend,
            spatialObstruction: spatialObstruction,
            spatialOcclusion: spatialOcclusion,
            spatialRolloff: spatialRolloff,
            spatialStereoSpeakers: spatialStereoSpeakers,
            spatialSpeakerSpread: spatialSpeakerSpread,
            lastReverbPreset: lastReverbPreset,
            liveActivityEnabled: liveActivityEnabled,
            liveActivityShowsWaveform: liveActivityShowsWaveform,
            liveActivityShowsRealWaveform: liveActivityShowsRealWaveform,
            liveActivityShowsSpecs: liveActivityShowsSpecs,
            liveActivityShowsLyrics: liveActivityShowsLyrics,
            liveActivityShowsCrossfade: liveActivityShowsCrossfade,
            liveActivityShowsGapless: liveActivityShowsGapless,
            liveActivityShowsEQ: liveActivityShowsEQ,
            liveActivityShowsSpatial: liveActivityShowsSpatial,
            liveActivityShowsFavorite: liveActivityShowsFavorite,
            dynamicIslandShowsWaveform: dynamicIslandShowsWaveform,
            dynamicIslandShowsSpecs: dynamicIslandShowsSpecs,
            dynamicIslandShowsControls: dynamicIslandShowsControls,
            dynamicIslandShowsTrailingBars: dynamicIslandShowsTrailingBars,
            developerModeEnabled: developerModeEnabled,
            selectedAudioDeviceUID: selectedAudioDeviceUID,
            autoSampleRateEnabled: autoSampleRateEnabled,
            hogModeEnabled: hogModeEnabled,
            directModeEnabled: directModeEnabled,
            liquidGlassStyles: liquidGlassStyles,
            animationStyle: animationStyle
        )
        
        if let encoded = try? JSONEncoder().encode(data) {
            try? encoded.write(to: settingsURL, options: .atomicWrite)
        }
    }
    
    func saveTheme() { save() }
    
    func resetToDefaults() {
        theme = ThemeColors()
        liquidGlassStyles = LiquidGlassSurfaceStyles()
        animationStyle = .immersive
        thumbnailCreationSpeed = 0.05
        language = SettingsManager.detectSystemLanguage()
        save()
    }

    func setAnimationStyle(_ style: AnimationStyleMode) {
        animationStyle = style
        save()
    }

    func setLiquidGlassStyle(_ preset: LiquidGlassSurfacePreset, for element: LiquidGlassElement) {
        liquidGlassStyles[element] = preset
        save()
    }

    func applyLiquidGlassStyleToAll(_ preset: LiquidGlassSurfacePreset) {
        liquidGlassStyles.applyToAll(preset)
        save()
    }

    func resetLiquidGlassStyles() {
        liquidGlassStyles = LiquidGlassSurfaceStyles()
        save()
    }
    
    func setLanguage(_ lang: String) {
        #if os(iOS)
        Bundle.setAppLanguage(lang)
        #endif
        language = lang
        save()
        UserDefaults.standard.set([lang], forKey: "AppleLanguages")
        UserDefaults.standard.synchronize()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.restartApp()
        }
    }
    func setTheme(_ id: String) {
        activeTheme = id
        save()
    }

    private func restartApp() {
        #if os(macOS)
        // Dismiss all sheets
        dismissAllSheets {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = ["-n", Bundle.main.bundlePath]
            try? task.run()
            exit(0)
        }
        #elseif os(iOS)
        // On iOS language is handled dynamically or via Settings app
        #endif
    }

    #if os(macOS)
    private func dismissAllSheets(completion: @escaping () -> Void) {
        let windows = NSApp.windows
        var sheetCount = 0
        
        for window in windows {
            if let sheet = window.attachedSheet {
                sheetCount += 1
                window.endSheet(sheet, returnCode: .cancel)
            }
        }
        
        if sheetCount == 0 {
            completion()
        } else {
            // Wait for sheets to dismiss
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                completion()
            }
        }
    }
    #endif
    
    func setProgressInterval(_ ms: Double) {
        progressUpdateInterval = min(max(ms, 50), 1000)
        save()
        NotificationCenter.default.post(name: .progressIntervalChanged, object: nil)
    }
    
    private var lastCrossfadeToggleTime: Date = .distantPast
    private var lastGaplessToggleTime: Date = .distantPast

    func setGapless(enabled: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastGaplessToggleTime) >= 0.25 else { return }
        lastGaplessToggleTime = now
        gaplessEnabled = enabled
        save()
        if !enabled {
            NotificationCenter.default.post(name: NSNotification.Name("gaplessOrCrossfadeDisabled"), object: nil)
        }
    }
    
    func setGaplessThreshold(_ db: Double) {
        gaplessThreshold = min(max(db, -60), 0)
        save()
    }
    
    func setCrossfade(enabled: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastCrossfadeToggleTime) >= 0.25 else { return }
        lastCrossfadeToggleTime = now
        crossfadeEnabled = enabled
        save()
        if !enabled {
            NotificationCenter.default.post(name: NSNotification.Name("gaplessOrCrossfadeDisabled"), object: nil)
        }
    }
    
    func setCrossfadeDuration(_ sec: Double) {
        crossfadeDuration = min(max(sec, 1), 20)
        save()
    }
    
    func setSilenceSkip(enabled: Bool) {
        silenceSkipEnabled = enabled
        save()
    }
    
    func setSilenceSkipThreshold(_ db: Double) {
        silenceSkipThreshold = min(max(db, -80), -20)
        save()
    }
    
    func setAlbumGridSize(_ size: Double) {
        albumGridSize = min(max(size, 120), 200)
        save()
    }
    
    func setRGMode(_ mode: String) {
        rgMode = mode
        save()
        NotificationCenter.default.post(name: NSNotification.Name("rgModeChanged"), object: nil)
    }
    
    func setAutoVolumeLevelingEnabled(_ enabled: Bool) {
        autoVolumeLevelingEnabled = enabled
        save()
        NotificationCenter.default.post(name: NSNotification.Name("rgModeChanged"), object: nil)
    }
    
    func setThumbnailCreationSpeed(_ speed: Double) {
        thumbnailCreationSpeed = min(max(speed, 0), 0.2)
        save()
    }
    func setCircularSensitivity(_ value: Double) {
        circularSensitivity = min(max(value, 1), 100)
        save()
    }

    func setCircularFrequencyRange(_ value: String) {
        circularFrequencyRange = value
        save()
    }
    func setSpectrumMultiplier(_ value: Double) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.spectrumMultiplier = min(max(value, 1), 30)
            self.save()
        }
    }

    func setSpectrumProcessing(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.spectrumProcessingEnabled = enabled
            self.save()
        }
    }

    func setSpectrumSmoothDecay(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.spectrumSmoothDecayEnabled = enabled
            self.save()
        }
    }

    func setSpectrumFPSLimit(_ value: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.spectrumFPSLimit = value
            self.save()
        }
    }

    func setWaveformCacheMode(_ mode: String) {
        waveformCacheMode = mode
        save()
        NotificationCenter.default.post(name: .waveformCacheModeChanged, object: mode)
    }
    func setLRCMode(_ mode: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcMode = mode
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCTag(_ tag: String, enabled: Bool) {
        var tags = lrcEnabledTags
        tags[tag] = enabled
        setLRCEnabledTags(tags)
    }
    func setLRCEnabledTags(_ tags: [String: Bool]) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcEnabledTags = tags
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCTagColors(_ colors: [String: String]) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcTagColors = colors
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCTagOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcTagOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCInstColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcInstColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCInstOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcInstOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCNoteIconColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcNoteIconColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCNoteIconOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcNoteIconOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCNoteTextColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcNoteTextColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCNoteBgColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcNoteBgColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCNoteBgOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcNoteBgOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCActiveColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcActiveColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCActiveOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcActiveOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCInactiveColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcInactiveColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCInactiveOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcInactiveOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCChordsColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcChordsColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCChordsOpacity(_ val: Double) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcChordsOpacity = min(max(val, 0), 100)
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCDimInactive(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcDimInactive = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCShowMetadata(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcShowMetadata = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCMetadataPosition(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcMetadataPosition = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCMetadataColor(_ val: String) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcMetadataColor = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCMetadataFields(_ val: [String: Bool]) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcMetadataFields = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCOrigOverride(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcOrigOverride = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    
    func resetLRCSettings() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lrcMode = "auto"
            var defaultTags: [String: Bool] = ["orig": true, "trans": true, "en": true, "inst": true]
            let sysLang = SettingsManager.detectSystemLanguage().components(separatedBy: "-").first?.lowercased() ?? "en"
            defaultTags[sysLang] = true
            self.lrcEnabledTags = defaultTags
            self.lrcTagColors = [
                "orig": "#FFFFFF", "trans": "#FFB8A8",
                "ja": "#FFFFFF", "en": "#CCCCCC", "ko": "#CCCCCC", "zh": "#CCCCCC",
                "ru": "#CCCCCC", "uk": "#CCCCCC", "fr": "#CCCCCC", "de": "#CCCCCC",
                "es": "#CCCCCC", "it": "#CCCCCC", "pt": "#CCCCCC",
                "ja-rom": "#A8C8E8", "ja-furi": "#A8C8E8", "ja-hira": "#A8C8E8",
                "ko-rom": "#A8C8E8", "zh-pinyin": "#A8C8E8", "zh-bpmf": "#A8C8E8", "ru-lat": "#A8C8E8",
                "inst": "#B8B8D0", "bg": "#C8C0A0", "rap": "#FFB888",
                "chord": "#98D898", "note": "#D0C0E8", "lit": "#FFE0A0"
            ]
            self.lrcShowMetadata = false
            self.lrcMetadataPosition = "after"
            self.lrcMetadataColor = "#AAAAAA"
            self.lrcMetadataFields = ["title": true, "artist": true, "album": true, "author": false, "length": false]
            self.lrcOrigOverride = true
            self.lrcTagOpacity = 100
            self.lrcInstColor = "#888888"; self.lrcInstOpacity = 100
            self.lrcNoteIconColor = "#AAAAAA"; self.lrcNoteIconOpacity = 100
            self.lrcNoteTextColor = "#CCCCCC"; self.lrcNoteBgColor = "#1E1E2E"; self.lrcNoteBgOpacity = 90
            self.lrcActiveColor = "#FFD91A"; self.lrcActiveOpacity = 100
            self.lrcInactiveColor = "#888888"; self.lrcInactiveOpacity = 100
            self.lrcChordsColor = "#88CC88"; self.lrcChordsOpacity = 100
            self.lrcDimInactive = true
            self.lrcUnlimitedFields = false
            self.lrcAutoTranslate = false
            self.lrcTranslateStandardLRC = true
            self.save()
            LyricsTranslationService.shared.clearCache()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setVisualizationMode(_ mode: String) {
        visualizationMode = mode
        save()
    }
    func setTrackStatisticsEnabled(_ value: Bool) {
        trackStatisticsEnabled = value
        save()
        Task { @MainActor in
            if !value, LibraryViewModel.shared?.sortField == .recommendations {
                LibraryViewModel.shared?.sortField = .album
            }
            NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
        }
    }
    func setLRCWordHighlight(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.lrcWordHighlight = val
            self?.save()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCAutoTranslate(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lrcAutoTranslate = val
            if val && !self.lrcTranslateStandardLRC {
                self.lrcTranslateStandardLRC = true
            }
            self.save()
            LyricsTranslationService.shared.clearCache()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setLRCTranslateStandardLRC(_ val: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lrcTranslateStandardLRC = val
            self.save()
            LyricsTranslationService.shared.clearCache()
            NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
        }
    }
    func setSpatialAudioEnabled(_ value: Bool) {
        spatialAudioEnabled = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialAlgorithm(_ value: String) {
        spatialAlgorithm = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialPan(_ value: Float) {
        spatialPan = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialDistance(_ value: Float) {
        spatialDistance = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialElevation(_ value: Float) {
        spatialElevation = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialRoomPreset(_ value: String) {
        spatialRoomPreset = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialReverbBlend(_ value: Float) {
        spatialReverbBlend = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialObstruction(_ value: Float) {
        spatialObstruction = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialOcclusion(_ value: Float) {
        spatialOcclusion = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialRolloff(_ value: Float) {
        spatialRolloff = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialStereoSpeakers(_ value: Bool) {
        spatialStereoSpeakers = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func setSpatialSpeakerSpread(_ value: Float) {
        spatialSpeakerSpread = value
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    func resetSpatialSettings() {
        #if os(iOS)
        spatialAlgorithm = "hrtfHQ"
        #else
        spatialAlgorithm = "hrtf"
        #endif
        spatialPan = 0.0
        spatialDistance = 1.0
        spatialElevation = 0.0
        spatialRoomPreset = "off"
        spatialReverbBlend = 0.0
        spatialObstruction = 0.0
        spatialOcclusion = 0.0
        spatialRolloff = 0.0
        spatialStereoSpeakers = true
        spatialSpeakerSpread = 2.0
        save()
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
    }

    @MainActor
    func resetAllSoundSettings() {
        EqualizerManager.shared.reset()
        EQPresetManager.shared.activePresetID = nil
        EQPresetManager.shared.autoApplyByGenre = false
        EQPresetManager.shared.syncActivePresetState()

        AudioEffectsManager.shared.reset()
        lastReverbPreset = "mediumRoom"

        spatialAudioEnabled = false
        #if os(iOS)
        spatialAlgorithm = "hrtfHQ"
        #else
        spatialAlgorithm = "hrtf"
        #endif
        spatialPan = 0.0
        spatialDistance = 1.0
        spatialElevation = 0.0
        spatialRoomPreset = "off"
        spatialReverbBlend = 0.0
        spatialObstruction = 0.0
        spatialOcclusion = 0.0
        spatialRolloff = 0.0
        spatialStereoSpeakers = true
        spatialSpeakerSpread = 2.0

        gaplessEnabled = false
        gaplessThreshold = -24
        crossfadeEnabled = false
        crossfadeDuration = 5
        silenceSkipEnabled = false
        silenceSkipThreshold = -50
        rgMode = "off"
        autoVolumeLevelingEnabled = true

        selectedAudioDeviceUID = nil
        autoSampleRateEnabled = false
        hogModeEnabled = false
        directModeEnabled = false

        save()

        NotificationCenter.default.post(name: .eqDidChange, object: nil)
        NotificationCenter.default.post(name: .audioEffectsDidChange, object: nil)
        NotificationCenter.default.post(name: .spatialAudioChanged, object: nil)
        NotificationCenter.default.post(name: .audioOutputSettingsChanged, object: nil)
        NotificationCenter.default.post(name: NSNotification.Name("rgModeChanged"), object: nil)
    }
    func setLastReverbPreset(_ preset: String) {
        guard preset != "off", preset != lastReverbPreset else { return }
        lastReverbPreset = preset
        save()
    }

    func setDeveloperModeEnabled(_ enabled: Bool) {
        developerModeEnabled = enabled
        save()
    }

    func setSelectedAudioDeviceUID(_ uid: String?) {
        let normalized = (uid?.isEmpty == true) ? nil : uid
        guard selectedAudioDeviceUID != normalized else { return }
        selectedAudioDeviceUID = normalized
        save()
        NotificationCenter.default.post(name: .audioOutputSettingsChanged, object: nil)
    }

    func setAutoSampleRateEnabled(_ enabled: Bool) {
        guard autoSampleRateEnabled != enabled else { return }
        autoSampleRateEnabled = enabled
        save()
        NotificationCenter.default.post(name: .audioOutputSettingsChanged, object: nil)
    }

    func setHogModeEnabled(_ enabled: Bool) {
        guard hogModeEnabled != enabled else { return }
        hogModeEnabled = enabled
        save()
        NotificationCenter.default.post(name: .audioOutputSettingsChanged, object: nil)
    }

    func setDirectModeEnabled(_ enabled: Bool) {
        guard directModeEnabled != enabled else { return }
        directModeEnabled = enabled
        save()
        NotificationCenter.default.post(name: .audioOutputSettingsChanged, object: nil)
    }

    /// Resets all iOS user settings (sound, EQ, transitions, spatial, LRC, appearance, haptics, Live Activity) without clearing library data.
    @MainActor
    func resetAllSettingsForIOS() {
        resetAllSoundSettings()
        resetLRCSettings()

        theme = ThemeColors()
        activeTheme = "default"
        liquidGlassStyles = LiquidGlassSurfaceStyles()
        animationStyle = .immersive
        albumGridSize = 150
        progressUpdateInterval = 100
        thumbnailCreationSpeed = 0.05

        visualizationMode = "off"
        circularSensitivity = 20.0
        circularFrequencyRange = "sub_bass"
        spectrumMultiplier = 10.0
        spectrumProcessingEnabled = true
        spectrumSmoothDecayEnabled = true
        spectrumFPSLimit = 60
        waveformCacheMode = "off"
        VisualizationEngine.shared.syncModeWithSettings()

        trackStatisticsEnabled = false

        hapticsEnabled = true
        hapticIntensity = 1.0

        liveActivityEnabled = true
        liveActivityShowsWaveform = true
        liveActivityShowsRealWaveform = true
        liveActivityShowsSpecs = true
        liveActivityShowsLyrics = false
        liveActivityShowsCrossfade = false
        liveActivityShowsGapless = false
        liveActivityShowsEQ = false
        liveActivityShowsSpatial = false
        liveActivityShowsFavorite = true
        dynamicIslandShowsWaveform = true
        dynamicIslandShowsSpecs = true
        dynamicIslandShowsControls = true
        dynamicIslandShowsTrailingBars = true

        save()

        #if os(iOS)
        IOSThemeManager.shared.resetToDefault()
        #endif
        NotificationCenter.default.post(name: .progressIntervalChanged, object: nil)
        NotificationCenter.default.post(name: .waveformCacheModeChanged, object: waveformCacheMode)
        NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
    }
    
    // MARK: - Colors
    var darkBg: Color { Color(red: theme.darkBgR, green: theme.darkBgG, blue: theme.darkBgB).opacity(theme.darkBgAlpha) }
    var darkSurface: Color { Color(red: theme.darkSurfaceR, green: theme.darkSurfaceG, blue: theme.darkSurfaceB).opacity(theme.darkSurfaceAlpha) }
    var accent: Color { Color(red: theme.accentR, green: theme.accentG, blue: theme.accentB).opacity(theme.accentAlpha) }
    var textMain: Color { Color(red: theme.textMainR, green: theme.textMainG, blue: theme.textMainB).opacity(theme.textMainAlpha) }
    var textMuted: Color { Color(red: theme.textMutedR, green: theme.textMutedG, blue: theme.textMutedB).opacity(theme.textMutedAlpha) }
    var lyricActive: Color { Color(red: theme.lyricActiveR, green: theme.lyricActiveG, blue: theme.lyricActiveB).opacity(theme.lyricActiveAlpha) }
    var lyricInactive: Color { Color(red: theme.textMutedR, green: theme.textMutedG, blue: theme.textMutedB).opacity(theme.textMutedAlpha) }
    var playerControlsColor: Color { Color(red: theme.playerControlsR, green: theme.playerControlsG, blue: theme.playerControlsB).opacity(theme.playerControlsAlpha) }
    #if os(macOS)
    var lyricActiveNSColor: NSColor {
        NSColor(red: theme.lyricActiveR, green: theme.lyricActiveG, blue: theme.lyricActiveB, alpha: theme.lyricActiveAlpha)
    }
    var lyricInactiveNSColor: NSColor {
        NSColor(red: theme.textMutedR, green: theme.textMutedG, blue: theme.textMutedB, alpha: theme.textMutedAlpha)
    }
    var accentNSColor: NSColor {
        NSColor(red: theme.accentR, green: theme.accentG, blue: theme.accentB, alpha: theme.accentAlpha)
    }
    #elseif os(iOS)
    var lyricActiveUIColor: UIColor {
        UIColor(red: theme.lyricActiveR, green: theme.lyricActiveG, blue: theme.lyricActiveB, alpha: theme.lyricActiveAlpha)
    }
    var lyricInactiveUIColor: UIColor {
        UIColor(red: theme.textMutedR, green: theme.textMutedG, blue: theme.textMutedB, alpha: theme.textMutedAlpha)
    }
    var accentUIColor: UIColor {
        UIColor(red: theme.accentR, green: theme.accentG, blue: theme.accentB, alpha: theme.accentAlpha)
    }
    #endif

    var lyricActivePlatformColor: PlatformColor {
        PlatformColor(red: theme.lyricActiveR, green: theme.lyricActiveG, blue: theme.lyricActiveB, alpha: theme.lyricActiveAlpha)
    }
    var lyricInactivePlatformColor: PlatformColor {
        PlatformColor(red: theme.textMutedR, green: theme.textMutedG, blue: theme.textMutedB, alpha: theme.textMutedAlpha)
    }
    var accentPlatformColor: PlatformColor {
        PlatformColor(red: theme.accentR, green: theme.accentG, blue: theme.accentB, alpha: theme.accentAlpha)
    }
    
}

#if os(iOS)
private final class MelodicaLocalizedBundle: Bundle, @unchecked Sendable {
    nonisolated override init?(path: String) {
        super.init(path: path)
    }

    nonisolated override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let override = Bundle.melodicaOverrideBundle {
            return override.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}

private extension Bundle {
    nonisolated(unsafe) static var melodicaOverrideBundle: Bundle?
    nonisolated(unsafe) static var hasSwizzledMainBundle = false

    nonisolated static func setAppLanguage(_ code: String) {
        if !hasSwizzledMainBundle {
            object_setClass(Bundle.main, MelodicaLocalizedBundle.self)
            hasSwizzledMainBundle = true
        }
        if let path = Bundle.main.path(forResource: code, ofType: "lproj")
            ?? Bundle.main.path(forResource: code.lowercased(), ofType: "lproj")
            ?? Bundle.main.path(forResource: String(code.prefix(2)), ofType: "lproj"),
           let bundle = Bundle(path: path) {
            melodicaOverrideBundle = bundle
        } else {
            melodicaOverrideBundle = nil
        }
    }
}
#endif
