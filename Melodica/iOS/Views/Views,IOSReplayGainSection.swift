// Views,IOSReplayGainSection.swift
// ReplayGain mode selector and automatic volume leveling toggle for the iOS audio settings sheet.

#if os(iOS)
import SwiftUI

/// Settings section allowing users to choose ReplayGain mode (Off, Track, Album) and toggle EBU R128 auto volume leveling.
struct IOSReplayGainSection: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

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

    var body: some View {
        Section(
            header: Text(LocalizedStringKey("replaygain")),
            footer: Text(NSLocalizedString("auto_volume_leveling_disclaimer", comment: ""))
        ) {
            // Mode Picker (Off, Track, Album)
            VStack(alignment: .leading, spacing: 8) {
                Picker(LocalizedStringKey("replaygain"), selection: Binding(
                    get: { settings.rgMode },
                    set: { settings.setRGMode($0) }
                )) {
                    Text(modeName("off")).tag("off")
                    Text(modeName("track")).tag("track")
                    Text(modeName("album")).tag("album")
                }
                .pickerStyle(.segmented)

                if !rgDescription.isEmpty {
                    Text(rgDescription)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 4)

            // Auto Volume Leveling Toggle
            Toggle(isOn: Binding(
                get: { settings.autoVolumeLevelingEnabled },
                set: { settings.setAutoVolumeLevelingEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("auto_volume_leveling"))
                        .font(.system(size: 15))
                }
            }
            .tint(theme.accentColor)
        }
    }
}
#endif
