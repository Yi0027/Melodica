//
//  Unified,AudioOutputSectionView.swift
//  macOS audio hardware output section allowing DAC selection, Auto Sample Rate switching, Hog Mode, and Direct Mode.
//

#if os(macOS)
import CoreAudio
import SwiftUI

/// Visual styling variant matching Standard or Liquid Glass sound sheets.
enum AudioOutputSectionStyle {
    case standard
    case liquidGlass
}

/// Interactive settings section for configuring the CoreAudio output device, sample rate, Hog Mode, and Direct Mode.
struct AudioOutputSectionView: View {
    let style: AudioOutputSectionStyle

    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var hardware = AudioHardwareManager.shared
    @State private var isExpanded: Bool = false

    private var accentColor: Color {
        switch style {
        case .standard: return settings.accent
        case .liquidGlass: return Color(nsColor: NSColor.controlAccentColor)
        }
    }

    private var mainTextColor: Color {
        switch style {
        case .standard: return settings.textMain
        case .liquidGlass: return .primary
        }
    }

    private var mutedTextColor: Color {
        switch style {
        case .standard: return settings.textMuted
        case .liquidGlass: return .secondary
        }
    }

    private var surfaceFill: Color {
        switch style {
        case .standard: return settings.darkSurface.opacity(0.65)
        case .liquidGlass: return Color.primary.opacity(0.05)
        }
    }

    private var selectedDeviceBinding: Binding<String> {
        Binding(
            get: { settings.selectedAudioDeviceUID ?? "" },
            set: { newValue in
                settings.setSelectedAudioDeviceUID(newValue.isEmpty ? nil : newValue)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Collapsible header row
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(mutedTextColor)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))

                        Text(LocalizedStringKey("audio_audiophile_settings"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(mainTextColor)

                        if hardware.activeHardwareSampleRate > 0 {
                            Text(AudioHardwareManager.formatSampleRate(hardware.activeHardwareSampleRate))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(accentColor.opacity(0.14))
                                .clipShape(Capsule())
                        }

                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Button {
                        hardware.refreshDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(mutedTextColor)
                    }
                    .buttonStyle(.plain)
                    .help(NSLocalizedString("audio_output_refresh_devices", comment: ""))
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    // Output device picker
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(LocalizedStringKey("audio_output_device"))
                        .font(.system(size: 11.5))
                        .foregroundColor(mutedTextColor)

                    Spacer()

                    Picker("", selection: selectedDeviceBinding) {
                        Text(LocalizedStringKey("audio_output_system_default"))
                            .tag("")

                        ForEach(hardware.outputDevices) { dev in
                            Label("\(dev.name) (\(dev.transport.displayLabel))", systemImage: dev.transport.iconName)
                                .tag(dev.uid)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 290)
                }

                if hardware.selectedDeviceOfflineUID != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                        Text(
                            NSLocalizedString("audio_output_device_offline", comment: "")
                                .replacingOccurrences(of: "%%", with: "%")
                                .replacingOccurrences(
                                    of: "%@",
                                    with: hardware.activeDeviceName.isEmpty
                                        ? NSLocalizedString("audio_output_system_default", comment: "")
                                        : hardware.activeDeviceName
                                )
                        )
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                    }
                } else if settings.selectedAudioDeviceUID == nil && !hardware.activeDeviceName.isEmpty {
                    Text(hardware.activeDeviceName)
                        .font(.system(size: 10))
                        .foregroundColor(mutedTextColor.opacity(0.65))
                }
            }
            .padding(10)
            .background(surfaceFill)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // Auto Sample Rate Switching
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(LocalizedStringKey("audio_auto_sample_rate"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(mainTextColor)

                    Spacer()

                    if settings.autoSampleRateEnabled && hardware.activeTrackSampleRate > 0 && hardware.activeHardwareSampleRate > 0 {
                        Text("\(AudioHardwareManager.formatSampleRate(hardware.activeTrackSampleRate)) → \(AudioHardwareManager.formatSampleRate(hardware.activeHardwareSampleRate))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(mutedTextColor)
                    }

                    Toggle("", isOn: Binding(
                        get: { settings.autoSampleRateEnabled },
                        set: { settings.setAutoSampleRateEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .modifier(SwitchScaleModifier(style: style))
                    .tint(accentColor)
                    .labelsHidden()
                }

                Text(LocalizedStringKey("audio_auto_sample_rate_desc"))
                    .font(.system(size: 10))
                    .foregroundColor(mutedTextColor.opacity(0.65))
            }

            // Hog Mode (Exclusive Access)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(LocalizedStringKey("audio_hog_mode"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(mainTextColor)

                    if let pill = hogStatusInfo {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(pill.color)
                                .frame(width: 6, height: 6)
                            Text(pill.text)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(pill.color)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(pill.color.opacity(0.14))
                        .clipShape(Capsule())
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { settings.hogModeEnabled },
                        set: { settings.setHogModeEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .modifier(SwitchScaleModifier(style: style))
                    .tint(accentColor)
                    .labelsHidden()
                }

                Text(LocalizedStringKey("audio_hog_mode_desc"))
                    .font(.system(size: 10))
                    .foregroundColor(mutedTextColor.opacity(0.65))
            }

            // Direct Mode (Bit-Perfect DSP Bypass)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(LocalizedStringKey("audio_direct_mode"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(mainTextColor)

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { settings.directModeEnabled },
                        set: { settings.setDirectModeEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .modifier(SwitchScaleModifier(style: style))
                    .tint(accentColor)
                    .labelsHidden()
                }

                Text(LocalizedStringKey("audio_direct_mode_desc"))
                    .font(.system(size: 10))
                    .foregroundColor(mutedTextColor.opacity(0.65))

                if settings.directModeEnabled {
                    HStack(spacing: 5) {
                        switch hardware.activeVolumeMode {
                        case .directHardware(let deviceName):
                            Image(systemName: "speaker.wave.3.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.teal)
                            Text(
                                NSLocalizedString("audio_volume_mode_hardware", comment: "")
                                    .replacingOccurrences(of: "%%", with: "%")
                                    .replacingOccurrences(of: "%@", with: deviceName)
                            )
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.teal)
                        case .directSoftware, .standard:
                            Image(systemName: "slider.horizontal.below.rectangle")
                                .font(.system(size: 10))
                                .foregroundColor(mutedTextColor)
                            Text(LocalizedStringKey("audio_volume_mode_software_unity"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(mutedTextColor)
                        }
                    }
                    .padding(.top, 2)
                }
            }
                }
                .padding(.top, 2)
            }
        }
    }

    private var hogStatusInfo: (text: String, color: Color)? {
        guard settings.hogModeEnabled else { return nil }
        switch hardware.hogModeState {
        case .inactive:
            return nil
        case .armedWaitingForPlayback:
            return (NSLocalizedString("audio_hog_status_armed", comment: ""), mutedTextColor)
        case .active:
            return (NSLocalizedString("audio_hog_status_active", comment: ""), .green)
        case .unsupported(let reason):
            return (reason, .orange)
        case .busyByAnotherApp(let pid):
            return (String(format: NSLocalizedString("audio_hog_status_busy", comment: ""), Int(pid)), .orange)
        case .failed(let status):
            return (String(format: NSLocalizedString("audio_hog_status_failed", comment: ""), Int(status)), .red)
        }
    }
}

private struct SwitchScaleModifier: ViewModifier {
    let style: AudioOutputSectionStyle

    func body(content: Content) -> some View {
        switch style {
        case .standard:
            content.scaleEffect(0.9)
        case .liquidGlass:
            content
        }
    }
}
#endif
