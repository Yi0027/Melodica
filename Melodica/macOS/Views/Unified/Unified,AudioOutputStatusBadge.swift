//
//  Unified,AudioOutputStatusBadge.swift
//  Compact clickable status pill shown in macOS player bars when Hog Mode, Direct Mode, Auto Sample Rate, or a dedicated DAC is active.
//

#if os(macOS)
import AppKit
import SwiftUI

/// Compact player bar pill displaying active hardware sample rate, Hog Mode, and Direct Mode status.
struct AudioOutputStatusBadge: View {
    let style: AudioOutputSectionStyle
    let onTap: () -> Void

    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var hardware = AudioHardwareManager.shared

    static func shouldShow(settings: SettingsManager) -> Bool {
        settings.hogModeEnabled ||
        settings.directModeEnabled ||
        settings.autoSampleRateEnabled
    }

    private var dotColor: Color {
        if hardware.selectedDeviceOfflineUID != nil {
            return .orange
        }
        if settings.hogModeEnabled {
            switch hardware.hogModeState {
            case .active:
                return .green
            case .unsupported, .busyByAnotherApp:
                return .orange
            case .failed:
                return .red
            case .armedWaitingForPlayback, .inactive:
                return style == .standard ? settings.accent : Color.accentColor
            }
        }
        return style == .standard ? settings.accent : Color.accentColor
    }

    private var labelText: String {
        var parts: [String] = []
        if hardware.activeHardwareSampleRate > 0 {
            let hz = hardware.activeHardwareSampleRate
            let khz = hz / 1000.0
            let rateShort = abs(khz - khz.rounded()) < 0.05
                ? String(format: "%.0fk", khz.rounded())
                : String(format: "%.1fk", khz)
            parts.append(rateShort)
        }
        if settings.hogModeEnabled {
            parts.append("HOG")
        }
        if settings.directModeEnabled {
            parts.append("DIRECT")
        }
        if parts.isEmpty {
            return "DAC"
        }
        return parts.joined(separator: " · ")
    }

    private var tooltipText: String {
        var lines: [String] = []
        if !hardware.activeDeviceName.isEmpty {
            lines.append("\(NSLocalizedString("audio_output_device", comment: "")): \(hardware.activeDeviceName)")
        }
        if hardware.activeHardwareSampleRate > 0 {
            lines.append("Sample Rate: \(AudioHardwareManager.formatSampleRate(hardware.activeHardwareSampleRate))")
        }
        if settings.hogModeEnabled {
            let status: String
            switch hardware.hogModeState {
            case .active:
                status = NSLocalizedString("audio_hog_status_active", comment: "")
            case .armedWaitingForPlayback:
                status = NSLocalizedString("audio_hog_status_armed", comment: "")
            case .unsupported(let reason):
                status = reason
            case .busyByAnotherApp(let pid):
                status = String(format: NSLocalizedString("audio_hog_status_busy", comment: ""), Int(pid))
            case .failed(let code):
                status = String(format: NSLocalizedString("audio_hog_status_failed", comment: ""), Int(code))
            case .inactive:
                status = NSLocalizedString("audio_hog_status_armed", comment: "")
            }
            lines.append("\(NSLocalizedString("audio_hog_mode", comment: "")): \(status)")
        }
        if settings.directModeEnabled {
            lines.append("\(NSLocalizedString("audio_direct_mode", comment: "")): ON")
        }
        return lines.joined(separator: "\n")
    }

    private var textColor: Color {
        switch style {
        case .standard: return settings.textMain.opacity(0.9)
        case .liquidGlass: return .primary.opacity(0.85)
        }
    }

    private var pillBackground: Color {
        switch style {
        case .standard: return Color.white.opacity(0.08)
        case .liquidGlass: return Color.primary.opacity(0.08)
        }
    }

    var body: some View {
        if Self.shouldShow(settings: settings) {
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                BadgeScrollingLabel(
                    text: labelText,
                    font: .system(size: 9.5, weight: .semibold, design: .monospaced),
                    color: textColor
                )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(pillBackground)
            .clipShape(Capsule())
            .contentShape(Capsule())
            .onTapGesture(perform: onTap)
            .accessibilityAddTraits(.isButton)
            .help(tooltipText)
        }
    }
}

private struct BadgeScrollingLabel: View {
    let text: String
    let font: Font
    let color: Color
    var maxWidth: CGFloat = 52
    var speed: Double = 22
    var gap: CGFloat = 18

    private var textWidth: CGFloat {
        guard !text.isEmpty else { return 0 }
        let nsFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: nsFont]).width)
    }

    var body: some View {
        let visibleWidth = textWidth > 0 ? min(textWidth, maxWidth) : maxWidth
        let needsScroll = (textWidth - visibleWidth) > 0.5

        Group {
            if needsScroll {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    let totalDistance = Double(max(textWidth + gap, 1))
                    let phase = (context.date.timeIntervalSinceReferenceDate * speed)
                        .truncatingRemainder(dividingBy: totalDistance)
                    let currentOffset = -CGFloat(phase)

                    HStack(spacing: gap) {
                        Text(text)
                            .font(font)
                            .foregroundColor(color)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        Text(text)
                            .font(font)
                            .foregroundColor(color)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .offset(x: currentOffset)
                    .frame(width: visibleWidth, height: 13, alignment: .leading)
                    .clipped()
                }
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(
                            colors: [Color.clear, Color.black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 5)

                        Rectangle().fill(Color.black)

                        LinearGradient(
                            colors: [Color.black, Color.clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 7)
                    }
                )
            } else {
                Text(text)
                    .font(font)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: visibleWidth, height: 13, alignment: .leading)
            }
        }
        .frame(width: visibleWidth, height: 13, alignment: .leading)
        .clipped()
        .allowsHitTesting(false)
    }
}
#endif
