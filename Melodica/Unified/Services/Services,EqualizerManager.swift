// Services,EqualizerManager.swift
// Manages the 10-band parametric equalizer state, band gains, and JSON persistence.

import Foundation
import Combine

/// Represents a single frequency band in the 10-band equalizer.
struct EqualizerBand: Codable, Identifiable {
    var id: Int { frequency }
    let frequency: Int
    let label: String
    var gain: Float

    init(frequency: Int, label: String, gain: Float) {
        self.frequency = frequency
        self.label = label
        self.gain = gain
    }
}

/// Codable container for all 10 equalizer band gains and the enabled toggle.
struct EqualizerState: Codable {
    var bands: [EqualizerBand]
    var isEnabled: Bool

    static let `default` = EqualizerState(
        bands: [
            EqualizerBand(frequency: 32,    label: "32",  gain: 0),
            EqualizerBand(frequency: 64,    label: "64",  gain: 0),
            EqualizerBand(frequency: 125,   label: "125", gain: 0),
            EqualizerBand(frequency: 250,   label: "250", gain: 0),
            EqualizerBand(frequency: 500,   label: "500", gain: 0),
            EqualizerBand(frequency: 1000,  label: "1K",  gain: 0),
            EqualizerBand(frequency: 2000,  label: "2K",  gain: 0),
            EqualizerBand(frequency: 4000,  label: "4K",  gain: 0),
            EqualizerBand(frequency: 8000,  label: "8K",  gain: 0),
            EqualizerBand(frequency: 16000, label: "16K", gain: 0)
        ],
        isEnabled: false
    )
}

/// Observable singleton publishing 10-band equalizer settings and persisting changes to disk.
class EqualizerManager: ObservableObject {
    static let shared = EqualizerManager()

    @Published var bands: [EqualizerBand] = EqualizerState.default.bands {
        didSet {
            if !isLoading {
                NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)
            }
        }
    }
    @Published var isEnabled: Bool = false {
        didSet {
            if !isLoading {
                save()
                NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)
            }
        }
    }

    private var isLoading = false
    private var saveTask: Task<Void, Never>?

    private init() {
        migrateFromUserDefaultsIfNeeded()
        load()
    }

    // MARK: - Storage

    private var stateURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("equalizer.json")
    }

    func load() {
        isLoading = true
        defer { isLoading = false }

        guard FileManager.default.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode(EqualizerState.self, from: data)
        else {
            return
        }
        bands = decoded.bands
        isEnabled = decoded.isEnabled
    }

    func save() {
        let state = EqualizerState(
            bands: bands,
            isEnabled: isEnabled
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomicWrite)
    }

    func saveDebounced() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled {
                self?.save()
            }
        }
    }

    func reset() {
        for i in 0..<bands.count {
            bands[i].gain = 0
        }
        isEnabled = false
        save()
        NotificationCenter.default.post(name: Notification.Name("eqDidChange"), object: nil)
    }

    // MARK: - Migration from UserDefaults

    private func migrateFromUserDefaultsIfNeeded() {
        if FileManager.default.fileExists(atPath: stateURL.path) { return }

        let defaults = UserDefaults.standard
        let bandsKey = "melodica_eq_bands"
        let enabledKey = "melodica_eq_enabled"

        var state = EqualizerState.default
        var migrated = false

        if let data = defaults.data(forKey: bandsKey),
           let decodedBands = try? JSONDecoder().decode([EqualizerBand].self, from: data) {
            state.bands = decodedBands
            migrated = true
        }
        if defaults.object(forKey: enabledKey) != nil {
            state.isEnabled = defaults.bool(forKey: enabledKey)
            migrated = true
        }

        guard migrated else { return }

        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomicWrite)
        }

        defaults.removeObject(forKey: bandsKey)
        defaults.removeObject(forKey: enabledKey)
    }
}
