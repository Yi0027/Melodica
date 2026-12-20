//
//  LiquidGlass,LiquidGlassSpectrumView.swift
//  Horizontal and rotated vertical audio frequency spectrum bar visualizers for Liquid Glass.
//

#if os(macOS)
import SwiftUI

/// Compact vertical-bar audio spectrum visualizer for the Liquid Glass player bar.
struct LiquidGlassSpectrumView: View {
    @ObservedObject private var spectrumHolder = VisualizationEngine.shared.spectrumHolder
    var data: [Float]? = nil

    init(data: [Float]? = nil) {
        self.data = data
    }

    private var currentData: [Float] {
        data ?? spectrumHolder.data
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<currentData.count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor.opacity(0.7))
                    .frame(width: 3, height: max(4, CGFloat(currentData[i]) * 30))
            }
        }
        .animation(.easeOut(duration: 0.05), value: currentData)
    }
}

/// Rotated horizontal-bar spectrum visualizer used on the sides of mini-player artwork.
struct LiquidGlassRotatedSpectrumView: View {
    @ObservedObject private var spectrumHolder = VisualizationEngine.shared.spectrumHolder
    var data: [Float]? = nil
    let mirrored: Bool
    var color: Color = .white

    init(mirrored: Bool, color: Color = .white) {
        self.data = nil
        self.mirrored = mirrored
        self.color = color
    }

    init(data: [Float]? = nil, mirrored: Bool, color: Color = .white) {
        self.data = data
        self.mirrored = mirrored
        self.color = color
    }

    private var currentData: [Float] {
        data ?? spectrumHolder.data
    }

    var body: some View {
        let data = currentData
        Canvas { context, size in
            let barCount = data.count
            let barHeight: CGFloat = max(1, (size.height - CGFloat(barCount - 1) * 2) / CGFloat(barCount))

            for i in 0..<barCount {
                let amp = CGFloat(data[i])
                let barWidth = max(2, amp * size.width)
                let y = CGFloat(i) * (barHeight + 2)
                let x: CGFloat = mirrored ? (size.width - barWidth) : 0

                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let path = Path(roundedRect: rect, cornerRadius: 1)
                context.fill(path, with: .color(color.opacity(0.7)))
            }
        }
    }
}

#endif
