// Views,ClipPlayerView.swift
// Cross-platform music video clip player view featuring AVPlayerLayer rendering, subtitle overlay, transport bar, and clip settings.

import AVFoundation
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Platform AVPlayerLayer Surface

struct ClipVideoSurfaceView: View {
    let player: AVPlayer
    let fillMode: Bool

    var body: some View {
        PlatformPlayerLayerRepresentable(player: player, fillMode: fillMode)
    }
}

#if os(iOS)
private struct PlatformPlayerLayerRepresentable: UIViewRepresentable {
    let player: AVPlayer
    let fillMode: Bool

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        let targetGravity: AVLayerVideoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        if uiView.playerLayer.videoGravity != targetGravity {
            uiView.playerLayer.videoGravity = targetGravity
        }
    }
}

private final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#elseif os(macOS)
private struct PlatformPlayerLayerRepresentable: NSViewRepresentable {
    let player: AVPlayer
    let fillMode: Bool

    func makeNSView(context: Context) -> PlayerLayerNSView {
        let view = PlayerLayerNSView()
        view.playerLayer?.player = player
        view.playerLayer?.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateNSView(_ nsView: PlayerLayerNSView, context: Context) {
        if nsView.playerLayer?.player !== player {
            nsView.playerLayer?.player = player
        }
        let targetGravity: AVLayerVideoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        if nsView.playerLayer?.videoGravity != targetGravity {
            nsView.playerLayer?.videoGravity = targetGravity
        }
    }
}

private final class PlayerLayerNSView: NSView {
    override func makeBackingLayer() -> CALayer {
        let avLayer = AVPlayerLayer()
        avLayer.backgroundColor = NSColor.black.cgColor
        return avLayer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}
#endif

// MARK: - Main Clip Player View

struct ClipPlayerView: View {
    @ObservedObject var viewModel: ClipPlayerViewModel
    var onClose: () -> Void

    @State private var showControls: Bool = true
    @State private var showSettings: Bool = false
    @State private var scrubTime: TimeInterval = 0
    @State private var isScrubbing: Bool = false
    @State private var sliderVolume: Double = 1.0
    @State private var hideControlsTask: Task<Void, Never>? = nil
    @State private var isMacFullScreen: Bool = false

    private var displayedTime: TimeInterval {
        isScrubbing ? scrubTime : viewModel.currentTime
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ClipVideoSurfaceView(player: viewModel.player, fillMode: viewModel.videoFillMode)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleControlsVisibility()
                }

            if let errorMessage = viewModel.errorMessage {
                errorOverlay(message: errorMessage)
            }

            // Cinema Subtitle Overlay
            if let primary = viewModel.currentPrimarySubtitle {
                VStack {
                    Spacer()
                    subtitleOverlay(primary: primary, secondary: viewModel.currentSecondarySubtitle)
                        .padding(.horizontal, 28)
                        .padding(.bottom, showControls ? bottomSubtitleClearance : 28)
                }
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.16), value: showControls)
                .animation(.easeInOut(duration: 0.12), value: primary)
            }

            // Top & Bottom HUD Controls
            if showControls {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.2)))
            }
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealControlsAndScheduleHide()
            case .ended:
                scheduleHideControls()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            if (note.object as? NSWindow) === ClipPlayerWindowController.shared.window {
                isMacFullScreen = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            if (note.object as? NSWindow) === ClipPlayerWindowController.shared.window {
                isMacFullScreen = false
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { press in
            switch press.key {
            case .space:
                guard press.phase == .down else { return .handled }
                viewModel.togglePlayPause()
                revealControlsAndScheduleHide()
                return .handled
            case .leftArrow:
                if press.modifiers.contains(.command) {
                    guard press.phase == .down else { return .handled }
                    viewModel.previousClip()
                } else {
                    viewModel.seek(to: viewModel.currentTime - 5)
                }
                revealControlsAndScheduleHide()
                return .handled
            case .rightArrow:
                if press.modifiers.contains(.command) {
                    guard press.phase == .down else { return .handled }
                    viewModel.nextClip()
                } else {
                    viewModel.seek(to: viewModel.currentTime + 5)
                }
                revealControlsAndScheduleHide()
                return .handled
            case .escape:
                guard press.phase == .down else { return .handled }
                if showSettings {
                    showSettings = false
                    return .handled
                }
                if isMacFullScreen {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                    return .handled
                }
                onClose()
                return .handled
            default:
                return .ignored
            }
        }
        #endif
        .onAppear {
            sliderVolume = Double(viewModel.effectiveVolume)
            scheduleHideControls()
        }
        .onChange(of: viewModel.audioSource) { _, _ in
            let v = Double(viewModel.effectiveVolume)
            if abs(sliderVolume - v) >= 0.005 { sliderVolume = v }
        }
        .onChange(of: viewModel.isMuted) { _, _ in
            let v = Double(viewModel.effectiveVolume)
            if abs(sliderVolume - v) >= 0.005 { sliderVolume = v }
        }
        .onChange(of: viewModel.videoVolume) { _, _ in
            let v = Double(viewModel.effectiveVolume)
            if abs(sliderVolume - v) >= 0.005 { sliderVolume = v }
        }
        .onChange(of: sliderVolume) { _, newVal in
            let target = Float(newVal)
            if abs(target - viewModel.effectiveVolume) >= 0.005 {
                viewModel.effectiveVolume = target
            }
        }
        .onChange(of: viewModel.isPlaying) { _, playing in
            if playing {
                scheduleHideControls()
            } else {
                hideControlsTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) {
                    showControls = true
                }
            }
        }
        .onChange(of: showSettings) { _, open in
            if open {
                hideControlsTask?.cancel()
            } else {
                scheduleHideControls()
            }
        }
        .onDisappear {
            hideControlsTask?.cancel()
            Task { @MainActor in
                viewModel.stopAndCleanup()
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                ClipPlayerSettingsContent(viewModel: viewModel)
                    .navigationTitle(LocalizedStringKey("clip_settings_title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(LocalizedStringKey("done")) {
                                showSettings = false
                            }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(.dark)
        }
        #endif
    }

    // MARK: - Subviews

    private var bottomSubtitleClearance: CGFloat {
        #if os(iOS)
        return 146
        #else
        return 126
        #endif
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            #if os(iOS)
            Button {
                HapticFeedbackService.shared.selection()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            #endif

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.currentTrack?.title ?? "")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                if let artist = viewModel.currentTrack?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }

            Spacer()

            if viewModel.audioSource == .originalTrack {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(LocalizedStringKey("clip_audio_original_track"))
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.72))
                .clipShape(Capsule())
            }

            if viewModel.clips.count > 1 {
                Text("\(viewModel.currentIndex + 1) / \(viewModel.clips.count)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Capsule())
            }

            Button {
                viewModel.toggleVideoFillMode()
                revealControlsAndScheduleHide()
            } label: {
                Image(systemName: viewModel.videoFillMode
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        #if os(macOS)
        .padding(.leading, isMacFullScreen ? 18 : 78)
        .padding(.trailing, 18)
        .padding(.top, 14)
        .padding(.bottom, 22)
        #else
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 24)
        #endif
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.75), Color.black.opacity(0.28), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        )
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            // Scrub Timeline
            HStack(spacing: 10) {
                Text(formatTime(displayedTime))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.85))
                    .frame(minWidth: 42, alignment: .trailing)

                let upperBound = max(viewModel.duration, 0.01)
                Slider(
                    value: Binding(
                        get: { min(max(displayedTime, 0), upperBound) },
                        set: { newValue in
                            scrubTime = newValue
                        }
                    ),
                    in: 0...upperBound,
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        viewModel.isScrubbing = editing
                        if editing {
                            scrubTime = viewModel.currentTime
                            hideControlsTask?.cancel()
                        } else {
                            let target = scrubTime
                            Task { @MainActor in
                                viewModel.seek(to: target)
                            }
                            scheduleHideControls()
                        }
                    }
                )
                .tint(.white)

                Text(formatTime(viewModel.duration))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.85))
                    .frame(minWidth: 42, alignment: .leading)
            }

            // Main Transport Row (Leading options | Center Prev/Play/Next | Trailing Settings)
            HStack(spacing: 16) {
                // Leading controls
                HStack(spacing: 10) {
                    Button {
                        viewModel.toggleRepeatOne()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: viewModel.repeatOne ? "repeat.1" : "repeat")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(viewModel.repeatOne ? .accentColor : .white.opacity(0.82))
                            .frame(width: 34, height: 34)
                            .background(viewModel.repeatOne ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.toggleMute()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: viewModel.isMuted || viewModel.effectiveVolume <= 0.001
                              ? "speaker.slash.fill"
                              : "speaker.wave.2.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    #if os(macOS)
                    Slider(value: $sliderVolume, in: 0...1)
                        .frame(width: 82)
                        .tint(.white)
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Center Transport: Previous, Play/Pause, Next
                HStack(spacing: 24) {
                    Button {
                        viewModel.previousClip()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(viewModel.canGoPrevious ? .white : .white.opacity(0.35))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canGoPrevious)

                    Button {
                        viewModel.togglePlayPause()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundColor(.black)
                            .offset(x: viewModel.isPlaying ? 0 : 1.5)
                            .frame(width: 52, height: 52)
                            .background(Color.white)
                            .clipShape(Circle())
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.nextClip()
                        revealControlsAndScheduleHide()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(viewModel.canGoNext ? .white : .white.opacity(0.35))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canGoNext)
                }

                // Trailing bottom-right Settings button
                HStack(spacing: 10) {
                    Spacer()

                    Button {
                        #if os(iOS)
                        HapticFeedbackService.shared.selection()
                        #endif
                        showSettings.toggle()
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(showSettings ? .accentColor : .white)
                            .frame(width: 38, height: 38)
                            .background(showSettings ? Color.white : Color.white.opacity(0.16))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .popover(isPresented: $showSettings, arrowEdge: .top) {
                        ClipPlayerSettingsContent(viewModel: viewModel)
                            .frame(width: 320)
                            .preferredColorScheme(.dark)
                    }
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
        #if os(macOS)
        .padding(.bottom, 16)
        #else
        .padding(.bottom, 18)
        #endif
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.55), Color.black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        )
    }

    private func subtitleOverlay(primary: String, secondary: String?) -> some View {
        VStack(spacing: 4) {
            Text(primary)
                #if os(iOS)
                .font(.system(size: 17, weight: .semibold))
                #else
                .font(.system(size: 20, weight: .semibold))
                #endif
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.65), radius: 2, y: 1)

            if let secondary, !secondary.isEmpty {
                Text(secondary)
                    #if os(iOS)
                    .font(.system(size: 14, weight: .medium))
                    #else
                    .font(.system(size: 16, weight: .medium))
                    #endif
                    .foregroundColor(.white.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.68))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
        )
    }

    private func errorOverlay(message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30))
                .foregroundColor(.yellow)
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(20)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - HUD Auto-Hide

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleHideControls()
        } else {
            hideControlsTask?.cancel()
        }
    }

    private func revealControlsAndScheduleHide() {
        if !showControls {
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls = true
            }
        }
        scheduleHideControls()
    }

    private func scheduleHideControls() {
        hideControlsTask?.cancel()
        guard viewModel.isPlaying, !showSettings, !isScrubbing else { return }

        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            guard viewModel.isPlaying, !showSettings, !isScrubbing else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Clip Settings Popover / Sheet Content

struct ClipPlayerSettingsContent: View {
    @ObservedObject var viewModel: ClipPlayerViewModel

    private var subtitleChoices: [ClipSubtitleSelection] {
        viewModel.availableSubtitles.filter { $0 != .off }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Audio Source
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey("clip_audio_source"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.secondary)

                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.audioSource },
                            set: { newValue in
                                guard newValue != viewModel.audioSource else { return }
                                Task { @MainActor in
                                    viewModel.setAudioSource(newValue)
                                }
                            }
                        )
                    ) {
                        Text(LocalizedStringKey("clip_audio_video_file"))
                            .tag(ClipAudioSource.videoFile)
                        Text(LocalizedStringKey("clip_audio_original_track"))
                            .tag(ClipAudioSource.originalTrack)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if viewModel.audioSource == .originalTrack {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11))
                            Text(LocalizedStringKey("clip_audio_original_hint"))
                                .font(.system(size: 11.5))
                        }
                        .foregroundColor(.secondary)
                    }
                }

                // 2. Per-track Audio Sync Offset (when Original Track audio or LRC subtitles active)
                if viewModel.audioSource == .originalTrack || viewModel.activeSubtitle == .trackLRC {
                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(LocalizedStringKey("clip_audio_offset"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(String(format: "%+.1fs", viewModel.audioOffset))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(.primary)
                        }

                        HStack(spacing: 6) {
                            offsetButton("-0.5s", delta: -0.5)
                            offsetButton("-0.1s", delta: -0.1)

                            Button {
                                viewModel.resetAudioOffset()
                            } label: {
                                Text(LocalizedStringKey("clip_audio_offset_reset"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(Color.white.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(abs(viewModel.audioOffset) < 0.01)

                            offsetButton("+0.1s", delta: 0.1)
                            offsetButton("+0.5s", delta: 0.5)
                        }
                    }
                }

                Divider()

                // 3. Subtitles
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        isOn: Binding(
                            get: { viewModel.activeSubtitle != .off },
                            set: { enabled in
                                let currentEnabled = viewModel.activeSubtitle != .off
                                guard enabled != currentEnabled else { return }
                                Task { @MainActor in
                                    if enabled {
                                        if viewModel.activeSubtitle == .off {
                                            viewModel.toggleSubtitles()
                                        }
                                    } else {
                                        viewModel.selectSubtitle(.off)
                                    }
                                }
                            }
                        )
                    ) {
                        Text(LocalizedStringKey("clip_subtitles"))
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .disabled(subtitleChoices.isEmpty)

                    if subtitleChoices.isEmpty {
                        Text(LocalizedStringKey("clip_subtitles_none"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(subtitleChoices, id: \.self) { option in
                                let isSelected = viewModel.activeSubtitle == option
                                Button {
                                    viewModel.selectSubtitle(option)
                                } label: {
                                    HStack {
                                        Text(label(for: option))
                                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(.accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(isSelected ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.05))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Divider()

                // 4. Repeat Clip
                Toggle(
                    isOn: Binding(
                        get: { viewModel.repeatOne },
                        set: { newValue in
                            guard viewModel.repeatOne != newValue else { return }
                            Task { @MainActor in
                                if viewModel.repeatOne != newValue {
                                    viewModel.toggleRepeatOne()
                                }
                            }
                        }
                    )
                ) {
                    Label(LocalizedStringKey("clip_repeat_one"), systemImage: "repeat.1")
                        .font(.system(size: 13.5, weight: .medium))
                }
            }
            .padding(16)
        }
    }

    private func offsetButton(_ title: String, delta: TimeInterval) -> some View {
        Button {
            viewModel.adjustAudioOffset(by: delta)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func label(for selection: ClipSubtitleSelection) -> String {
        switch selection {
        case .off:
            return NSLocalizedString("clip_subtitles_off", comment: "Off")
        case .trackLRC:
            return NSLocalizedString("clip_subtitles_lrc", comment: "Track Lyrics (LRC)")
        case .videoSidecar:
            return NSLocalizedString("clip_subtitles_sidecar", comment: "Video Subtitles (SRT/VTT)")
        case .embedded(_, let title):
            return "\(NSLocalizedString("clip_subtitles_embedded", comment: "Embedded")) — \(title)"
        }
    }
}
