// Views,IOSAudioSharedSections.swift
// Reusable iOS audio DSP sections shared between IOSAudioSettingsSheet and IOSSettingsView.

#if os(iOS)
import SwiftUI

/// Localized reverb preset catalog matching `AudioPlayerService` reverb identifiers.
enum IOSAudioPresetConstants {
    static let reverbPresets: [(id: String, key: String)] = [
        ("smallRoom", "reverb_small_room"),
        ("mediumRoom", "reverb_medium_room"),
        ("largeRoom", "reverb_large_room"),
        ("mediumHall", "reverb_medium_hall"),
        ("largeHall", "reverb_large_hall"),
        ("plate", "reverb_plate"),
        ("mediumChamber", "reverb_medium_chamber"),
        ("largeChamber", "reverb_large_chamber"),
        ("cathedral", "reverb_cathedral")
    ]
}

// MARK: - Equalizer & Bands Section

/// Shared 10-band parametric equalizer section with presets, always-visible sliders, and flat reset.
struct IOSEqualizerBandsSection: View {
    @Binding var presetEditorRoute: IOSEQPresetEditorRoute?

    @ObservedObject private var eqManager = EqualizerManager.shared
    @ObservedObject private var eqPresets = EQPresetManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        Section(header: Text(LocalizedStringKey("equalizer"))) {
            Toggle(LocalizedStringKey("enable_equalizer"), isOn: $eqManager.isEnabled)
                .tint(theme.accentColor)
                .onChange(of: eqManager.isEnabled) { _, _ in
                    eqManager.save()
                    NotificationCenter.default.post(name: .eqDidChange, object: nil)
                }
        }

        IOSEQPresetSection(editorRoute: $presetEditorRoute)

        Section(header: Text(LocalizedStringKey("frequency_bands_db"))) {
            VStack(spacing: 12) {
                ForEach(0..<eqManager.bands.count, id: \.self) { index in
                    let band = eqManager.bands[index]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(band.label)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            Spacer()
                            Text(String(format: "%+.1f dB", band.gain))
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(theme.accentColor)
                        }

                        Slider(
                            value: Binding(
                                get: { Double(eqManager.bands[index].gain) },
                                set: { newValue in
                                    eqManager.bands[index].gain = Float(newValue)
                                    eqManager.saveDebounced()
                                    eqPresets.syncActivePresetState()
                                    HapticFeedbackService.shared.sliderChanged()
                                    NotificationCenter.default.post(name: .eqDidChange, object: nil)
                                }
                            ),
                            in: -12.0...12.0,
                            step: 0.5
                        )
                        .tint(theme.accentColor)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.vertical, 4)
            .opacity(eqManager.isEnabled ? 1.0 : 0.45)
            .disabled(!eqManager.isEnabled)

            Button(role: .destructive) {
                eqManager.reset()
                eqPresets.activePresetID = nil
                eqPresets.syncActivePresetState()
                HapticFeedbackService.shared.notification(.warning)
            } label: {
                Text(LocalizedStringKey("reset_eq_flat"))
            }
            .opacity(eqManager.isEnabled ? 1.0 : 0.65)
        }
    }
}

// MARK: - Playback Transitions Section (Gapless, Crossfade, Silence Skip)

/// Shared gapless playback, crossfade duration (1–20s), and silence skip threshold (-80 to -20 dB) section.
struct IOSTransitionsSection: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        Section(header: Text(LocalizedStringKey("transitions"))) {
            Toggle(isOn: Binding(
                get: { settings.gaplessEnabled },
                set: { settings.setGapless(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("gapless"))
                        .font(.system(size: 15))
                    Text(LocalizedStringKey("gapless_enable"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .tint(theme.accentColor)

            Toggle(isOn: Binding(
                get: { settings.crossfadeEnabled },
                set: { settings.setCrossfade(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("crossfade"))
                        .font(.system(size: 15))
                    Text(LocalizedStringKey("crossfade_enable"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .tint(theme.accentColor)

            if settings.crossfadeEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(
                        format: NSLocalizedString("crossfade_duration_value", comment: ""),
                        Int(settings.crossfadeDuration.rounded())
                    ))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.accentColor)

                    Slider(
                        value: Binding(
                            get: { settings.crossfadeDuration },
                            set: {
                                settings.setCrossfadeDuration($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: 1.0...20.0,
                        step: 1.0
                    )
                    .tint(theme.accentColor)

                    Text(LocalizedStringKey("crossfade_hint"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

            Toggle(isOn: Binding(
                get: { settings.silenceSkipEnabled },
                set: { settings.setSilenceSkip(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("silence_skip"))
                        .font(.system(size: 15))
                    Text(LocalizedStringKey("silence_skip_enable"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .tint(theme.accentColor)

            if settings.silenceSkipEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(
                        format: NSLocalizedString("silence_threshold_value", comment: ""),
                        Int(settings.silenceSkipThreshold.rounded())
                    ))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.accentColor)

                    Slider(
                        value: Binding(
                            get: { settings.silenceSkipThreshold },
                            set: {
                                settings.setSilenceSkipThreshold($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: -80.0...(-20.0),
                        step: 1.0
                    )
                    .tint(theme.accentColor)

                    Text(LocalizedStringKey("silence_skip_hint"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

// MARK: - Audio Effects Sections (Reverb + Delay)

/// Shared reverb and delay DSP sections with immediate preset persistence, full-range feedback, and low-pass filter.
struct IOSAudioEffectsSections: View {
    @ObservedObject private var effectsManager = AudioEffectsManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        Section(header: Text(LocalizedStringKey("reverb"))) {
            Toggle(LocalizedStringKey("enable_reverb"), isOn: Binding(
                get: { effectsManager.reverbPreset != "off" },
                set: { on in
                    if on {
                        effectsManager.reverbPreset = settings.lastReverbPreset != "off" ? settings.lastReverbPreset : "mediumRoom"
                        if effectsManager.reverbWetDry <= 0 {
                            effectsManager.reverbWetDry = 25
                        }
                    } else {
                        if effectsManager.reverbPreset != "off" {
                            settings.setLastReverbPreset(effectsManager.reverbPreset)
                        }
                        effectsManager.reverbPreset = "off"
                    }
                }
            ))
            .tint(theme.accentColor)

            if effectsManager.reverbPreset != "off" {
                Picker(LocalizedStringKey("preset"), selection: $effectsManager.reverbPreset) {
                    ForEach(IOSAudioPresetConstants.reverbPresets, id: \.id) { item in
                        Text(LocalizedStringKey(item.key)).tag(item.id)
                    }
                }
                .onChange(of: effectsManager.reverbPreset) { _, newValue in
                    if newValue != "off" {
                        settings.setLastReverbPreset(newValue)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(LocalizedStringKey("amount"))
                        Spacer()
                        Text("\(Int(effectsManager.reverbWetDry))%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(effectsManager.reverbWetDry) },
                            set: {
                                effectsManager.reverbWetDry = Float($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    .tint(theme.accentColor)
                }
            }
        }

        Section(header: Text(LocalizedStringKey("delay"))) {
            Toggle(LocalizedStringKey("enable_delay"), isOn: $effectsManager.delayEnabled)
                .tint(theme.accentColor)

            if effectsManager.delayEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(LocalizedStringKey("delay_time"))
                        Spacer()
                        Text(String(format: "%.2f s", effectsManager.delayTime))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(effectsManager.delayTime) },
                            set: {
                                effectsManager.delayTime = Float($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: 0.05...2.0,
                        step: 0.05
                    )
                    .tint(theme.accentColor)
                }

                Toggle(isOn: $effectsManager.delayAdvanced) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LocalizedStringKey("advanced_short"))
                            .font(.system(size: 15))
                        Text(LocalizedStringKey("delay_feedback_advanced_hint"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                .tint(theme.accentColor)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(LocalizedStringKey("delay_feedback"))
                        Spacer()
                        Text("\(Int(effectsManager.delayFeedback))%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: {
                                let minVal = effectsManager.delayAdvanced ? -100.0 : 0.0
                                let maxVal = effectsManager.delayAdvanced ? 100.0 : 60.0
                                return min(max(Double(effectsManager.delayFeedback), minVal), maxVal)
                            },
                            set: {
                                effectsManager.delayFeedback = Float($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: effectsManager.delayAdvanced ? -100.0...100.0 : 0.0...60.0,
                        step: 1
                    )
                    .tint(theme.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(LocalizedStringKey("delay_lowpass"))
                        Spacer()
                        Text("\(Int(effectsManager.delayLowPassCutoff)) Hz")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(effectsManager.delayLowPassCutoff) },
                            set: {
                                effectsManager.delayLowPassCutoff = Float($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: 2000.0...12000.0,
                        step: 100.0
                    )
                    .tint(theme.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(LocalizedStringKey("amount"))
                        Spacer()
                        Text("\(Int(effectsManager.delayWetDry))%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(effectsManager.delayWetDry) },
                            set: {
                                effectsManager.delayWetDry = Float($0)
                                HapticFeedbackService.shared.sliderChanged()
                            }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    .tint(theme.accentColor)
                }
            }
        }
    }
}
#endif
