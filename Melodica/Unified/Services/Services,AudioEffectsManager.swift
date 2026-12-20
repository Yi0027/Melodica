// Services,AudioEffectsManager.swift
// Manages reverb and delay DSP audio effect parameters and persists their configuration to disk.

import Foundation
import Combine

/// Serializable state model storing reverb and delay DSP parameters.
struct AudioEffectsState: Codable {

    // UI state
    var advancedExpanded: Bool = false

    // Reverb
    var reverbPreset: String = "off"
    var reverbWetDry: Float = 0

    // Delay
    var delayEnabled: Bool = false
    var delayTime: Float = 0.2
    var delayFeedback: Float = 20
    var delayAdvanced: Bool = false
    var delayLowPassCutoff: Float = 8000
    var delayWetDry: Float = 20

    static let `default` = AudioEffectsState()
}

extension Notification.Name {
    static let audioEffectsDidChange = Notification.Name("audioEffectsDidChange")
}

/// Observable manager for reverb and delay audio effects with debounced disk persistence.
class AudioEffectsManager: ObservableObject {
    static let shared = AudioEffectsManager()

    @Published var advancedExpanded: Bool = false {
        didSet { if !isLoading { save() } }
    }

    @Published var reverbPreset: String = "off" {
        didSet { if !isLoading { save(); notify() } }
    }
    @Published var reverbWetDry: Float = 0 {
        didSet { if !isLoading { save(); notify() } }
    }

    @Published var delayEnabled: Bool = false {
        didSet { if !isLoading { save(); notify() } }
    }
    @Published var delayTime: Float = 0.2 {
        didSet { if !isLoading { save(); notify() } }
    }
    @Published var delayFeedback: Float = 20 {
        didSet { if !isLoading { save(); notify() } }
    }
    @Published var delayAdvanced: Bool = false {
        didSet {
            guard !isLoading else { return }
            if !delayAdvanced {
                // Clamp feedback back to the standard [0, 60] range
                if delayFeedback > 60 {
                    isLoading = true
                    delayFeedback = 60
                    isLoading = false
                } else if delayFeedback < 0 {
                    isLoading = true
                    delayFeedback = 0
                    isLoading = false
                }
            }
            save(); notify()
        }
    }
    @Published var delayLowPassCutoff: Float = 8000 {
        didSet { if !isLoading { save(); notify() } }
    }
    @Published var delayWetDry: Float = 20 {
        didSet { if !isLoading { save(); notify() } }
    }

    private var isLoading = false
    private var hasPendingSave = false

    private init() {
        load()
    }

    private var stateURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("audio_effects.json")
    }

    private func notify() {
        NotificationCenter.default.post(name: .audioEffectsDidChange, object: nil)
    }

    /// Loads saved audio effects settings from disk.
    func load() {
        isLoading = true
        defer { isLoading = false }

        guard FileManager.default.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(AudioEffectsState.self, from: data)
        else { return }

        advancedExpanded = state.advancedExpanded
        reverbPreset = state.reverbPreset
        reverbWetDry = state.reverbWetDry
        delayEnabled = state.delayEnabled
        delayTime = state.delayTime
        delayFeedback = state.delayFeedback
        delayAdvanced = state.delayAdvanced
        delayLowPassCutoff = state.delayLowPassCutoff
        delayWetDry = state.delayWetDry

        // Guard against an out-of-range feedback value stored when advanced mode is off
        if !delayAdvanced {
            if delayFeedback > 60 { delayFeedback = 60 }
            if delayFeedback < 0 { delayFeedback = 0 }
        }
    }

    private var saveDebouncer: Timer?

    /// Schedules a debounced disk write of the current audio effects state.
    func save() {
        hasPendingSave = true
        saveDebouncer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                self?.performSave()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        saveDebouncer = timer
    }

    /// Immediately flushes any pending debounced save to disk (called on app background/exit).
    func flushPendingSave() {
        guard hasPendingSave || saveDebouncer != nil else { return }
        performSave()
    }

    /// Synchronously writes the current audio effects state to `audio_effects.json`.
    func performSave() {
        saveDebouncer?.invalidate()
        saveDebouncer = nil
        hasPendingSave = false
        let state = AudioEffectsState(
            advancedExpanded: advancedExpanded,
            reverbPreset: reverbPreset,
            reverbWetDry: reverbWetDry,
            delayEnabled: delayEnabled,
            delayTime: delayTime,
            delayFeedback: delayFeedback,
            delayAdvanced: delayAdvanced,
            delayLowPassCutoff: delayLowPassCutoff,
            delayWetDry: delayWetDry
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomicWrite)
    }

    /// Resets all reverb and delay parameters back to default values.
    func reset() {
        isLoading = true
        advancedExpanded = false
        reverbPreset = "off"
        reverbWetDry = 0
        delayEnabled = false
        delayTime = 0.2
        delayFeedback = 20
        delayAdvanced = false
        delayLowPassCutoff = 8000
        delayWetDry = 20
        isLoading = false
        performSave()
        notify()
    }
}
