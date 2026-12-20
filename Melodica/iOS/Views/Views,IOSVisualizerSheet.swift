// Views,IOSVisualizerSheet.swift
// Visualizer configuration sheet for iOS Now Playing supporting Spectrum, Waveform, and Circular modes.

#if os(iOS)
import SwiftUI

/// Modal sheet for selecting the active audio visualization mode and tuning its sensitivity, FPS, and caching options.
struct IOSVisualizerSheet: View {
    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    let circularRanges: [(key: String, labelKey: String)] = [
        ("sub_bass", "circ_freq_sub_bass"),
        ("bass", "circ_freq_bass"),
        ("drums", "circ_freq_drums"),
        ("vocals", "circ_freq_vocals"),
        ("melody", "circ_freq_melody"),
        ("high_hats", "circ_freq_high_hats"),
        ("full", "circ_freq_full")
    ]

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Visualization Mode Selection
                Section(header: Text(LocalizedStringKey("visualization"))) {
                    modeRow(
                        title: LocalizedStringKey("vis_spectrum"),
                        systemImage: "chart.bar.fill",
                        mode: .spectrum
                    )
                    modeRow(
                        title: LocalizedStringKey("vis_waveform"),
                        systemImage: "waveform",
                        mode: .waveform
                    )
                    modeRow(
                        title: LocalizedStringKey("vis_circular"),
                        systemImage: "circle.circle",
                        mode: .circular
                    )
                }

                // MARK: - Spectrum Settings
                if visEngine.mode == .spectrum {
                    Section(header: Text(LocalizedStringKey("spectrum_settings_title"))) {
                        // Multiplier
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(LocalizedStringKey("spectrum_multiplier"))
                                Spacer()
                                Text("\(Int(settings.spectrumMultiplier))x")
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                                    .foregroundColor(theme.accentColor)
                            }
                            Slider(value: Binding(
                                get: { settings.spectrumMultiplier },
                                set: {
                                    settings.setSpectrumMultiplier($0)
                                    HapticFeedbackService.shared.sliderChanged()
                                }
                            ), in: 1...30, step: 1)
                            .tint(theme.accentColor)

                            Text(LocalizedStringKey("spectrum_multiplier_hint"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)

                        // Processing toggle
                        Toggle(isOn: Binding(
                            get: { settings.spectrumProcessingEnabled },
                            set: { settings.setSpectrumProcessing($0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey("spectrum_processing"))
                                Text(LocalizedStringKey("spectrum_processing_hint"))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .tint(theme.accentColor)

                        // Smooth Decay toggle
                        Toggle(isOn: Binding(
                            get: { settings.spectrumSmoothDecayEnabled },
                            set: { settings.setSpectrumSmoothDecay($0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey("spectrum_smooth_decay"))
                                Text(LocalizedStringKey("spectrum_smooth_decay_hint"))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .tint(theme.accentColor)

                        // FPS limit
                        VStack(alignment: .leading, spacing: 6) {
                            Text(LocalizedStringKey("spectrum_fps_limit"))
                                .font(.system(size: 14, weight: .medium))

                            Picker("", selection: Binding(
                                get: { settings.spectrumFPSLimit },
                                set: { settings.setSpectrumFPSLimit($0) }
                            )) {
                                Text("15").tag(15)
                                Text("30").tag(30)
                                Text("60").tag(60)
                                Text(LocalizedStringKey("spectrum_fps_unlimited")).tag(0)
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.vertical, 4)
                    }
                }

                // MARK: - Waveform Settings
                if visEngine.mode == .waveform {
                    Section(
                        header: Text(LocalizedStringKey("waveform_settings_title")),
                        footer: Text(LocalizedStringKey("waveform_cache_hint"))
                    ) {
                        Picker(LocalizedStringKey("waveform_cache"), selection: Binding(
                            get: { settings.waveformCacheMode },
                            set: { settings.setWaveformCacheMode($0) }
                        )) {
                            Text(LocalizedStringKey("cache_off")).tag("off")
                            Text(LocalizedStringKey("cache_passive")).tag("passive")
                            Text(LocalizedStringKey("cache_active")).tag("active")
                        }
                        .pickerStyle(.menu)
                    }
                }

                // MARK: - Circular Settings
                if visEngine.mode == .circular {
                    Section(header: Text(LocalizedStringKey("circular_settings_title"))) {
                        // Sensitivity
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(LocalizedStringKey("circ_sensitivity"))
                                Spacer()
                                Text((settings.circularSensitivity / 100).formatted(.percent.precision(.fractionLength(0))))
                                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                                    .foregroundColor(theme.accentColor)
                            }
                            Slider(value: Binding(
                                get: { settings.circularSensitivity },
                                set: {
                                    settings.setCircularSensitivity($0)
                                    HapticFeedbackService.shared.sliderChanged()
                                }
                            ), in: 1...100, step: 1)
                            .tint(theme.accentColor)

                            Text(LocalizedStringKey("circ_sensitivity_hint"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)

                        // Frequency React To
                        VStack(alignment: .leading, spacing: 6) {
                            Text(LocalizedStringKey("circ_react_to"))
                                .font(.system(size: 14, weight: .medium))

                            Picker("", selection: Binding(
                                get: { settings.circularFrequencyRange },
                                set: { settings.setCircularFrequencyRange($0) }
                            )) {
                                ForEach(circularRanges, id: \.key) { range in
                                    Text(LocalizedStringKey(range.labelKey)).tag(range.key)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        .padding(.vertical, 4)
                    }
                }

                // MARK: - Reset
                Section {
                    Button(role: .destructive) {
                        resetAll()
                    } label: {
                        HStack {
                            Image(systemName: "arrow.counterclockwise")
                            Text(LocalizedStringKey("reset"))
                        }
                    }
                }
            }
            .navigationTitle(LocalizedStringKey("visualization"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey("done")) {
                        dismiss()
                    }
                    .foregroundColor(theme.accentColor)
                }
            }
        }
        .toggleStyle(.haptic)
    }

    private func modeRow(
        title: LocalizedStringKey,
        systemImage: String,
        mode: VisualizationEngine.VisualizationMode
    ) -> some View {
        let isSelected = visEngine.mode == mode
        return Button {
            HapticFeedbackService.shared.selection()
            if isSelected {
                visEngine.setMode(.off)
            } else {
                visEngine.setMode(mode)
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundColor(isSelected ? theme.accentColor : .secondary)
                    .frame(width: 28)

                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.primary)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(theme.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func resetAll() {
        visEngine.setMode(.off)
        settings.setSpectrumMultiplier(10.0)
        settings.setSpectrumProcessing(true)
        settings.setSpectrumSmoothDecay(true)
        settings.setSpectrumFPSLimit(60)
        settings.setWaveformCacheMode("off")
        settings.setCircularSensitivity(20.0)
        settings.setCircularFrequencyRange("sub_bass")
    }
}
#endif
