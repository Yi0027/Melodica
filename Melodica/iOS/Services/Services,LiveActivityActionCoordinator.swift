// Services,LiveActivityActionCoordinator.swift
// Host-app coordinator that listens for Darwin notifications and executes Live Activity button actions.

#if os(iOS)
import Foundation
#if canImport(MediaPlayer)
import MediaPlayer
#endif

/// Receives Live Activity intents and Darwin notifications on the host app and dispatches commands to PlayerViewModel.
@MainActor
public final class LiveActivityActionCoordinator {
    public static let shared = LiveActivityActionCoordinator()

    public enum Action: String, CaseIterable {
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

    private var processedActionIDs: Set<String> = []

    private init() {
        registerDarwinCenterListeners()
    }

    deinit {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            nil,
            nil
        )
    }

    public func handle(_ action: Action) async {
        if let playerVM = PlayerViewModel.shared {
            await applyAction(action, playerVM: playerVM)
        } else {
            postNotification(action: action)
        }
    }

    func handleIncomingAction(_ action: Action) {
        // Deduplicate using unique action ID written by the widget extension
        let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
        if let id = suite.string(forKey: "live_activity_last_action_id"), !id.isEmpty {
            if processedActionIDs.contains(id) {
                return
            }
            processedActionIDs.insert(id)
            if processedActionIDs.count > 100 {
                processedActionIDs.removeAll()
            }
        }

        guard let playerVM = PlayerViewModel.shared else { return }
        Task { @MainActor in
            await self.applyAction(action, playerVM: playerVM)
        }
    }

    func applyAction(_ action: Action, playerVM: PlayerViewModel) async {
        switch action {
        case .togglePlayPause:
            playerVM.togglePlayPause()
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .skipNext:
            playerVM.skipToNextTrack()
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .skipPrevious:
            playerVM.playPreviousTrack()
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .toggleFavorite:
            if let current = playerVM.currentTrack {
                playerVM.toggleFavorite(current)
                #if canImport(MediaPlayer)
                MPRemoteCommandCenter.shared().likeCommand.isActive = playerVM.isFavorite(current)
                #endif
            }
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .cycleTransitionMode:
            let settings = SettingsManager.shared
            if settings.crossfadeEnabled {
                // Crossfade -> Gapless
                settings.setCrossfade(enabled: false)
                settings.setGapless(enabled: true)
            } else if settings.gaplessEnabled {
                // Gapless -> Off
                settings.setGapless(enabled: false)
                settings.setCrossfade(enabled: false)
            } else {
                // Off -> Crossfade
                settings.setGapless(enabled: false)
                settings.setCrossfade(enabled: true)
            }
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .toggleCrossfade:
            let settings = SettingsManager.shared
            let next = !settings.crossfadeEnabled
            settings.setCrossfade(enabled: next)
            if next && settings.gaplessEnabled {
                settings.setGapless(enabled: false)
            }
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .toggleGapless:
            let settings = SettingsManager.shared
            let next = !settings.gaplessEnabled
            settings.setGapless(enabled: next)
            if next && settings.crossfadeEnabled {
                settings.setCrossfade(enabled: false)
            }
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .cycleEQ:
            EQPresetManager.shared.cycleToNextPreset()
            await LiveActivityManager.shared.updateNowPlayingAsync()
        case .toggleSpatial:
            let enabled = SettingsManager.shared.spatialAudioEnabled
            SettingsManager.shared.setSpatialAudioEnabled(!enabled)
            await LiveActivityManager.shared.updateNowPlayingAsync()
        }
    }

    private func postNotification(action: Action) {
        let actionID = UUID().uuidString
        let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
        suite.set(action.rawValue, forKey: "live_activity_last_action")
        suite.set(actionID, forKey: "live_activity_last_action_id")
        suite.set(Date().timeIntervalSince1970, forKey: "live_activity_last_time")

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let name = CFNotificationName("com.melodica.liveactivity.\(action.rawValue)" as CFString)
        CFNotificationCenterPostNotification(center, name, nil, nil, true)
    }

    private func registerDarwinCenterListeners() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        for action in Action.allCases {
            let name = CFNotificationName("com.melodica.liveactivity.\(action.rawValue)" as CFString)
            CFNotificationCenterAddObserver(
                center,
                observer,
                { _, observer, name, _, _ in
                    guard let observer = observer, let name = name else { return }
                    let coordinator = Unmanaged<LiveActivityActionCoordinator>.fromOpaque(observer).takeUnretainedValue()
                    let rawStr = (name.rawValue as String).replacingOccurrences(of: "com.melodica.liveactivity.", with: "")
                    if let act = Action(rawValue: rawStr) {
                        DispatchQueue.main.async {
                            coordinator.handleIncomingAction(act)
                        }
                    }
                },
                name.rawValue,
                nil,
                .deliverImmediately
            )
        }
    }
}
#endif
