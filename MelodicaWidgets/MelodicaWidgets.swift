// MelodicaWidgets.swift
// Home Screen small and medium Now Playing widgets displaying artwork, format badges, and playback controls.

import WidgetKit
import SwiftUI
import AppIntents

/// Timeline provider reading current track metadata and artwork from the shared App Group container.
struct MelodicaTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MelodicaWidgetEntry {
        MelodicaWidgetEntry(
            date: Date(),
            hasTrack: false,
            title: "Melodica",
            artist: "Not Playing",
            album: "",
            isPlaying: false,
            audioFormat: "",
            accentHex: "#FF3366",
            artworkData: nil
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (MelodicaWidgetEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MelodicaWidgetEntry>) -> Void) {
        let entry = currentEntry()
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date()
        let timeline = Timeline(entries: [entry], policy: .after(nextUpdate))
        completion(timeline)
    }

    private func currentEntry() -> MelodicaWidgetEntry {
        let suite = UserDefaults(suiteName: "group.-23.Melodica") ?? UserDefaults.standard
        let hasTrack = suite.bool(forKey: "widget_hasTrack")
        let isPlaying = suite.bool(forKey: "widget_isPlaying")
        let title = suite.string(forKey: "widget_title") ?? ""
        let artist = suite.string(forKey: "widget_artist") ?? ""
        let album = suite.string(forKey: "widget_album") ?? ""
        let format = suite.string(forKey: "widget_format") ?? ""
        let accent = suite.string(forKey: "widget_accentHex") ?? "#FF3366"

        var artData: Data? = nil
        if hasTrack, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.-23.Melodica") {
            let artURL = container.appendingPathComponent("now_playing_art.jpg")
            artData = try? Data(contentsOf: artURL)
        }

        return MelodicaWidgetEntry(
            date: Date(),
            hasTrack: hasTrack && !title.isEmpty,
            title: title.isEmpty ? "Melodica" : title,
            artist: artist.isEmpty ? "Not Playing" : artist,
            album: album,
            isPlaying: isPlaying,
            audioFormat: format,
            accentHex: accent,
            artworkData: artData
        )
    }
}

struct MelodicaWidgetEntry: TimelineEntry {
    let date: Date
    let hasTrack: Bool
    let title: String
    let artist: String
    let album: String
    let isPlaying: Bool
    let audioFormat: String
    let accentHex: String
    let artworkData: Data?
}

struct MelodicaWidgetEntryView: View {
    var entry: MelodicaTimelineProvider.Entry
    @Environment(\.widgetFamily) var family

    private var accentColor: Color {
        Color(hexString: entry.accentHex)
    }

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        default:
            mediumView
        }
    }

    // MARK: - Small Widget View

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entry.hasTrack {
                // Top row: Artwork + Format badge
                HStack(alignment: .top) {
                    artworkImage(size: 40, cornerRadius: 8)

                    Spacer()

                    if !entry.audioFormat.isEmpty {
                        Text(entry.audioFormat)
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                            .foregroundColor(.white)
                    }
                }

                Spacer(minLength: 2)

                // Track Title & Artist
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(2)

                    Text(entry.artist)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.70))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // Transport Controls: Only Icons (No text labels)
                HStack(spacing: 6) {
                    Button(intent: WidgetSkipPreviousIntent()) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)

                    Button(intent: WidgetPlayPauseIntent()) {
                        Image(systemName: entry.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(accentColor)
                            .clipShape(Circle())
                            .shadow(color: accentColor.opacity(0.35), radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)

                    Button(intent: WidgetSkipNextIntent()) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.12))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                // Idle State - Clean & Minimal
                ZStack {
                    Circle()
                        .fill(accentColor.opacity(0.18))
                    Image(systemName: "music.note")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(accentColor)
                }
                .frame(width: 40, height: 40)

                Spacer()

                Text("Melodica")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Text("Not Playing")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))

                Spacer()

                Button(intent: WidgetPlayPauseIntent()) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(accentColor)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .containerBackground(for: .widget) {
            Color(red: 0.08, green: 0.08, blue: 0.10)
        }
    }

    // MARK: - Medium Widget View

    private var mediumView: some View {
        HStack(spacing: 14) {
            if entry.hasTrack {
                // Left: Album Artwork
                artworkImage(size: 86, cornerRadius: 14)

                // Right: Details and Controls
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        if !entry.audioFormat.isEmpty {
                            Text(entry.audioFormat)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Capsule())
                                .foregroundColor(.white)
                        }

                        Spacer()

                        if entry.isPlaying {
                            HStack(alignment: .bottom, spacing: 1.5) {
                                RoundedRectangle(cornerRadius: 1).frame(width: 2, height: 7)
                                RoundedRectangle(cornerRadius: 1).frame(width: 2, height: 12)
                                RoundedRectangle(cornerRadius: 1).frame(width: 2, height: 8)
                            }
                            .foregroundColor(accentColor)
                        }
                    }

                    Text(entry.title)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(entry.artist + (entry.album.isEmpty ? "" : " — \(entry.album)"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.70))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    // Transport Controls Row: Only Icons (No wrapped text)
                    HStack(spacing: 14) {
                        Button(intent: WidgetSkipPreviousIntent()) {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white.opacity(0.9))
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Button(intent: WidgetPlayPauseIntent()) {
                            Image(systemName: entry.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(accentColor)
                                .clipShape(Circle())
                                .shadow(color: accentColor.opacity(0.4), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)

                        Button(intent: WidgetSkipNextIntent()) {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white.opacity(0.9))
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Spacer()
                    }
                }
            } else {
                // Idle State - Clean & Minimal
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                    Image(systemName: "music.note")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundColor(accentColor)
                }
                .frame(width: 76, height: 76)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Melodica")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(.white)

                    Text("Not Playing")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))

                    Spacer(minLength: 6)

                    Button(intent: WidgetPlayPauseIntent()) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text("Resume")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                        .background(accentColor)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(14)
        .containerBackground(for: .widget) {
            Color(red: 0.08, green: 0.08, blue: 0.10)
        }
    }

    // MARK: - Artwork View Builder

    @ViewBuilder
    private func artworkImage(size: CGFloat, cornerRadius: CGFloat) -> some View {
        if let data = entry.artworkData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: accentColor.opacity(0.3), radius: 6, x: 0, y: 2)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundColor(accentColor)
            }
            .frame(width: size, height: size)
        }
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

struct MelodicaWidgets: Widget {
    let kind: String = "MelodicaWidgets"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MelodicaTimelineProvider()) { entry in
            MelodicaWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Melodica Now Playing")
        .description("Quick playback controls and track information.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
