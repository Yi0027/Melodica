// Services,HapticFeedbackService.swift
// Centralized iOS haptic feedback generator for playback controls, toggles, sliders, and bitrate scan results.

import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Provides intensity-scaled tactile feedback across iOS UI interactions and no-op stubs on macOS.
final class HapticFeedbackService {
    static let shared = HapticFeedbackService()
    private init() {}

    private var settings: SettingsManager { SettingsManager.shared }

    #if os(iOS)
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let notificationGenerator = UINotificationFeedbackGenerator()
    private let lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpactGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidImpactGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private let softImpactGenerator = UIImpactFeedbackGenerator(style: .soft)

    private func impactGenerator(for style: UIImpactFeedbackGenerator.FeedbackStyle) -> UIImpactFeedbackGenerator {
        switch style {
        case .light: return lightImpactGenerator
        case .medium: return mediumImpactGenerator
        case .heavy: return heavyImpactGenerator
        case .rigid: return rigidImpactGenerator
        case .soft: return softImpactGenerator
        @unknown default: return lightImpactGenerator
        }
    }
    #endif

    /// Plays haptic feedback when toggling switches or radio options
    func toggleSwitch() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        let intensity = min(max(settings.hapticIntensity * 0.85, 0.2), 1.0)
        mediumImpactGenerator.prepare()
        mediumImpactGenerator.impactOccurred(intensity: CGFloat(intensity))
        #endif
    }

    /// Selection feedback for picker/segmented control changes, tab switching, etc.
    func selection() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
        #endif
    }

    /// Plays subtle haptic feedback when sliding or stepping through values
    func sliderChanged() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
        #endif
    }

    #if os(iOS)
    /// Plays impact when a button or interactive element is triggered
    func impact(style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard settings.hapticsEnabled else { return }
        let intensity = min(max(settings.hapticIntensity, 0.15), 1.0)
        let generator = impactGenerator(for: style)
        generator.prepare()
        generator.impactOccurred(intensity: CGFloat(intensity))
    }
    #else
    func impact() {}
    #endif

    /// Play / Pause playback toggle
    func playPause() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        let intensity = min(max(settings.hapticIntensity * 0.9, 0.25), 1.0)
        mediumImpactGenerator.prepare()
        mediumImpactGenerator.impactOccurred(intensity: CGFloat(intensity))
        #endif
    }

    /// Track skip forward / backward
    func trackChange() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        let intensity = min(max(settings.hapticIntensity * 0.7, 0.2), 1.0)
        lightImpactGenerator.prepare()
        lightImpactGenerator.impactOccurred(intensity: CGFloat(intensity))
        #endif
    }

    /// Favorite toggle (heart action)
    func favorite(isFavorite: Bool) {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        if isFavorite {
            notificationGenerator.prepare()
            notificationGenerator.notificationOccurred(.success)
        } else {
            let intensity = min(max(settings.hapticIntensity * 0.6, 0.2), 1.0)
            softImpactGenerator.prepare()
            softImpactGenerator.impactOccurred(intensity: CGFloat(intensity))
        }
        #endif
    }

    /// Shuffle / Repeat mode cycle
    func modeToggle() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        let intensity = min(max(settings.hapticIntensity * 0.7, 0.2), 1.0)
        lightImpactGenerator.prepare()
        lightImpactGenerator.impactOccurred(intensity: CGFloat(intensity))
        #endif
    }

    #if os(iOS)
    /// Notification feedback (.success, .warning, .error)
    func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard settings.hapticsEnabled else { return }
        notificationGenerator.prepare()
        notificationGenerator.notificationOccurred(type)
    }
    #else
    func notification() {}
    #endif

    /// Plays distinct tactile response depending on the BitrateAnalyzer scan verdict
    func bitrateScanResult(verdict: VerdictResult) {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }

        switch verdict {
        case .authentic:
            // Authentic CD / Hi-Res Lossless: clean double success notification
            notificationGenerator.prepare()
            notificationGenerator.notificationOccurred(.success)

        case .warning, .suspicious:
            // Mild warning / cutoff detected
            notificationGenerator.prepare()
            notificationGenerator.notificationOccurred(.warning)

        case .fakeCertain, .suspectedDoubleEncode:
            // Fake / lossy upscale detected: firm error alert
            notificationGenerator.prepare()
            notificationGenerator.notificationOccurred(.error)

        case .notAssessed:
            rigidImpactGenerator.prepare()
            rigidImpactGenerator.impactOccurred()
        }
        #endif
    }

    /// Scan failed error haptic
    func scanFailed() {
        #if os(iOS)
        guard settings.hapticsEnabled else { return }
        notificationGenerator.prepare()
        notificationGenerator.notificationOccurred(.error)
        #endif
    }
}

#if os(iOS)
/// Custom ToggleStyle that provides automatic tactile feedback when any toggle is flipped
struct HapticToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label
        }
        .toggleStyle(.switch)
        .onChange(of: configuration.isOn) { _, _ in
            HapticFeedbackService.shared.toggleSwitch()
        }
    }
}

extension ToggleStyle where Self == HapticToggleStyle {
    static var haptic: HapticToggleStyle { HapticToggleStyle() }
}
#endif
