// Views,IOSAudioSettingsSheet.swift
// Interactive Audio DSP sheet for iOS supporting Equalizer, Transitions, Reverb, Delay, and Spatial Audio.

#if os(iOS)
import SwiftUI

/// Presents the iOS audio configuration sheet with Equalizer, Transitions, Effects, and Spatial Audio tabs.
struct IOSAudioSettingsSheet: View {
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Int = 0
    @State private var showResetSoundAlert: Bool = false
    @State private var presetEditorRoute: IOSEQPresetEditorRoute? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(LocalizedStringKey("sound"), selection: $selectedTab) {
                    Text(LocalizedStringKey("equalizer")).tag(0)
                    Text(LocalizedStringKey("effects")).tag(1)
                    Text(LocalizedStringKey("spatial_audio")).tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .onChange(of: selectedTab) { _, _ in
                    HapticFeedbackService.shared.selection()
                }

                Divider()

                TabView(selection: $selectedTab) {
                    equalizerView.tag(0)
                    effectsView.tag(1)
                    spatialView.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .navigationTitle(LocalizedStringKey("sound"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringKey("reset"), role: .destructive) {
                        showResetSoundAlert = true
                    }
                    .foregroundColor(.red)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey("done")) {
                        dismiss()
                    }
                    .foregroundColor(theme.accentColor)
                }
            }
            .alert(LocalizedStringKey("reset_sound_confirm_title"), isPresented: $showResetSoundAlert) {
                Button(LocalizedStringKey("reset"), role: .destructive) {
                    settings.resetAllSoundSettings()
                    HapticFeedbackService.shared.notification(.warning)
                }
                Button(LocalizedStringKey("cancel"), role: .cancel) {}
            } message: {
                Text(LocalizedStringKey("reset_sound_confirm_message"))
            }
            .iosEQPresetEditorDestination(route: $presetEditorRoute)
        }
        .toggleStyle(.haptic)
    }

    // MARK: - Equalizer & Transitions

    private var equalizerView: some View {
        List {
            IOSReplayGainSection()
            IOSEqualizerBandsSection(presetEditorRoute: $presetEditorRoute)
            IOSTransitionsSection()
        }
    }

    // MARK: - Effects (Reverb, Delay)

    private var effectsView: some View {
        List {
            IOSAudioEffectsSections()
        }
    }

    // MARK: - Spatial Audio

    private var spatialView: some View {
        List {
            IOSSpatialAudioSection()
        }
    }
}
#endif
