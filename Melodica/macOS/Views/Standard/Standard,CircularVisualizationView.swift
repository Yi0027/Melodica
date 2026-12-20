//
//  Standard,CircularVisualizationView.swift
//  Beat-reactive circular halo and shockwave ring visualizer around album artwork for the standard macOS theme.
//

#if os(macOS)
import SwiftUI
import Combine

/// Renders ambient halo glow and expanding shockwave rings around artwork based on real-time audio energy.
struct CircularVisualizationView: View {
    var spectrumData: [Float] = []
    var waveformData: [Float] = []
    var color: Color = .accent
    var artworkSize: CGFloat? = nil
    var baseCornerRadius: CGFloat? = nil
    
    @ObservedObject private var visEngine = VisualizationEngine.shared
    @ObservedObject private var settings = SettingsManager.shared
    
    @State private var rings: [RingState] = []
    @State private var lastTriggerTime: Date = .distantPast
    @State private var rollingAverage: Float = 0.20
    @State private var ambientEnergy: Float = 0.0
    
    private static let timer = Timer.publish(every: 0.016, on: .main, in: .common).autoconnect()
    
    var body: some View {
        if visEngine.mode == .circular && visEngine.isRunning {
            GeometryReader { geo in
                let frameDimension = min(geo.size.width, geo.size.height)
                let coverSize = artworkSize ?? (frameDimension * 0.85)
                let cornerRadius = baseCornerRadius ?? max(8, coverSize * (12.0 / 220.0))
                let sensitivity = Float(settings.circularSensitivity / 100.0)
                let minHaloThreshold = 0.18 - sensitivity * 0.14
                
                ZStack {
                    // Soft ambient breathing halo along the artwork border
                    if ambientEnergy > minHaloThreshold {
                        let haloAlpha = Double(min(ambientEnergy * 0.5, 0.6)) * Double(0.3 + sensitivity * 0.7)
                        RoundedRectangle(cornerRadius: cornerRadius + 2)
                            .stroke(
                                color.opacity(haloAlpha),
                                lineWidth: 1.5 + CGFloat(ambientEnergy) * 2.5
                            )
                            .frame(width: coverSize + 4, height: coverSize + 4)
                            .blur(radius: 2.0 + CGFloat(ambientEnergy) * 3.5)
                    }
                    
                    // Expanding parallel shockwave rings
                    ForEach(rings) { ring in
                        let ringDimension = coverSize + 2 * ring.offset
                        let ringRadius = cornerRadius + ring.offset
                        
                        RoundedRectangle(cornerRadius: ringRadius)
                            .stroke(
                                color.opacity(ring.opacity),
                                style: StrokeStyle(
                                    lineWidth: ring.lineWidth,
                                    lineCap: .round,
                                    lineJoin: .round
                                )
                            )
                            .frame(width: ringDimension, height: ringDimension)
                            .blur(radius: ring.blur)
                    }
                }
                .frame(width: frameDimension, height: frameDimension)
                .onReceive(Self.timer) { _ in
                    checkAudio(coverSize: coverSize)
                    updateRings(coverSize: coverSize)
                }
            }
        }
    }
    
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
    
    private func checkAudio(coverSize: CGFloat) {
        let currentEnergy = getFrequencyEnergy()
        let now = Date()
        
        let sensitivity = Float(settings.circularSensitivity / 100.0) // 0.01...1.0
        
        // 1. Smoothly follow signal energy for ambient glow
        if currentEnergy > ambientEnergy {
            ambientEnergy += (currentEnergy - ambientEnergy) * 0.4
        } else {
            ambientEnergy += (currentEnergy - ambientEnergy) * 0.08
        }
        
        // 2. Adaptive beat detection parameters:
        // Sensitivity 1% (min): only very strong bass hits and drops (>0.79), jump 1.64x.
        // Sensitivity 50% (mid): clear rhythmic beats (>0.45), jump 1.38x.
        // Sensitivity 100% (max): soft sounds and quiet tracks (>0.10), jump 1.10x.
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
        
        // 3. Strict transient (beat) detection:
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
    
    private func updateRollingAverage(_ energy: Float) {
        if energy > rollingAverage {
            rollingAverage += (energy - rollingAverage) * 0.05
        } else {
            rollingAverage += (energy - rollingAverage) * 0.02
        }
    }
    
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
    
    private func getFrequencyEnergy() -> Float {
        let data = !spectrumData.isEmpty ? spectrumData : visEngine.spectrumData
        
        var energy: Float = 0
        if data.count >= 32 {
            func sliceEnergy(_ range: Range<Int>) -> Float {
                let slice = data[range]
                let maxVal = slice.max() ?? 0
                let avgVal = slice.reduce(0, +) / Float(slice.count)
                return maxVal * 0.6 + avgVal * 0.4
            }
            
            switch settings.circularFrequencyRange {
            case "sub_bass":  energy = sliceEnergy(0..<7)   // 30 - 144 Hz (sub-bass and kick)
            case "bass":      energy = sliceEnergy(0..<11)  // 30 - 260 Hz (bass and rhythm section)
            case "drums":     energy = sliceEnergy(3..<14)  // 54 - 468 Hz (drums and snare)
            case "vocals":    energy = sliceEnergy(9..<22)  // 175 - 2736 Hz (vocals and instruments)
            case "melody":    energy = sliceEnergy(12..<26) // 316 - 5998 Hz (lead and melody)
            case "high_hats": energy = sliceEnergy(23..<32) // 3.3 - 16 kHz (hi-hats and cymbals)
            case "full":      energy = sliceEnergy(0..<32)  // Full spectrum
            default:          energy = sliceEnergy(0..<11)
            }
        }
        
        // Fallback to real-time waveform amplitude if the spectrum is temporarily empty
        if energy < 0.01 {
            let waves = !waveformData.isEmpty ? waveformData : visEngine.waveformData
            if let maxAmp = waves.max(), maxAmp > 0.01 {
                energy = maxAmp
            }
        }
        
        return energy
    }
}

// MARK: - Visualization Settings

/// Popover view for adjusting circular visualization sensitivity and target frequency band.
struct CircularVisualizationSettingsView: View {
    @ObservedObject private var settings = SettingsManager.shared
    
    let ranges: [(key: String, labelKey: String)] = [
        ("sub_bass", "circ_freq_sub_bass"),
        ("bass", "circ_freq_bass"),
        ("drums", "circ_freq_drums"),
        ("vocals", "circ_freq_vocals"),
        ("melody", "circ_freq_melody"),
        ("high_hats", "circ_freq_high_hats"),
        ("full", "circ_freq_full")
    ]
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedStringKey("circular_settings_title"))
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(settings.textMain)
            
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(LocalizedStringKey("circ_sensitivity"))
                        .font(.system(size: 11))
                        .foregroundColor(settings.textMuted)
                    Spacer()
                    Text((settings.circularSensitivity / 100).formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(settings.accent)
                }
                Slider(value: Binding(
                    get: { settings.circularSensitivity },
                    set: { settings.setCircularSensitivity($0) }
                ), in: 1...100, step: 1)
                .tint(settings.accent)
                
                Text(LocalizedStringKey("circ_sensitivity_hint"))
                    .font(.system(size: 9))
                    .foregroundColor(settings.textMuted.opacity(0.5))
            }
            
            Divider()
                .background(Color.white.opacity(0.1))
            
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey("circ_react_to"))
                    .font(.system(size: 11))
                    .foregroundColor(settings.textMuted)
                
                Picker("", selection: Binding(
                    get: { settings.circularFrequencyRange },
                    set: { settings.setCircularFrequencyRange($0) }
                )) {
                    ForEach(ranges, id: \.key) { range in
                        Text(LocalizedStringKey(range.labelKey)).tag(range.key)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(width: 260)
        .background(settings.darkBg)
    }
}

#endif
