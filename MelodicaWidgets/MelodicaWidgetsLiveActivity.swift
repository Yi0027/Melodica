// MelodicaWidgetsLiveActivity.swift
// Audiophile Companion Live Activity widget rendering Lock Screen and Dynamic Island playback views.

import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Dedicated Button Style to prevent size increase on tap

/// Button style thatdims opacity on press without scaling the button frame inside Live Activities.
private struct LiveActivityNoScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .scaleEffect(1.0)
    }
}

/// Widget configuration defining Melodica's Lock Screen banner and Dynamic Island regions.
struct MelodicaWidgetsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MelodicaLiveActivityAttributes.self) { context in
            LockScreenCompanionLiveActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // Expanded Dynamic Island
                DynamicIslandExpandedRegion(.leading) {
                    artworkThumbnail(
                        data: context.state.artworkData,
                        size: 44,
                        cornerRadius: 8,
                        accentColor: Color(hexString: context.state.accentHex)
                    )
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.islandShowsSpecs {
                        VStack(alignment: .trailing, spacing: 3) {
                            if !context.state.audioFormat.isEmpty {
                                Text(context.state.audioFormat)
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.12))
                                    .clipShape(Capsule())
                                    .foregroundColor(.white)
                            }
                            if !context.state.replayGainText.isEmpty {
                                Text(context.state.replayGainText)
                                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color(hexString: context.state.accentHex).opacity(0.2))
                                    .clipShape(Capsule())
                                    .foregroundColor(Color(hexString: context.state.accentHex))
                            }
                        }
                        .padding(.trailing, 4)
                    }
                }

                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.title)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .foregroundColor(.white)

                        Text(context.state.artist)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .foregroundColor(.white.opacity(0.7))
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        if context.state.islandShowsWaveform && context.state.showsWaveform {
                            waveformBarsView(
                                samples: context.state.waveformSamples,
                                accentColor: Color(hexString: context.state.accentHex)
                            )
                        }

                        // Playback Controls for Expanded Dynamic Island
                        if context.state.islandShowsControls {
                            HStack(spacing: 28) {
                                Button(intent: SkipPreviousIntent()) {
                                    Image(systemName: "backward.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(LiveActivityNoScaleButtonStyle())

                                Button(intent: TogglePlayPauseIntent()) {
                                    Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 20, weight: .bold))
                                        .foregroundColor(Color(hexString: context.state.accentHex))
                                }
                                .buttonStyle(LiveActivityNoScaleButtonStyle())

                                Button(intent: SkipNextIntent()) {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(LiveActivityNoScaleButtonStyle())
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                artworkThumbnail(
                    data: context.state.artworkData,
                    size: 20,
                    cornerRadius: 4,
                    accentColor: Color(hexString: context.state.accentHex)
                )
            } compactTrailing: {
                if context.state.islandShowsTrailingBars {
                    HStack(spacing: 1.5) {
                        let accent = Color(hexString: context.state.accentHex)
                        ForEach(0..<4, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(accent)
                                .frame(width: 2, height: CGFloat(6 + (i % 3) * 4))
                        }
                    }
                }
            } minimal: {
                Image(systemName: "music.note")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(hexString: context.state.accentHex))
            }
            .keylineTint(Color(hexString: context.state.accentHex))
        }
    }
}

// MARK: - Lock Screen Audiophile Companion View
// On iOS Lock Screen, the native player handles Title, Cover Art, Play/Pause/Scrubbing.
// Melodica's Live Activity provides audiophile companions: Hi-Res specs, ReplayGain, DSP controls, and Real Audio Waveform.

private struct LockScreenCompanionLiveActivityView: View {
    let state: MelodicaLiveActivityAttributes.ContentState

    private var accentColor: Color {
        Color(hexString: state.accentHex)
    }

    var body: some View {
        VStack(spacing: 8) {
            // Row 1: Audiophile Specs + Quick DSP Action Toggles (Fixed sizes, color changes only)
            HStack(alignment: .center, spacing: 6) {
                // Audiophile Badges
                if state.showsSpecs && !state.audioFormat.isEmpty {
                    Text(state.audioFormat)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                        .foregroundColor(.white)
                }

                if state.showsSpecs && !state.replayGainText.isEmpty {
                    Text(state.replayGainText)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(accentColor.opacity(0.18))
                        .clipShape(Capsule())
                        .foregroundColor(accentColor)
                }

                Spacer(minLength: 4)

                // Audiophile DSP Controls
                if state.showsEQ {
                    let isEQActive = state.eqPresetName != "Flat" && state.eqPresetName != "Off"
                    Button(intent: CycleEQPresetIntent()) {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("EQ")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isEQActive ? accentColor : Color.white.opacity(0.12))
                        .clipShape(Capsule())
                        .foregroundColor(.white)
                    }
                    .buttonStyle(LiveActivityNoScaleButtonStyle())
                }

                if state.showsSpatial {
                    let isSpatialActive = state.spatialAlgorithm != "Off"
                    Button(intent: ToggleSpatialAudioIntent()) {
                        HStack(spacing: 3) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Spatial")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isSpatialActive ? accentColor : Color.white.opacity(0.12))
                        .clipShape(Capsule())
                        .foregroundColor(.white)
                    }
                    .buttonStyle(LiveActivityNoScaleButtonStyle())
                }

                if state.showsCrossfade || state.showsGapless {
                    let isTransitionActive = state.isCrossfadeEnabled || state.isGaplessEnabled
                    Button(intent: ToggleCrossfadeIntent()) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.swap")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Fade")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isTransitionActive ? accentColor : Color.white.opacity(0.12))
                        .clipShape(Capsule())
                        .foregroundColor(.white)
                    }
                    .buttonStyle(LiveActivityNoScaleButtonStyle())
                }

                if state.showsFavorite {
                    Button(intent: ToggleFavoriteIntent()) {
                        Image(systemName: state.isFavorite ? "star.fill" : "star")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(state.isFavorite ? accentColor : Color.white.opacity(0.12))
                            .clipShape(Capsule())
                            .foregroundColor(.white)
                    }
                    .buttonStyle(LiveActivityNoScaleButtonStyle())
                }
            }

            // Real Audio Waveform Track across full width
            if state.showsWaveform {
                waveformBarsView(
                    samples: state.waveformSamples,
                    accentColor: accentColor
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

// MARK: - Full Width Waveform Component

@ViewBuilder
fileprivate func waveformBarsView(samples: [Float], accentColor: Color) -> some View {
    let defaultSamples: [Float] = [
        0.2, 0.4, 0.7, 0.5, 0.8, 1.0, 0.6, 0.4, 0.7, 0.9, 0.5, 0.3,
        0.6, 0.8, 0.5, 0.7, 0.9, 0.6, 0.4, 0.7, 0.8, 0.5, 0.3, 0.6,
        0.8, 0.6, 0.4, 0.2, 0.3, 0.5, 0.7, 0.4, 0.6, 0.8, 0.5, 0.3
    ]
    let activeSamples = samples.isEmpty ? defaultSamples : samples
    let count = activeSamples.count

    GeometryReader { geo in
        let totalSpacing = CGFloat(count - 1) * 2.0
        let barWidth = max(2.0, (geo.size.width - totalSpacing) / CGFloat(count))

        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let rawSample = CGFloat(activeSamples[index])
                let barHeight = max(4.0, rawSample * geo.size.height)

                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accentColor)
                    .frame(width: barWidth, height: min(barHeight, geo.size.height))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
    .frame(height: 22)
}

// MARK: - Reusable Formatting & Thumbnail Helpers

@ViewBuilder
fileprivate func artworkThumbnail(data: Data?, size: CGFloat, cornerRadius: CGFloat, accentColor: Color) -> some View {
    if let data = data, let uiImage = UIImage(data: data) {
        Image(uiImage: uiImage)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    } else {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.10))
            Image(systemName: "music.note")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundColor(accentColor)
        }
        .frame(width: size, height: size)
    }
}

fileprivate extension Color {
    init(hexString: String) {
        let clean = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&int)
        let r, g, b: UInt64
        switch clean.count {
        case 3:
            (r, g, b) = ((int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (255, 51, 102)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: 1
        )
    }
}
