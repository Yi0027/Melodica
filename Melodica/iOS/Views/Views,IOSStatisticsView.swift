// Views,IOSStatisticsView.swift
// Comprehensive Library Statistics screen for iOS showing totals, metadata coverage, formats, and top rankings.

#if os(iOS)
import SwiftUI

/// Presents aggregated library statistics including track counts, ReplayGain/lyrics coverage, formats, and top artists/albums/genres.
struct IOSStatisticsView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var statistics: LibraryStatistics?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let stats = statistics, stats.totalTracks > 0 {
                        // 1. Library Overview Cards Grid
                        overviewSection(stats)

                        // 2. Coverage Bars (ReplayGain, Artwork, Lyrics)
                        coverageSection(stats)

                        // 3. Lyrics Details Breakdown
                        lyricsBreakdownSection(stats)

                        // 4. Audio Formats Distribution
                        formatsSection(stats)

                        // 5. Top Artists
                        topListSection(
                            titleKey: "stat_top_artists",
                            icon: "person.2.fill",
                            entries: stats.topArtists
                        )

                        // 6. Top Albums
                        topListSection(
                            titleKey: "stat_top_albums",
                            icon: "opticaldisc",
                            entries: stats.topAlbums
                        )

                        // 7. Top Genres
                        topListSection(
                            titleKey: "stat_top_genres",
                            icon: "tag.fill",
                            entries: stats.topGenres
                        )
                    } else {
                        emptyStateView
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(LocalizedStringKey("stat_library"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey("done")) {
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.accentColor)
                }
            }
            .onAppear {
                loadStatistics()
            }
        }
    }

    private func loadStatistics() {
        if let cached = LibraryStatisticsService.shared.loadCached(), cached.totalTracks > 0 {
            statistics = cached
        } else if !libraryVM.tracks.isEmpty {
            let computed = LibraryStatisticsService.shared.calculate(from: libraryVM.tracks)
            statistics = computed
            LibraryStatisticsService.shared.rebuildAndSave(tracks: libraryVM.tracks)
        }
    }

    // MARK: - 1. Overview Grid

    private func overviewSection(_ stats: LibraryStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey("stats_overview"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                statCard(titleKey: "stat_tracks", value: "\(stats.totalTracks)", icon: "music.note.list")
                statCard(titleKey: "stat_albums", value: "\(stats.albumCount)", icon: "opticaldisc")
                statCard(titleKey: "stat_artists", value: "\(stats.artistCount)", icon: "person.2.fill")
                statCard(titleKey: "stat_genres", value: "\(stats.genreCount)", icon: "tag.fill")
                statCard(titleKey: "stat_total_duration", value: stats.formattedTotalDuration, icon: "clock.fill")
                statCard(titleKey: "stat_average_duration", value: stats.formattedAverageDuration, icon: "timer")
                statCard(titleKey: "stat_file_size", value: stats.formattedFileSize, icon: "externaldrive.fill")
            }
        }
    }

    private func statCard(titleKey: String, value: String, icon: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(theme.accentColor.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(theme.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(titleKey))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(Color(uiColor: .label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer()
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 2. Coverage Bars

    private func coverageSection(_ stats: LibraryStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey("stat_coverage"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)

            VStack(spacing: 14) {
                coverageRow(
                    labelKey: "stat_replaygain",
                    value: stats.replayGainTracks,
                    total: stats.totalTracks,
                    icon: "dial.low.fill"
                )
                coverageRow(
                    labelKey: "stat_artwork",
                    value: stats.artworkTracks,
                    total: stats.totalTracks,
                    icon: "photo.fill"
                )
                coverageRow(
                    labelKey: "stat_lyrics",
                    value: stats.lyricsTracks,
                    total: stats.totalTracks,
                    icon: "quote.bubble.fill"
                )
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func coverageRow(labelKey: String, value: Int, total: Int, icon: String) -> some View {
        let percent = total > 0 ? (Double(value) / Double(total)) : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.accentColor)
                Text(LocalizedStringKey(labelKey))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color(uiColor: .label))

                Spacer()

                Text("\(value) / \(total) (\(Int(percent * 100))%)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 7)

                    Capsule()
                        .fill(theme.accentColor)
                        .frame(width: max(0, min(geo.size.width, geo.size.width * CGFloat(percent))), height: 7)
                }
            }
            .frame(height: 7)
        }
    }

    // MARK: - 3. Lyrics Details Breakdown

    private func lyricsBreakdownSection(_ stats: LibraryStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey("stat_lyrics_details"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)

            VStack(spacing: 10) {
                HStack {
                    Text(LocalizedStringKey("stat_embedded_lyrics"))
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    Text("\(stats.embeddedLyricsTracks)")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.accentColor)
                }

                Divider()

                HStack {
                    Text(LocalizedStringKey("stat_lrc_lyrics"))
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    Text("\(stats.lrcLyricsTracks)")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.accentColor)
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - 4. Audio Formats

    private func formatsSection(_ stats: LibraryStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey("stat_formats"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)

            VStack(spacing: 12) {
                ForEach(stats.formatCounts.sorted { $0.value > $1.value }, id: \.key) { format, count in
                    let percent = stats.totalTracks > 0 ? (Double(count) / Double(stats.totalTracks)) : 0
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(format.uppercased())
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(Color(uiColor: .label))

                            Spacer()

                            Text("\(count) (\(Int(percent * 100))%)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(height: 6)

                                Capsule()
                                    .fill(theme.accentColor)
                                    .frame(width: max(0, min(geo.size.width, geo.size.width * CGFloat(percent))), height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    // MARK: - 5. Top Lists (Artists, Albums, Genres)

    private func topListSection(titleKey: String, icon: String, entries: [TopEntry]) -> some View {
        Group {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.system(size: 13))
                            .foregroundColor(theme.accentColor)
                        Text(LocalizedStringKey(titleKey))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                    }
                    .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(entries.prefix(10).enumerated()), id: \.element.id) { idx, entry in
                            HStack(spacing: 12) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .frame(width: 24, alignment: .leading)

                                Text(entry.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(Color(uiColor: .label))
                                    .lineLimit(1)

                                Spacer()

                                Text("\(entry.count)")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundColor(theme.accentColor)
                            }
                            .padding(.vertical, 10)

                            if idx < min(entries.count, 10) - 1 {
                                Divider()
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 42))
                .foregroundColor(.secondary)
            Text(LocalizedStringKey("stat_not_built"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(Color(uiColor: .label))
            Text(LocalizedStringKey("stat_rescan_hint"))
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 80)
    }
}
#endif
