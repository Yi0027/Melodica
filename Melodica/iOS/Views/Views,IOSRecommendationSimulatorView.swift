// Views,IOSRecommendationSimulatorView.swift
// Interactive recommendation engine simulator and per-track statistics inspector for iOS Developer Mode.

#if os(iOS)
import SwiftUI

/// Developer simulator for seeding listening scenarios, overriding time/weekday context, and inspecting track scoring on iOS.
struct IOSRecommendationSimulatorView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject private var theme = IOSThemeManager.shared

    enum SimulatorTab: String, CaseIterable, Identifiable {
        case mixed
        case sections
        case inspector

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .mixed: return "dev_sim_tab_mixed"
            case .sections: return "dev_sim_tab_sections"
            case .inspector: return "dev_sim_tab_inspector"
            }
        }
    }

    enum SimulatedHourOption: String, CaseIterable, Identifiable {
        case system
        case morning
        case day
        case evening
        case night

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .system: return "dev_sim_time_system"
            case .morning: return "dev_sim_time_morning"
            case .day: return "dev_sim_time_day"
            case .evening: return "dev_sim_time_evening"
            case .night: return "dev_sim_time_night"
            }
        }

        var hourValue: Int? {
            switch self {
            case .system: return nil
            case .morning: return 8
            case .day: return 14
            case .evening: return 20
            case .night: return 2
            }
        }
    }

    enum SimulatedDayOption: String, CaseIterable, Identifiable {
        case system
        case weekday
        case weekend

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .system: return "dev_sim_day_system"
            case .weekday: return "dev_sim_day_weekday"
            case .weekend: return "dev_sim_day_weekend"
            }
        }

        var weekdayValue: Int? {
            switch self {
            case .system: return nil
            case .weekday: return 3
            case .weekend: return 6
            }
        }
    }

    @State private var sections: [RecommendationSection] = []
    @State private var mixedItems: [RecommendationItem] = []
    @State private var calculationTimeMs: Double = 0
    @State private var isCalculating: Bool = false

    @State private var selectedTab: SimulatorTab = .mixed
    @State private var simulatedHourOption: SimulatedHourOption = .system
    @State private var simulatedDayOption: SimulatedDayOption = .system

    @State private var searchTrackQuery: String = ""
    @State private var inspectedTrackStats: (track: Track, stats: TrackStatistics)? = nil

    private var inspectorFilteredTracks: [Track] {
        let q = searchTrackQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(libraryVM.tracks.filter { track in
            q.isEmpty ||
            track.title.localizedCaseInsensitiveContains(q) ||
            track.artist.localizedCaseInsensitiveContains(q) ||
            track.album.localizedCaseInsensitiveContains(q)
        }.prefix(50))
    }

    var body: some View {
        List {
            // Scenarios Section
            Section(header: Text(LocalizedStringKey("dev_sim_scenarios"))) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SimulationScenario.allCases) { scenario in
                            Button {
                                applyScenario(scenario)
                            } label: {
                                Text(scenario.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(theme.accentColor.opacity(0.14))
                                    .foregroundColor(theme.accentColor)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // Context Override & Actions Section
            Section(header: Text(LocalizedStringKey("dev_sim_context"))) {
                Picker(LocalizedStringKey("dev_sim_time"), selection: $simulatedHourOption) {
                    ForEach(SimulatedHourOption.allCases) { opt in
                        Text(LocalizedStringKey(opt.titleKey)).tag(opt)
                    }
                }
                .onChange(of: simulatedHourOption) { _, _ in
                    updateTimeContext()
                }

                Picker(LocalizedStringKey("dev_sim_day"), selection: $simulatedDayOption) {
                    ForEach(SimulatedDayOption.allCases) { opt in
                        Text(LocalizedStringKey(opt.titleKey)).tag(opt)
                    }
                }
                .onChange(of: simulatedDayOption) { _, _ in
                    updateTimeContext()
                }

                HStack {
                    Button {
                        recompute()
                    } label: {
                        Label(LocalizedStringKey("dev_sim_recompute"), systemImage: "arrow.clockwise")
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if isCalculating {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(String(format: "%.1f ms", calculationTimeMs))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(theme.accentColor.opacity(0.12))
                            .cornerRadius(6)
                    }
                }

                Button(role: .destructive) {
                    resetStatistics()
                } label: {
                    Label(LocalizedStringKey("dev_reset_stats"), systemImage: "trash")
                }
            }

            // Mode Segmented Picker
            Section {
                Picker(LocalizedStringKey("view"), selection: $selectedTab) {
                    ForEach(SimulatorTab.allCases) { tab in
                        Text(LocalizedStringKey(tab.titleKey)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
            }

            // Mode Content
            switch selectedTab {
            case .mixed:
                mixedFeedSection
            case .sections:
                sectionsBreakdownSection
            case .inspector:
                trackInspectorSections
            }
        }
        .navigationTitle(LocalizedStringKey("dev_simulator_title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            recompute()
        }
    }

    // MARK: - Mixed Feed

    @ViewBuilder
    private var mixedFeedSection: some View {
        Section(header: Text(LocalizedStringKey("dev_sim_tab_mixed"))) {
            if mixedItems.isEmpty {
                Text(LocalizedStringKey("dev_sim_empty"))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(mixedItems.enumerated()), id: \.element.id) { idx, item in
                    HStack(spacing: 10) {
                        Text("#\(idx + 1)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                            .frame(width: 30, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.track.title)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            Text(item.track.artist)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Label(LocalizedStringKey(item.type.titleKey), systemImage: item.type.icon)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(theme.accentColor)
                                if !item.reason.isEmpty {
                                    Text("• \(item.reason)")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer()

                        Text(String(format: "%.1f", item.score))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Sections Breakdown

    @ViewBuilder
    private var sectionsBreakdownSection: some View {
        Section(header: Text(LocalizedStringKey("dev_sim_tab_sections"))) {
            if sections.isEmpty {
                Text(LocalizedStringKey("dev_sim_empty"))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            } else {
                ForEach(sections) { section in
                    DisclosureGroup {
                        ForEach(section.items) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.track.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Text("\(item.track.artist)\(item.reason.isEmpty ? "" : " • \(item.reason)")")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(String(format: "%.1f", item.score))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(theme.accentColor)
                            }
                        }
                    } label: {
                        HStack {
                            Image(systemName: section.type.icon)
                                .foregroundColor(theme.accentColor)
                            Text(section.title)
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text("\(section.items.count)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Track Inspector

    @ViewBuilder
    private var trackInspectorSections: some View {
        if let inspected = inspectedTrackStats {
            Section(
                header: HStack {
                    Text(inspected.track.title)
                    Spacer()
                    Button(LocalizedStringKey("clear")) {
                        inspectedTrackStats = nil
                    }
                    .font(.system(size: 12))
                }
            ) {
                trackDiagnosticsDetails(track: inspected.track, stats: inspected.stats)
            }
        }

        Section(header: Text(LocalizedStringKey("dev_sim_tab_inspector"))) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField(LocalizedStringKey("search_placeholder"), text: $searchTrackQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchTrackQuery.isEmpty {
                    Button {
                        searchTrackQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(inspectorFilteredTracks) { track in
                Button {
                    inspect(track: track)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if let rating = track.rating, rating > 0 {
                            Text(String(repeating: "★", count: track.starRating))
                                .font(.system(size: 11))
                                .foregroundColor(theme.accentColor)
                        }
                        if inspectedTrackStats?.track.id == track.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(theme.accentColor)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trackDiagnosticsDetails(track: Track, stats: TrackStatistics) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.artist)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                Spacer()
                if stats.blockReason != nil {
                    Text(LocalizedStringKey("dev_sim_blocked"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.14))
                        .clipShape(Capsule())
                } else {
                    Text(LocalizedStringKey("dev_sim_eligible"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.14))
                        .clipShape(Capsule())
                }
            }

            if let reason = stats.blockReason {
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundColor(.red)

                Button {
                    Task {
                        await TrackStatisticsService.shared.unblockTrack(track: track)
                        inspect(track: track)
                        recompute()
                        NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
                    }
                } label: {
                    Label(LocalizedStringKey("dev_unblock_track"), systemImage: "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.accentColor)
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                diagnosticCell(titleKey: "dev_sim_plays", value: "\(stats.playCount)")
                diagnosticCell(titleKey: "dev_sim_skips", value: "\(stats.skipCount)")
                diagnosticCell(titleKey: "dev_sim_listened", value: String(format: "%.0f s", stats.totalTimeListened))
                diagnosticCell(titleKey: "dev_sim_last_played", value: stats.lastPlayedDate?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                diagnosticCell(titleKey: "rating", value: track.rating != nil ? "\(track.rating!) (\(track.starRating)★)" : "—")
                diagnosticCell(titleKey: "tag_genre", value: track.genre ?? "—")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedStringKey("dev_sim_hourly"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<24, id: \.self) { h in
                        let val = stats.timeOfDay.indices.contains(h) ? stats.timeOfDay[h] : 0
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(val > 0 ? theme.accentColor : Color(uiColor: .tertiarySystemFill))
                            .frame(maxWidth: .infinity)
                            .frame(height: max(4, min(28, CGFloat(val) * 6)))
                    }
                }
                .frame(height: 30)
            }

            let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            HStack(spacing: 6) {
                ForEach(0..<7, id: \.self) { d in
                    let val = stats.dayOfWeek.indices.contains(d) ? stats.dayOfWeek[d] : 0
                    VStack(spacing: 2) {
                        Text(days[d])
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                        Text("\(val)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(val > 0 ? theme.accentColor : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color(uiColor: .secondarySystemFill))
                    .cornerRadius(6)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func diagnosticCell(titleKey: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(titleKey))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemFill))
        .cornerRadius(8)
    }

    // MARK: - Actions

    private func recompute() {
        isCalculating = true
        let start = CFAbsoluteTimeGetCurrent()
        let tracks = libraryVM.tracks

        Task {
            let service = RecommendationService.shared
            await service.invalidateCache()
            let (builtSections, mixed) = await service.buildAll(
                from: tracks,
                sectionLimit: 10,
                mixedLimit: 30
            )
            let duration = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            await MainActor.run {
                self.sections = builtSections
                self.mixedItems = mixed
                self.calculationTimeMs = duration
                self.isCalculating = false
            }
        }
    }

    private func applyScenario(_ scenario: SimulationScenario) {
        isCalculating = true
        HapticFeedbackService.shared.selection()
        Task {
            await TrackStatisticsService.shared.seedSimulation(tracks: libraryVM.tracks, scenario: scenario)
            recompute()
            NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
        }
    }

    private func updateTimeContext() {
        Task {
            await RecommendationService.shared.setSimulatedContext(
                hour: simulatedHourOption.hourValue,
                weekday: simulatedDayOption.weekdayValue
            )
            recompute()
            NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
        }
    }

    private func resetStatistics() {
        HapticFeedbackService.shared.notification(.warning)
        Task {
            await TrackStatisticsService.shared.resetAll()
            recompute()
            NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
        }
    }

    private func inspect(track: Track) {
        Task {
            let stat = await TrackStatisticsService.shared.statistics(for: track) ?? TrackStatistics(trackHash: TrackStatisticsService.hash(for: track))
            await MainActor.run {
                self.inspectedTrackStats = (track, stat)
            }
        }
    }
}
#endif
