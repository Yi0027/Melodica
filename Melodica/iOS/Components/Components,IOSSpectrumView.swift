// Components,IOSSpectrumView.swift
// Real-time 32-band frequency spectrum bar visualizer rendered in the iOS Now Playing screen.

#if os(iOS)
import SwiftUI

/// Displays a 32-band vertical frequency spectrum visualizer driven by VisualizationEngine.
struct IOSSpectrumView: View {
    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var spectrumHolder = VisualizationEngine.shared.spectrumHolder
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        if visEngine.mode == .spectrum && visEngine.isRunning {
            let spectrum = spectrumHolder.data
            let count = min(spectrum.count, 32)

            if count > 0 {
                GeometryReader { geo in
                    let width = geo.size.width
                    let height = geo.size.height
                    let spacing: CGFloat = 2.0
                    let totalSpacing = spacing * CGFloat(max(0, count - 1))
                    let barWidth = max(2.0, (width - totalSpacing) / CGFloat(count))

                    HStack(alignment: .bottom, spacing: spacing) {
                        ForEach(0..<count, id: \.self) { i in
                            let val = max(0.05, CGFloat(spectrum[i]))
                            let barHeight = min(height, max(4.0, val * height))

                            RoundedRectangle(cornerRadius: 2)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            theme.accentColor,
                                            theme.accentColor.opacity(0.4)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: barWidth, height: barHeight)
                        }
                    }
                    .frame(width: width, height: height, alignment: .bottom)
                }
                .frame(height: 38)
                .animation(.easeOut(duration: 0.06), value: spectrum)
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
    }
}
#endif
