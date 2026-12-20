// Views,IOSSpatialAudioSection.swift
// Complete Spatial Audio configuration section for iOS matching macOS spatial controls.

#if os(iOS)
import SwiftUI

/// Form section providing toggles, algorithm/room pickers, and 3D positioning sliders for Spatial Audio.
struct IOSSpatialAudioSection: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        Section(
            header: Text(NSLocalizedString("spatial_audio", comment: "Spatial Audio")),
            footer: Text(NSLocalizedString("spatial_hint", comment: "Spatial Audio Hint"))
        ) {
            Toggle(NSLocalizedString("spatial_audio", comment: "Enable Spatial Audio"), isOn: Binding(
                get: { settings.spatialAudioEnabled },
                set: { settings.setSpatialAudioEnabled($0) }
            ))
            .tint(theme.accentColor)

            if settings.spatialAudioEnabled {
                Toggle(NSLocalizedString("spatial_stereo_speakers", comment: "Stereo Speakers"), isOn: Binding(
                    get: { settings.spatialStereoSpeakers },
                    set: { settings.setSpatialStereoSpeakers($0) }
                ))
                .tint(theme.accentColor)

                if settings.spatialStereoSpeakers {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(NSLocalizedString("spatial_speaker_spread", comment: "Speaker Spread"))
                                .font(.system(size: 14))
                            Spacer()
                            Text(String(format: "%.1f m", settings.spatialSpeakerSpread))
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(theme.accentColor)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(settings.spatialSpeakerSpread) },
                                set: { settings.setSpatialSpeakerSpread(Float($0)) }
                            ),
                            in: 0.5...10.0,
                            step: 0.5
                        )
                        .tint(theme.accentColor)
                    }
                    .padding(.vertical, 2)
                }

                Picker(NSLocalizedString("spatial_algorithm", comment: "Algorithm"), selection: Binding(
                    get: { settings.spatialAlgorithm == "hrtf" ? "hrtfHQ" : settings.spatialAlgorithm },
                    set: { settings.setSpatialAlgorithm($0) }
                )) {
                    Text(NSLocalizedString("spatial_hrtf_hq", comment: "HRTF HQ")).tag("hrtfHQ")
                    Text(NSLocalizedString("spatial_eq_power", comment: "Equal Power")).tag("equalPower")
                    Text(NSLocalizedString("spatial_spherical", comment: "Spherical")).tag("spherical")
                    Text(NSLocalizedString("spatial_soundfield", comment: "Sound Field")).tag("soundField")
                }

                Picker(NSLocalizedString("spatial_room_preset", comment: "Room Preset"), selection: Binding(
                    get: { settings.spatialRoomPreset },
                    set: { settings.setSpatialRoomPreset($0) }
                )) {
                    Text(NSLocalizedString("reverb_off", comment: "Off")).tag("off")
                    Text(NSLocalizedString("reverb_small_room", comment: "Small Room")).tag("smallRoom")
                    Text(NSLocalizedString("reverb_medium_room", comment: "Medium Room")).tag("mediumRoom")
                    Text(NSLocalizedString("reverb_large_room", comment: "Large Room")).tag("largeRoom")
                    Text(NSLocalizedString("reverb_medium_hall", comment: "Medium Hall")).tag("mediumHall")
                    Text(NSLocalizedString("reverb_large_hall", comment: "Large Hall")).tag("largeHall")
                    Text(NSLocalizedString("reverb_cathedral", comment: "Cathedral")).tag("cathedral")
                    Text(NSLocalizedString("reverb_plate", comment: "Plate")).tag("plate")
                }

                if settings.spatialRoomPreset != "off" {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(NSLocalizedString("spatial_reverb_blend", comment: "Reverb Blend"))
                                .font(.system(size: 14))
                            Spacer()
                            Text("\(Int(settings.spatialReverbBlend))%")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(theme.accentColor)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(settings.spatialReverbBlend) },
                                set: { settings.setSpatialReverbBlend(Float($0)) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                        .tint(theme.accentColor)
                    }
                    .padding(.vertical, 2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_distance", comment: "Distance"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%.1f m", settings.spatialDistance))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialDistance) },
                            set: { settings.setSpatialDistance(Float($0)) }
                        ),
                        in: 0.5...25.0,
                        step: 0.5
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_pan", comment: "Pan"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%+.1f m", settings.spatialPan))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialPan) },
                            set: { settings.setSpatialPan(Float($0)) }
                        ),
                        in: -10.0...10.0,
                        step: 0.5
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_elevation", comment: "Elevation"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%+.1f m", settings.spatialElevation))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialElevation) },
                            set: { settings.setSpatialElevation(Float($0)) }
                        ),
                        in: -5.0...5.0,
                        step: 0.5
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_obstruction", comment: "Obstruction"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%.0f dB", settings.spatialObstruction))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialObstruction) },
                            set: { settings.setSpatialObstruction(Float($0)) }
                        ),
                        in: -40.0...0.0,
                        step: 1.0
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_occlusion", comment: "Occlusion"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%.0f dB", settings.spatialOcclusion))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialOcclusion) },
                            set: { settings.setSpatialOcclusion(Float($0)) }
                        ),
                        in: -40.0...0.0,
                        step: 1.0
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NSLocalizedString("spatial_rolloff", comment: "Rolloff"))
                            .font(.system(size: 14))
                        Spacer()
                        Text(String(format: "%.1f", settings.spatialRolloff))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settings.spatialRolloff) },
                            set: { settings.setSpatialRolloff(Float($0)) }
                        ),
                        in: 0.0...2.0,
                        step: 0.1
                    )
                    .tint(theme.accentColor)
                }
                .padding(.vertical, 2)

                Button(action: {
                    settings.resetSpatialSettings()
                }) {
                    Text(NSLocalizedString("spatial_reset", comment: "Reset Spatial Settings"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(theme.accentColor)
                }
            }
        }
    }
}
#endif
