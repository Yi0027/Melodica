//
//  LiquidGlass,LiquidGlassEqualizerView.swift
//  Liquid Glass sound settings sheet including multi-band equalizer, presets, audio effects, gapless, crossfade, and ReplayGain.
//

#if os(macOS)
import SwiftUI

/// Sound configuration sheet styled for Liquid Glass on macOS.
struct LiquidGlassEqualizerView: View {
    @ObservedObject var eqManager = EqualizerManager.shared
    @ObservedObject var settings = SettingsManager.shared
    @Environment(\.dismiss) var dismiss
    var onClose: (() -> Void)? = nil
    
    private var systemAccent: Color { Color(nsColor: NSColor.controlAccentColor) }
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(LocalizedStringKey("sound"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.primary)
                Spacer()
                Button(LocalizedStringKey("reset")) {
                    settings.resetAllSoundSettings()
                }
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .buttonStyle(.plain)
            }
            .padding(16)
            
            Divider()
                .overlay(systemAccent.opacity(0.2))
            
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if settings.directModeEnabled {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform.path")
                                .font(.system(size: 11))
                                .foregroundColor(systemAccent)
                            Text(LocalizedStringKey("audio_direct_bypass_notice"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary.opacity(0.85))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(systemAccent.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    // Equalizer
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(LocalizedStringKey("equalizer"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Toggle("", isOn: $eqManager.isEnabled)
                                .toggleStyle(.switch)
                                .tint(systemAccent)
                                .labelsHidden()
                                .onChange(of: eqManager.isEnabled) {
                                    eqManager.save()
                                    NotificationCenter.default.post(name: .eqDidChange, object: nil)
                                }
                        }
                        HStack(alignment: .bottom, spacing: 16) {
                            ForEach($eqManager.bands) { $band in
                                VStack(spacing: 6) {
                                    Text(String(format: "%+.0f", band.gain))
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(.secondary.opacity(0.6))
                                    Slider(value: $band.gain, in: -12...12)
                                        .frame(width: 140, height: 20)
                                        .rotationEffect(.degrees(-90))
                                        .frame(width: 20, height: 140)
                                        .tint(systemAccent)
                                    Text(band.label)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .onChange(of: band.gain) {
                                    eqManager.saveDebounced()
                                    EQPresetManager.shared.syncActivePresetState()
                                    NotificationCenter.default.post(name: .eqDidChange, object: nil)
                                }
                            }
                        }
                    }
                    .opacity(settings.directModeEnabled ? 0.55 : 1.0)
                    
                    LiquidGlassEQPresetSection()
                        .opacity(settings.directModeEnabled ? 0.55 : 1.0)

                    Divider()
                        .overlay(systemAccent.opacity(0.15))

                    LiquidGlassAudioEffectsSection()
                        .opacity(settings.directModeEnabled ? 0.55 : 1.0)

                    Divider()
                        .overlay(systemAccent.opacity(0.15))

                    AudioOutputSectionView(style: .liquidGlass)

                    Divider()
                        .overlay(systemAccent.opacity(0.15))

                    // Gapless
                    
                    // Gapless
                    HStack {
                        Text(LocalizedStringKey("gapless"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(LocalizedStringKey("gapless_enable"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Toggle("", isOn: Binding(get: { settings.gaplessEnabled }, set: { settings.setGapless(enabled: $0) }))
                            .toggleStyle(.switch)
                            .tint(systemAccent)
                            .labelsHidden()
                    }
                    
                    Divider()
                        .overlay(systemAccent.opacity(0.15))
                    
                    // Crossfade
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(LocalizedStringKey("crossfade"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Text(LocalizedStringKey("crossfade_enable"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Toggle("", isOn: Binding(get: { settings.crossfadeEnabled }, set: { settings.setCrossfade(enabled: $0) }))
                                .toggleStyle(.switch)
                                .tint(systemAccent)
                                .labelsHidden()
                        }
                        if settings.crossfadeEnabled {
                            HStack(spacing: 12) {
                                Text(String(format: NSLocalizedString("crossfade_duration_value", comment: ""), Int(settings.crossfadeDuration)))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .frame(width: 120, alignment: .leading)
                                Slider(value: Binding(get: { settings.crossfadeDuration }, set: { settings.setCrossfadeDuration($0) }), in: 1...20, step: 1)
                                    .tint(systemAccent)
                            }
                            Text(LocalizedStringKey("crossfade_hint"))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                    }
                    .opacity(settings.directModeEnabled ? 0.55 : 1.0)
                    
                    Divider()
                        .overlay(systemAccent.opacity(0.15))
                    
                    // Silence Skip
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(LocalizedStringKey("silence_skip"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer()
                            Text(LocalizedStringKey("silence_skip_enable"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Toggle("", isOn: Binding(get: { settings.silenceSkipEnabled }, set: { settings.setSilenceSkip(enabled: $0) }))
                                .toggleStyle(.switch)
                                .tint(systemAccent)
                                .labelsHidden()
                        }
                        if settings.silenceSkipEnabled {
                            HStack(spacing: 12) {
                                Text(String(format: NSLocalizedString("silence_threshold_value", comment: ""), Int(settings.silenceSkipThreshold)))
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .frame(width: 120, alignment: .leading)
                                Slider(value: Binding(get: { settings.silenceSkipThreshold }, set: { settings.setSilenceSkipThreshold($0) }), in: (-80)...(-20), step: 1)
                                    .tint(systemAccent)
                            }
                            Text(LocalizedStringKey("silence_skip_hint"))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                    }
                    
                    Divider()
                        .overlay(systemAccent.opacity(0.15))
                    
                    // ReplayGain Mode
                    VStack(alignment: .leading, spacing: 12) {
                        Text("ReplayGain")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                        
                        HStack(spacing: 16) {
                            ForEach(["off", "track", "album"], id: \.self) { mode in
                                Button(action: { settings.setRGMode(mode) }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: settings.rgMode == mode ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                        Text(modeName(mode))
                                            .font(.system(size: 12))
                                    }
                                    .foregroundColor(settings.rgMode == mode ? systemAccent : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        
                        Text(rgDescription)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary.opacity(0.5))
                        
                        HStack(spacing: 6) {
                            Button(action: {
                                settings.setAutoVolumeLevelingEnabled(!settings.autoVolumeLevelingEnabled)
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: settings.autoVolumeLevelingEnabled ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 13))
                                        .foregroundColor(settings.autoVolumeLevelingEnabled ? systemAccent : .secondary.opacity(0.7))
                                    Text(LocalizedStringKey("auto_volume_leveling"))
                                        .font(.system(size: 12))
                                        .foregroundColor(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                            
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary.opacity(0.7))
                                .help(NSLocalizedString("auto_volume_leveling_disclaimer", comment: ""))
                        }
                        .padding(.top, 4)
                    }
                    .opacity(settings.directModeEnabled ? 0.55 : 1.0)
                }
                .padding(16)
            }
            
            Divider()
                .overlay(systemAccent.opacity(0.2))
            
            Button {
                if let onClose { onClose() } else { dismiss() }
            } label: {
                Text(LocalizedStringKey("done"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(systemAccent)
                    .frame(maxWidth: .infinity).frame(height: 40).contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity)
            .background(Color.clear)
            .buttonStyle(.plain)
        }
        .frame(width: 520, height: 620)
    }
    
    private func modeName(_ mode: String) -> String {
        switch mode {
        case "off": return NSLocalizedString("rg_off", comment: "")
        case "track": return NSLocalizedString("rg_track", comment: "")
        case "album": return NSLocalizedString("rg_album", comment: "")
        default: return mode
        }
    }
    
    private var rgDescription: String {
        switch settings.rgMode {
        case "off": return NSLocalizedString("rg_off_desc", comment: "")
        case "track": return NSLocalizedString("rg_track_desc", comment: "")
        case "album": return NSLocalizedString("rg_album_desc", comment: "")
        default: return ""
        }
    }
}

#endif
