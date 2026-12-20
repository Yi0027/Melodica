// MelodicaWatchWidgets,MelodicaWatchWidgets.swift
// watchOS WidgetKit complications and Smart Stack widget displaying Now Playing state synced from WatchSessionClient.

import WidgetKit
import SwiftUI
import UIKit

/// Timeline entry containing the latest Watch companion state and optional artwork thumbnail.
struct MelodicaWatchWidgetEntry: TimelineEntry {
    let date: Date
    let state: WatchPlayerStatePayload
    let artworkData: Data?

    var progressFraction: Double {
        guard state.hasTrack, state.duration > 0 else { return 0 }
        let elapsed = state.liveElapsedTime(at: date)
        return min(max(elapsed / state.duration, 0), 1)
    }

    var accentColor: Color {
        Self.colorFromHex(state.accentHex) ?? Color(red: 0.98, green: 0.176, blue: 0.282)
    }

    private static func colorFromHex(_ hexString: String) -> Color? {
        let hex = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&int) else { return nil }
        let r, g, b, a: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255.0
            g = Double((int >> 16) & 0xFF) / 255.0
            b = Double((int >> 8) & 0xFF) / 255.0
            a = Double(int & 0xFF) / 255.0
        default:
            return nil
        }
        return Color(red: r, green: g, blue: b, opacity: a)
    }
}

/// Provides timeline updates backed by the Watch App Group container (`group.-23.Melodica.watch`).
struct MelodicaWatchTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MelodicaWatchWidgetEntry {
        var sample = WatchPlayerStatePayload.empty
        sample.trackID = "sample"
        sample.title = "Melodica"
        sample.artist = "Hi-Res Player"
        sample.audioFormat = "FLAC"
        sample.duration = 240
        sample.elapsedTime = 90
        return MelodicaWatchWidgetEntry(date: Date(), state: sample, artworkData: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (MelodicaWatchWidgetEntry) -> Void) {
        completion(loadCurrentEntry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MelodicaWatchWidgetEntry>) -> Void) {
        let now = Date()
        let base = loadCurrentEntry(at: now)

        if base.state.isPlaying && base.state.duration > 0 {
            var entries: [MelodicaWatchWidgetEntry] = []
            for step in 0..<8 {
                let offset = TimeInterval(step * 15)
                let entryDate = now.addingTimeInterval(offset)
                entries.append(MelodicaWatchWidgetEntry(date: entryDate, state: base.state, artworkData: base.artworkData))
            }
            let refreshDate = now.addingTimeInterval(120)
            completion(Timeline(entries: entries, policy: .after(refreshDate)))
        } else {
            let nextUpdate = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
            completion(Timeline(entries: [base], policy: .after(nextUpdate)))
        }
    }

    private func loadCurrentEntry(at date: Date) -> MelodicaWatchWidgetEntry {
        let suite = UserDefaults(suiteName: WatchBridgeKeys.watchAppGroup) ?? UserDefaults.standard
        let decoder = JSONDecoder()

        let state: WatchPlayerStatePayload
        if let data = suite.data(forKey: WatchBridgeKeys.widgetStateDefaultsKey),
           let decoded = try? decoder.decode(WatchPlayerStatePayload.self, from: data) {
            state = decoded
        } else {
            state = .empty
        }

        var artData: Data? = nil
        if state.hasTrack,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WatchBridgeKeys.watchAppGroup) {
            let artURL = container.appendingPathComponent(WatchBridgeKeys.widgetArtworkFileName)
            artData = try? Data(contentsOf: artURL)
        }

        return MelodicaWatchWidgetEntry(date: date, state: state, artworkData: artData)
    }
}

/// Renders Watch face complications and Smart Stack cards for Melodica.
struct MelodicaWatchWidgetEntryView: View {
    var entry: MelodicaWatchTimelineProvider.Entry
    @Environment(\.widgetFamily) private var family

    private var state: WatchPlayerStatePayload { entry.state }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                circularView
            case .accessoryCorner:
                cornerView
            case .accessoryInline:
                inlineView
            case .accessoryRectangular:
                rectangularView
            @unknown default:
                rectangularView
            }
        }
        .containerBackground(.clear, for: .widget)
    }

    // MARK: - Accessory Circular

    private var circularView: some View {
        Gauge(value: entry.progressFraction, in: 0...1) {
            Text("Melodica")
        } currentValueLabel: {
            Image(systemName: state.hasTrack ? (state.isPlaying ? "waveform" : "pause.fill") : "music.note")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(entry.accentColor)
                .widgetAccentable()
        }
        .gaugeStyle(.accessoryCircular)
        .tint(entry.accentColor)
    }

    // MARK: - Accessory Corner

    private var cornerView: some View {
        Image(systemName: state.hasTrack ? (state.isPlaying ? "waveform" : "pause.fill") : "music.note")
            .font(.system(size: 20, weight: .bold))
            .foregroundColor(entry.accentColor)
            .widgetAccentable()
            .widgetLabel {
                if state.hasTrack {
                    Text(state.title)
                } else {
                    Text("Melodica")
                }
            }
    }

    // MARK: - Accessory Inline

    private var inlineView: some View {
        HStack(spacing: 4) {
            Image(systemName: state.isPlaying ? "waveform" : "music.note")
            if state.hasTrack {
                let line = state.artist.isEmpty ? state.title : "\(state.artist) — \(state.title)"
                Text(line)
            } else {
                Text("Melodica")
            }
        }
    }

    // MARK: - Accessory Rectangular (Face & Smart Stack)

    private var rectangularView: some View {
        HStack(spacing: 8) {
            if let artData = entry.artworkData, let img = UIImage(data: artData) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(entry.accentColor.opacity(0.25))
                    Image(systemName: state.hasTrack ? "waveform" : "music.note")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(entry.accentColor)
                        .widgetAccentable()
                }
                .frame(width: 36, height: 36)
            }

            VStack(alignment: .leading, spacing: 2) {
                if state.hasTrack {
                    HStack(spacing: 4) {
                        Text(state.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        if !state.audioFormat.isEmpty {
                            Text(state.audioFormat)
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(entry.accentColor.opacity(0.28))
                                .clipShape(Capsule())
                        }
                    }

                    Text(state.artist.isEmpty ? NSLocalizedString("unknown_artist", comment: "") : state.artist)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    ProgressView(value: entry.progressFraction)
                        .tint(entry.accentColor)
                        .padding(.top, 1)
                } else {
                    Text("Melodica")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(LocalizedStringKey("not_playing"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Widget configuration for watchOS face complications and Smart Stack.
struct MelodicaWatchNowPlayingWidget: Widget {
    let kind: String = "MelodicaWatchNowPlayingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MelodicaWatchTimelineProvider()) { entry in
            MelodicaWatchWidgetEntryView(entry: entry)
        }
        .configurationDisplayName(LocalizedStringKey("watch_widget_name"))
        .description(LocalizedStringKey("watch_widget_description"))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular
        ])
    }
}

/// watchOS WidgetKit bundle entry point.
@main
struct MelodicaWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MelodicaWatchNowPlayingWidget()
    }
}
