// MelodicaLiveActivityIntents.swift
// Widget extension AppIntents for Live Activity, Dynamic Island, and Home Screen widget buttons.

import Foundation
import AppIntents
import WidgetKit
import ActivityKit

// MARK: - Live Activity & Dynamic Island Intents
// Conforming solely to LiveActivityIntent (and NOT AudioPlaybackIntent) prevents
// mediaserverd from holding intent execution hostage with a 3-5 second audio session handshake timeout.

/// Toggles playback state from the Lock Screen Live Activity or Dynamic Island.
public struct TogglePlayPauseIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Play/Pause"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the play/pause action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.togglePlayPause)
        return .result()
    }
}

/// Skips to the next track from the Lock Screen Live Activity or Dynamic Island.
public struct SkipNextIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Next Track"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the skip-next action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.skipNext)
        return .result()
    }
}

/// Skips to the previous track from the Lock Screen Live Activity or Dynamic Island.
public struct SkipPreviousIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Previous Track"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the skip-previous action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.skipPrevious)
        return .result()
    }
}

/// Toggles favorite status of the current track from the Live Activity or Dynamic Island.
public struct ToggleFavoriteIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Toggle Favorite"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the favorite toggle action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.toggleFavorite)
        return .result()
    }
}

/// Cycles the track transition mode (Off / Gapless / Crossfade) from the Dynamic Island.
public struct ToggleCrossfadeIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Transition Mode"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the transition mode cycle action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.cycleTransitionMode)
        return .result()
    }
}

/// Cycles gapless/transition mode from the Live Activity or Dynamic Island.
public struct ToggleGaplessIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Toggle Gapless"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the transition mode cycle action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.cycleTransitionMode)
        return .result()
    }
}

/// Cycles the active equalizer preset from the Dynamic Island.
public struct CycleEQPresetIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Cycle EQ"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the EQ preset cycle action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.cycleEQ)
        return .result()
    }
}

/// Toggles the spatial audio / stereo widener DSP effect from the Dynamic Island.
public struct ToggleSpatialAudioIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Toggle Spatial Audio"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the spatial audio toggle action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.toggleSpatial)
        return .result()
    }
}

// MARK: - Home Screen Interactive Widget Intents

/// Toggles playback from the Home Screen interactive widget.
public struct WidgetPlayPauseIntent: AppIntent {
    public static let title: LocalizedStringResource = "Widget Play/Pause"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the play/pause action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.togglePlayPause)
        return .result()
    }
}

/// Skips to the next track from the Home Screen interactive widget.
public struct WidgetSkipNextIntent: AppIntent {
    public static let title: LocalizedStringResource = "Widget Next Track"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the skip-next action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.skipNext)
        return .result()
    }
}

/// Skips to the previous track from the Home Screen interactive widget.
public struct WidgetSkipPreviousIntent: AppIntent {
    public static let title: LocalizedStringResource = "Widget Previous Track"
    public static let isDiscoverable: Bool = false

    public init() {}

    /// Forwards the skip-previous action to the main app via the shared coordinator.
    public func perform() async throws -> some IntentResult {
        LiveActivityActionCoordinator.shared.handle(.skipPrevious)
        return .result()
    }
}
