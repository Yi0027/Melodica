// Views,WatchNowPlayingView.swift
// Primary Apple Watch Now Playing remote screen with blurred artwork backdrop, transport controls, seek scrubber, and Digital Crown volume.

import SwiftUI
import WatchKit

/// Displays the active track, artwork, transport buttons, live timeline progress, quick actions, and Digital Crown volume control on watchOS.
struct WatchNowPlayingView: View {
    @ObservedObject var client: WatchSessionClient

    @State private var crownVolume: Double = 0.5
    @State private var showSeekSheet: Bool = false
    @State private var seekFraction: Double = 0.0

    private var state: WatchPlayerStatePayload { client.state }

    private var repeatIconName: String {
        switch state.repeatMode {
        case "one": return "repeat.1"
        default: return "repeat"
        }
    }

    private var isRepeatActive: Bool {
        state.repeatMode != "off"
    }

    var body: some View {
        ZStack {
            backgroundLayer
                .ignoresSafeArea()

            VStack(spacing: 6) {
                // Connection / error status pill when disconnected or unable to start background playback
                if let bannerKey = client.statusBannerKey {
                    Text(LocalizedStringKey(bannerKey))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.85))
                        .clipShape(Capsule())
                } else if !client.isReachable && !state.hasTrack {
                    Text(LocalizedStringKey("watch_open_iphone_hint"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                // Header: Artwork + Track Metadata
                HStack(spacing: 8) {
                    artworkThumbnail
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        WatchMarqueeText(
                            text: state.hasTrack ? state.title : client.localized("not_playing"),
                            font: .system(size: 14, weight: .semibold),
                            color: .white
                        )

                        HStack(spacing: 4) {
                            WatchMarqueeText(
                                text: state.hasTrack
                                    ? (state.artist.isEmpty ? client.localized("unknown_artist") : state.artist)
                                    : "Melodica",
                                font: .system(size: 12),
                                color: .white.opacity(0.72)
                            )

                            if state.hasTrack && !state.audioFormat.isEmpty {
                                Text(state.audioFormat)
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(client.accentColor.opacity(0.65))
                                    .clipShape(Capsule())
                                    .layoutPriority(1)
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)

                Spacer(minLength: 2)

                // Transport Controls: Previous / Play-Pause / Next
                HStack(spacing: 14) {
                    Button {
                        client.skipPrevious()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(state.hasTrack ? .white : .white.opacity(0.35))
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.hasTrack)

                    Button {
                        client.togglePlayPause()
                    } label: {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(client.accentColor)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        client.skipNext()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(state.hasTrack ? .white : .white.opacity(0.35))
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.hasTrack)
                }

                Spacer(minLength: 2)

                // Live Progress Bar (tap to open Seek scrubber)
                Button {
                    guard state.duration > 0 else { return }
                    seekFraction = state.liveElapsedTime() / state.duration
                    showSeekSheet = true
                } label: {
                    TimelineView(.periodic(from: .now, by: state.isPlaying ? 1.0 : 15.0)) { context in
                        let elapsed = state.liveElapsedTime(at: context.date)
                        let fraction = state.duration > 0 ? min(max(elapsed / state.duration, 0), 1) : 0

                        VStack(spacing: 3) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.20))
                                        .frame(height: 4)

                                    Capsule()
                                        .fill(client.accentColor)
                                        .frame(width: geo.size.width * CGFloat(fraction), height: 4)
                                }
                            }
                            .frame(height: 4)

                            HStack {
                                Text(formatTime(elapsed))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.68))

                                Spacer()

                                if state.eqEnabled {
                                    Text(state.activeEQPresetName)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundColor(client.accentColor)
                                        .lineLimit(1)
                                    Spacer()
                                }

                                Text(formatTime(state.duration))
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.68))
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)

                // Quick Actions: Favorite, Shuffle, Repeat, Volume Indicator
                HStack(spacing: 12) {
                    Button {
                        client.toggleFavorite()
                    } label: {
                        Image(systemName: state.isFavorite ? "star.fill" : "star")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(state.isFavorite ? client.accentColor : .white.opacity(0.7))
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.hasTrack)

                    Button {
                        client.toggleShuffle()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(state.shuffleMode ? client.accentColor : .white.opacity(0.7))
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.plain)

                    Button {
                        client.cycleRepeatMode()
                    } label: {
                        Image(systemName: repeatIconName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(isRepeatActive ? client.accentColor : .white.opacity(0.7))
                            .frame(width: 34, height: 28)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)

            // Digital Crown Volume HUD
            if client.isVolumeOverlayVisible {
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: state.volume <= 0.01 ? "speaker.slash.fill" : (state.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(client.accentColor)

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.24))
                                Capsule()
                                    .fill(client.accentColor)
                                    .frame(width: geo.size.width * CGFloat(state.volume))
                            }
                        }
                        .frame(height: 5)

                        Text("\(Int((state.volume * 100).rounded()))%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .padding(.horizontal, 12)
                    .padding(.top, 4)

                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .focusable(true)
        .digitalCrownRotation(
            $crownVolume,
            from: 0.0,
            through: 1.0,
            by: 0.04,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onAppear {
            crownVolume = state.volume
        }
        .onChange(of: state.volume) { _, newValue in
            if !client.isVolumeOverlayVisible && abs(crownVolume - newValue) > 0.015 {
                crownVolume = newValue
            }
        }
        .onChange(of: crownVolume) { _, newValue in
            client.setVolumeFromCrown(newValue)
        }
        .sheet(isPresented: $showSeekSheet) {
            seekSheetView
        }
        .animation(.easeInOut(duration: 0.18), value: client.isVolumeOverlayVisible)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var backgroundLayer: some View {
        ZStack {
            Color.black

            if let art = client.artworkImage {
                Image(uiImage: art)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 26)
                    .opacity(0.42)
                    .overlay(Color.black.opacity(0.42))
            } else {
                RadialGradient(
                    colors: [
                        client.accentColor.opacity(0.32),
                        Color.black
                    ],
                    center: .top,
                    startRadius: 10,
                    endRadius: 150
                )
            }
        }
    }

    @ViewBuilder
    private var artworkThumbnail: some View {
        if let art = client.artworkImage {
            Image(uiImage: art)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [
                        client.accentColor.opacity(0.35),
                        Color.white.opacity(0.08)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "music.note")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
            }
        }
    }

    private var seekSheetView: some View {
        VStack(spacing: 10) {
            Text(LocalizedStringKey("watch_seek"))
                .font(.headline)

            Text("\(formatTime(seekFraction * state.duration)) / \(formatTime(state.duration))")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(client.accentColor)

            Slider(value: $seekFraction, in: 0...1, step: 0.02)
                .tint(client.accentColor)

            HStack(spacing: 10) {
                Button {
                    let step = state.duration > 0 ? (15.0 / state.duration) : 0.05
                    seekFraction = max(0, seekFraction - step)
                    client.seek(toFraction: seekFraction)
                } label: {
                    Image(systemName: "gobackward.15")
                }

                Button {
                    let step = state.duration > 0 ? (15.0 / state.duration) : 0.05
                    seekFraction = min(1, seekFraction + step)
                    client.seek(toFraction: seekFraction)
                } label: {
                    Image(systemName: "goforward.15")
                }
            }

            Button(LocalizedStringKey("done")) {
                client.seek(toFraction: seekFraction)
                showSeekSheet = false
            }
            .buttonStyle(.borderedProminent)
            .tint(client.accentColor)
        }
        .padding(.horizontal, 6)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Smoothly scrolls overflowing single-line metadata text across the Apple Watch Now Playing header.
private struct WatchMarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    var spacing: CGFloat = 28
    var speed: Double = 28
    var pauseDuration: Double = 1.6

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var shouldAnimate: Bool {
        textWidth > 0 && containerWidth > 0 && textWidth > containerWidth + 1
    }

    private var animationKey: String {
        "\(text)|\(Int(textWidth.rounded()))|\(Int(containerWidth.rounded()))"
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .opacity(0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                containerWidth = newWidth
            }
            .background {
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { newWidth in
                        textWidth = newWidth
                    }
            }
            .overlay(alignment: .leading) {
                if shouldAnimate {
                    HStack(spacing: spacing) {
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
                    .offset(x: offset)
                } else {
                    Text(text)
                        .font(font)
                        .foregroundColor(color)
                        .lineLimit(1)
                }
            }
            .mask {
                if shouldAnimate {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 6)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 10)
                    }
                } else {
                    Color.black
                }
            }
            .clipped()
            .task(id: animationKey) {
                offset = 0
                guard shouldAnimate else { return }

                let cycleDistance = textWidth + spacing
                let scrollDuration = max(2.0, Double(cycleDistance) / speed)

                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(pauseDuration * 1_000_000_000))
                    guard !Task.isCancelled else { break }

                    withAnimation(.linear(duration: scrollDuration)) {
                        offset = -cycleDistance
                    }

                    try? await Task.sleep(nanoseconds: UInt64((scrollDuration + 0.05) * 1_000_000_000))
                    guard !Task.isCancelled else { break }

                    var resetTransaction = Transaction()
                    resetTransaction.disablesAnimations = true
                    withTransaction(resetTransaction) {
                        offset = 0
                    }
                }
            }
    }
}
