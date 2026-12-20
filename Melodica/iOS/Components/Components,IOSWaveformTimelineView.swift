// Components,IOSWaveformTimelineView.swift
// Apple Music-styled timeline scrubber that transforms into a dynamic audio waveform when Waveform visualization is enabled.

#if os(iOS)
import SwiftUI

/// Interactive playback scrubber displaying either a capsule progress bar or a 48-bar audio waveform.
struct IOSWaveformTimelineView: View {
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject private var progress: PlaybackProgress
    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    init(playerVM: PlayerViewModel) {
        self.playerVM = playerVM
        self.progress = playerVM.progress
    }

    @State private var isDragging: Bool = false
    @State private var dragFraction: Double = 0
    @State private var showTotalDuration: Bool = false

    private var currentFraction: Double {
        if isDragging { return dragFraction }
        guard progress.duration > 0 else { return 0 }
        return progress.currentTime / progress.duration
    }

    private var currentSeconds: TimeInterval {
        if isDragging { return dragFraction * progress.duration }
        return progress.currentTime
    }

    private var remainingSeconds: TimeInterval {
        max(0, progress.duration - currentSeconds)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && !seconds.isNaN else { return "0:00" }
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let width = geo.size.width
                let isWaveformMode = visEngine.mode == .waveform && visEngine.isRunning

                ZStack(alignment: .leading) {
                    if isWaveformMode {
                        waveformBars(width: width, height: geo.size.height)
                    } else {
                        Capsule()
                            .fill(Color.primary.opacity(0.12))
                            .frame(height: 4)

                        Capsule()
                            .fill(theme.accentColor)
                            .frame(width: max(0, min(width * currentFraction, width)), height: 4)

                        Circle()
                            .fill(Color.white)
                            .frame(width: isDragging ? 18 : 8, height: isDragging ? 18 : 8)
                            .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                            .offset(x: max(0, min(width * currentFraction - (isDragging ? 9 : 4), width - (isDragging ? 18 : 8))))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                HapticFeedbackService.shared.impact(style: .light)
                            }
                            isDragging = true
                            guard width > 0 else { return }
                            let newFraction = max(0.0, min(1.0, value.location.x / width))
                            let oldPercent = Int(dragFraction * 100)
                            let newPercent = Int(newFraction * 100)
                            if abs(newPercent - oldPercent) >= 2 {
                                HapticFeedbackService.shared.sliderChanged()
                            }
                            dragFraction = newFraction
                        }
                        .onEnded { value in
                            if width > 0 {
                                let finalFraction = max(0.0, min(1.0, value.location.x / width))
                                dragFraction = finalFraction
                                playerVM.seek(to: finalFraction)
                            }
                            HapticFeedbackService.shared.impact(style: .medium)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                isDragging = false
                            }
                        }
                )
            }
            .frame(height: 28)

            // Elapsed and Remaining / Total duration indicators
            HStack {
                Text(formatTime(currentSeconds))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(uiColor: .secondaryLabel))

                Spacer()

                Button {
                    HapticFeedbackService.shared.selection()
                    showTotalDuration.toggle()
                } label: {
                    Text(showTotalDuration
                         ? formatTime(progress.duration)
                         : "\u{2212}\(formatTime(remainingSeconds))")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear {
            ensureWaveformLoaded()
        }
        .onChange(of: visEngine.mode) { _, _ in
            ensureWaveformLoaded()
        }
        .onChange(of: playerVM.currentTrack?.id) { _, _ in
            ensureWaveformLoaded()
        }
    }

    private func ensureWaveformLoaded() {
        guard visEngine.mode == .waveform else { return }
        if let track = playerVM.currentTrack {
            if visEngine.currentTrack?.id != track.id || visEngine.waveformData.allSatisfy({ $0 == 0 }) {
                visEngine.loadWaveformForTrack(track)
            }
        }
    }

    @ViewBuilder
    private func waveformBars(width: CGFloat, height: CGFloat) -> some View {
        let samples = visEngine.waveformData
        let barCount = 48
        let spacing: CGFloat = 2.0
        let totalSpacing = spacing * CGFloat(barCount - 1)
        let barWidth = max(2.0, (width - totalSpacing) / CGFloat(barCount))

        HStack(spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { i in
                let normIndex = Double(i) / Double(barCount)
                let isPlayed = normIndex <= currentFraction
                let rawValue: Float = {
                    guard !samples.isEmpty else { return 0.15 }
                    let sampleIdx = min(samples.count - 1, Int(Double(i) * Double(samples.count) / Double(barCount)))
                    return abs(samples[sampleIdx])
                }()
                let scaledHeight = max(4.0, CGFloat(rawValue) * (height * 0.9))

                Capsule()
                    .fill(isPlayed ? theme.accentColor : Color.primary.opacity(0.2))
                    .frame(width: barWidth, height: min(scaledHeight, height))
            }
        }
        .frame(width: width, height: height, alignment: .center)
    }
}
#endif
