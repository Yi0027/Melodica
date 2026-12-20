// Views,WatchAudioControlsView.swift
// Apple Watch DSP and sound configuration screen controlling iPhone EQ presets, Spatial Audio, transitions, and ReplayGain.

import SwiftUI

/// Controls iPhone sound DSP features remotely from Apple Watch.
struct WatchAudioControlsView: View {
    @ObservedObject var client: WatchSessionClient

    var body: some View {
        NavigationStack {
            List {
                // 1. Equalizer Toggle & Presets
                Section(header: Text(LocalizedStringKey("equalizer"))) {
                    Toggle(isOn: Binding(
                        get: { client.state.eqEnabled },
                        set: { client.setEqualizerEnabled($0) }
                    )) {
                        Text(LocalizedStringKey("enable_equalizer"))
                            .font(.system(size: 14, weight: .medium))
                    }
                    .tint(client.accentColor)

                    Button {
                        client.selectEQPreset(id: nil)
                    } label: {
                        HStack {
                            Text(LocalizedStringKey("watch_eq_flat"))
                                .font(.system(size: 14))
                            Spacer()
                            if client.state.activeEQPresetID == nil && !client.state.eqEnabled {
                                Image(systemName: "checkmark")
                                    .foregroundColor(client.accentColor)
                            }
                        }
                    }

                    ForEach(client.state.eqPresets) { preset in
                        Button {
                            client.selectEQPreset(id: preset.id)
                        } label: {
                            HStack {
                                Text(preset.name)
                                    .font(.system(size: 14))
                                    .lineLimit(1)
                                Spacer()
                                if client.state.eqEnabled && client.state.activeEQPresetID == preset.id {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(client.accentColor)
                                }
                            }
                        }
                    }
                }

                // 2. Spatial Audio
                Section(header: Text(LocalizedStringKey("spatial_audio"))) {
                    Toggle(isOn: Binding(
                        get: { client.state.spatialEnabled },
                        set: { _ in client.toggleSpatialAudio() }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(LocalizedStringKey("spatial_audio"))
                                .font(.system(size: 14, weight: .medium))
                            Text(LocalizedStringKey("watch_spatial_subtitle"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(client.accentColor)
                }

                // 3. Transitions (Off / Gapless / Crossfade)
                Section(header: Text(LocalizedStringKey("transitions"))) {
                    selectionRow(
                        titleKey: "watch_off",
                        isSelected: client.state.transitionMode == "off"
                    ) {
                        client.setTransitionMode("off")
                    }

                    selectionRow(
                        titleKey: "gapless",
                        isSelected: client.state.transitionMode == "gapless"
                    ) {
                        client.setTransitionMode("gapless")
                    }

                    selectionRow(
                        titleKey: "crossfade",
                        isSelected: client.state.transitionMode == "crossfade"
                    ) {
                        client.setTransitionMode("crossfade")
                    }
                }

                // 4. ReplayGain (Off / Track / Album) + Auto Volume Leveling
                Section(header: Text(LocalizedStringKey("replaygain"))) {
                    selectionRow(
                        titleKey: "rg_off",
                        isSelected: client.state.rgMode == "off"
                    ) {
                        client.setReplayGainMode("off")
                    }

                    selectionRow(
                        titleKey: "rg_track",
                        isSelected: client.state.rgMode == "track"
                    ) {
                        client.setReplayGainMode("track")
                    }

                    selectionRow(
                        titleKey: "rg_album",
                        isSelected: client.state.rgMode == "album"
                    ) {
                        client.setReplayGainMode("album")
                    }

                    Toggle(isOn: Binding(
                        get: { client.state.autoVolumeLevelingEnabled },
                        set: { client.setAutoVolumeLeveling($0) }
                    )) {
                        Text(LocalizedStringKey("auto_volume_leveling"))
                            .font(.system(size: 14))
                    }
                    .tint(client.accentColor)
                }
            }
            .navigationTitle(Text(LocalizedStringKey("watch_audio_dsp")).foregroundColor(client.accentColor))
        }
        .tint(client.accentColor)
    }

    private func selectionRow(titleKey: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(LocalizedStringKey(titleKey))
                    .font(.system(size: 14))
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(client.accentColor)
                }
            }
        }
    }
}
