// Components,IOSCircularVisualizationView.swift
// Circular pulsing halo and beat ring visualizer surrounding the album art in iOS Now Playing.

#if os(iOS)
import SwiftUI
import Combine

/// Audio-reactive circular halo visualizer that emits expanding rings on frequency transients.
struct IOSCircularVisualizationView: View {
    let coverSize: CGFloat
    let cornerRadius: CGFloat

    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var spectrumHolder = VisualizationEngine.shared.spectrumHolder
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var rings: [RingState] = []
    @State private var lastTriggerTime: Date = .distantPast
    @State private var rollingAverage: Float = 0.20
    @State private var ambientEnergy: Float = 0.0
    @State private var timerCancellable: AnyCancellable?

    /// Represents a single expanding pulse ring around the artwork.
    struct RingState: Identifiable {
        let id = UUID()
        var offset: CGFloat = 2.0
        var maxOffset: CGFloat
        var opacity: Double
        var initialOpacity: Double
        var lineWidth: CGFloat
        var blur: CGFloat = 0.0
        var age: Double = 0.0
        var maxAge: Double
    }

    var body: some View {
        if visEngine.mode == .circular && visEngine.isRunning {
            let sensitivity = Float(settings.circularSensitivity / 100.0)
            let minHaloThreshold = 0.18 - sensitivity * 0.14

            ZStack {
                // Soft background halo directly hugging the cover
                if ambientEnergy > minHaloThreshold {
                    let haloAlpha = Double(min(ambientEnergy * 0.5, 0.6)) * Double(0.3 + sensitivity * 0.7)
                    RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                        .stroke(
                            theme.accentColor.opacity(haloAlpha),
                            lineWidth: 1.5 + CGFloat(ambientEnergy) * 2.5
                        )
                        .frame(width: coverSize + 4, height: coverSize + 4)
                        .blur(radius: 2.0 + CGFloat(ambientEnergy) * 3.5)
                }

                // Expanding outward impact rings
                ForEach(rings) { ring in
                    let ringDim = coverSize + 2 * ring.offset
                    let ringRad = cornerRadius + ring.offset

                    RoundedRectangle(cornerRadius: ringRad, style: .continuous)
                        .stroke(
                            theme.accentColor.opacity(ring.opacity),
                            style: StrokeStyle(
                                lineWidth: ring.lineWidth,
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                        .frame(width: ringDim, height: ringDim)
                        .blur(radius: ring.blur)
                }
            }
            .frame(width: coverSize, height: coverSize)
            .onAppear {
                startTimer()
            }
            .onDisappear {
                stopTimer()
            }
        }
    }

    /// Starts the 60fps animation timer only while the circular visualizer is active and on screen.
    private func startTimer() {
        guard timerCancellable == nil else { return }
        timerCancellable = Timer.publish(every: 0.016, on: .main, in: .common)
            .autoconnect()
            .sink { _ in
                checkAudio(coverSize: coverSize)
                updateRings(coverSize: coverSize)
            }
    }

    /// Stops the 60fps timer and clears remaining ring states when hidden.
    private func stopTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
        rings.removeAll()
        ambientEnergy = 0
    }

    /// Samples current frequency energy and spawns a new ring when a transient beat is detected.
    private func checkAudio(coverSize: CGFloat) {
        let currentEnergy = getFrequencyEnergy()
        let now = Date()
        let sensitivity = Float(settings.circularSensitivity / 100.0) // 0.01...1.0

        // 1. Ambient energy follower
        if currentEnergy > ambientEnergy {
            ambientEnergy += (currentEnergy - ambientEnergy) * 0.4
        } else {
            ambientEnergy += (currentEnergy - ambientEnergy) * 0.08
        }

        // 2. Adaptive transient thresholds
        let absThreshold = 0.80 - sensitivity * 0.70
        let ratio = 1.65 - sensitivity * 0.55
        let minDelta = 0.28 - sensitivity * 0.25
        let minInterval = Double(0.50 - sensitivity * 0.38)

        guard now.timeIntervalSince(lastTriggerTime) > minInterval else {
            updateRollingAverage(currentEnergy)
            return
        }
        guard rings.count < 5 else {
            updateRollingAverage(currentEnergy)
            return
        }

        // 3. Transient detection
        let delta = currentEnergy - rollingAverage
        let isBeat = currentEnergy >= absThreshold && currentEnergy >= rollingAverage * ratio && delta >= minDelta

        if isBeat {
            let intensity = min(max((currentEnergy - absThreshold) / 0.35, 0.25), 1.0)
            let maxTravel = min(coverSize * 0.16, 38.0)
            let calculatedMaxOffset = max(18.0, maxTravel * CGFloat(0.70 + intensity * 0.30))
            let ringOpacity = Double(0.60 + intensity * 0.35) * Double(0.5 + sensitivity * 0.5)

            let newRing = RingState(
                offset: 2.0,
                maxOffset: calculatedMaxOffset,
                opacity: ringOpacity,
                initialOpacity: ringOpacity,
                lineWidth: CGFloat(1.8 + intensity * 2.8),
                blur: 0,
                age: 0,
                maxAge: Double(max(0.55, 0.95 - sensitivity * 0.35))
            )
            rings.append(newRing)
            lastTriggerTime = now
        }

        updateRollingAverage(currentEnergy)
    }

    /// Updates the rolling average energy baseline for beat detection.
    private func updateRollingAverage(_ energy: Float) {
        if energy > rollingAverage {
            rollingAverage += (energy - rollingAverage) * 0.05
        } else {
            rollingAverage += (energy - rollingAverage) * 0.02
        }
    }

    /// Advances active ring positions, opacity decay, and blur over time.
    private func updateRings(coverSize: CGFloat) {
        if rings.isEmpty && ambientEnergy > 0 {
            ambientEnergy = max(0, ambientEnergy - 0.02)
        }

        guard !rings.isEmpty else { return }

        for i in rings.indices {
            rings[i].age += 0.016
            let progress = min(rings[i].age / rings[i].maxAge, 1.0)

            let easeOut = 1.0 - pow(1.0 - progress, 2.0)
            rings[i].offset = 2.0 + CGFloat(easeOut) * (rings[i].maxOffset - 2.0)
            rings[i].opacity = rings[i].initialOpacity * pow(1.0 - progress, 1.2)

            if progress > 0.65 {
                rings[i].blur = CGFloat(progress - 0.65) * 4.0
            }
        }

        rings.removeAll { $0.age >= $0.maxAge }
    }

    /// Computes energy for the user-selected frequency band from the FFT spectrum.
    private func getFrequencyEnergy() -> Float {
        let data = spectrumHolder.data
        var energy: Float = 0

        if data.count >= 32 {
            func sliceEnergy(_ range: Range<Int>) -> Float {
                let slice = data[range]
                let maxVal = slice.max() ?? 0
                let avgVal = slice.reduce(0, +) / Float(slice.count)
                return maxVal * 0.6 + avgVal * 0.4
            }

            switch settings.circularFrequencyRange {
            case "sub_bass":  energy = sliceEnergy(0..<7)
            case "bass":      energy = sliceEnergy(0..<11)
            case "drums":     energy = sliceEnergy(3..<14)
            case "vocals":    energy = sliceEnergy(9..<22)
            case "melody":    energy = sliceEnergy(12..<26)
            case "high_hats": energy = sliceEnergy(23..<32)
            case "full":      energy = sliceEnergy(0..<32)
            default:          energy = sliceEnergy(0..<11)
            }
        }

        if energy < 0.01 {
            let waves = visEngine.waveformData
            if let maxAmp = waves.max(), maxAmp > 0.01 {
                energy = maxAmp
            }
        }

        return energy
    }
}
#endif
