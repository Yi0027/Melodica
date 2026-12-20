// MelodicaLiveActivityActionCoordinator.swift
// Lightweight extension-side action coordinator that broadcasts tapped Live Activity actions to the host app.

#if os(iOS)
import Foundation

/// Persists the latest Live Activity button action in App Group UserDefaults and posts a Darwin notification to wake the host app.
public final class LiveActivityActionCoordinator: Sendable {
    public static let shared = LiveActivityActionCoordinator()

    public enum Action: String, CaseIterable, Sendable {
        case togglePlayPause
        case skipNext
        case skipPrevious
        case toggleFavorite
        case toggleCrossfade
        case toggleGapless
        case cycleTransitionMode
        case cycleEQ
        case toggleSpatial
    }

    private init() {}

    public func handle(_ action: Action) {
        let actionID = UUID().uuidString
        let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
        suite.set(action.rawValue, forKey: "live_activity_last_action")
        suite.set(actionID, forKey: "live_activity_last_action_id")
        suite.set(Date().timeIntervalSince1970, forKey: "live_activity_last_time")

        // Single reliable Darwin notification delivery without duplicate storms
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let name = CFNotificationName("com.melodica.liveactivity.\(action.rawValue)" as CFString)
        CFNotificationCenterPostNotification(center, name, nil, nil, true)
    }
}
#endif
