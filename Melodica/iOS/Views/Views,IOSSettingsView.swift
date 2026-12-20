// Views,IOSSettingsView.swift
// Multi-tab settings view for iOS covering General, Theme, Audio DSP, Lyrics, Library folders, and Artwork presets.

#if os(iOS)
import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// Presents the tabbed iOS application settings interface.
struct IOSSettingsView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject private var settings = SettingsManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var presetManager = ArtworkPresetManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Int = 0
    @State private var settingsSearchText: String = ""
    @State private var targetPresetGroup: ArtworkPresetGroup? = nil
    @State private var showPresetPhotoPicker: Bool = false
    @State private var selectedPresetPhotoItems: [PhotosPickerItem] = []
    @State private var showPresetFilePicker: Bool = false
    @State private var feedbackMessage: String? = nil
    @State private var feedbackTimer: Task<Void, Never>? = nil

    @State private var selectedLRCTab: String = "general"

    private let lrcCategories: [(name: String, key: String, tags: [(tag: String, label: String)])] = [
        (NSLocalizedString("lrc_cat_general", comment: ""), "general", [
            ("orig", NSLocalizedString("lrc_tag_orig", comment: "")),
            ("trans", NSLocalizedString("lrc_tag_trans", comment: ""))
        ]),
        (NSLocalizedString("lrc_cat_languages", comment: ""), "languages", [
            ("ja", "日本語"), ("en", "English"), ("ko", "한국어"), ("zh", "中文"),
            ("ru", "Русский"), ("uk", "Українська"), ("fr", "Français"), ("de", "Deutsch"),
            ("es", "Español"), ("it", "Italiano"), ("pt", "Português")
        ]),
        (NSLocalizedString("lrc_cat_pronunciation", comment: ""), "pronunciation", [
            ("ja-rom", "Romaji"), ("ja-furi", "ふりがな"), ("ja-hira", "ひらがな"),
            ("ko-rom", "Romaja"), ("zh-pinyin", "Pīnyīn"), ("zh-bpmf", "Bopomofo"),
            ("ru-lat", "Latin")
        ]),
        (NSLocalizedString("lrc_cat_special", comment: ""), "special", [
            ("lit", NSLocalizedString("lrc_tag_lit", comment: "")),
            ("note", NSLocalizedString("lrc_tag_note", comment: "")),
            ("inst", NSLocalizedString("lrc_tag_inst", comment: "")),
            ("bg", NSLocalizedString("lrc_tag_bg", comment: "")),
            ("rap", NSLocalizedString("lrc_tag_rap", comment: "")),
            ("chord", NSLocalizedString("lrc_tag_chord", comment: ""))
        ]),
        (NSLocalizedString("lrc_cat_metadata", comment: ""), "metadata", [])
    ]

    private func defaultColorForTag(_ tag: String) -> Color {
        switch tag {
        case "orig": return .white
        case "trans": return Color(hex: "#FFB8A8") ?? .white
        case "ja", "en", "ko", "zh", "ru", "uk", "fr", "de", "es", "it", "pt": return Color(hex: "#CCCCCC") ?? .white
        case "ja-rom", "ja-furi", "ja-hira", "ko-rom", "zh-pinyin", "zh-bpmf", "ru-lat": return Color(hex: "#A8C8E8") ?? .white
        case "inst": return Color(hex: "#B8B8D0") ?? .white
        case "bg": return Color(hex: "#C8C0A0") ?? .white
        case "rap": return Color(hex: "#FFB888") ?? .white
        case "chord": return Color(hex: "#98D898") ?? .white
        case "note": return Color(hex: "#D0C0E8") ?? .white
        case "lit": return Color(hex: "#FFE0A0") ?? .white
        default: return .white
        }
    }

    private func colorBindingForTag(_ tag: String) -> Binding<Color> {
        Binding(
            get: {
                if let hex = settings.lrcTagColors[tag], let c = Color(hex: hex) {
                    return c
                }
                return defaultColorForTag(tag)
            },
            set: { newColor in
                let hex = UIColor(newColor).toHex()
                settings.lrcTagColors[tag] = hex
                settings.save()
                NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
            }
        )
    }

    private var metadataColorBinding: Binding<Color> {
        Binding(
            get: {
                Color(hex: settings.lrcMetadataColor) ?? .gray
            },
            set: { newColor in
                let hex = UIColor(newColor).toHex()
                settings.setLRCMetadataColor(hex)
            }
        )
    }

    // Folder Picker & Alerts
    @State private var showResetSettingsAlert: Bool = false
    @State private var showFullResetAlert: Bool = false
    @State private var showResetSoundAlert: Bool = false
    @State private var showFolderPicker: Bool = false
    @State private var folderToDelete: URL? = nil
    @State private var showLRCModeHelp: Bool = false

    // Developer Mode
    @State private var showEnableDevAlert: Bool = false
    @State private var showResetDevStatsAlert: Bool = false
    @State private var blockedTracks: [(track: Track, reason: String)] = []

    // Artwork group creation
    @State private var showAddArtworkGroup: Bool = false
    @State private var newArtworkGroupName: String = ""

    // Equalizer preset editor push route
    @State private var presetEditorRoute: IOSEQPresetEditorRoute? = nil

    private let tabs: [(icon: String, title: String)] = [
        ("gearshape", "settings_tab_general"),
        ("paintbrush", "settings_tab_theme"),
        ("speaker.wave.2", "settings_tab_audio"),
        ("quote.bubble", "settings_tab_lyrics"),
        ("folder", "settings_tab_library"),
        ("photo.stack", "settings_tab_artwork"),
        ("hammer", "settings_tab_developer")
    ]

    private struct SettingsSearchItem: Identifiable {
        let id = UUID()
        let titleKey: String
        let tabIndex: Int
        let icon: String
        let keywords: String
        var requiresDevMode: Bool = false
    }

    private var allSearchItems: [SettingsSearchItem] {
        [
            SettingsSearchItem(titleKey: "language", tabIndex: 0, icon: "globe", keywords: "language english russian язык locale"),
            SettingsSearchItem(titleKey: "grid_density", tabIndex: 0, icon: "square.grid.2x2", keywords: "grid density compact standard large tile size сетка размер"),
            SettingsSearchItem(titleKey: "recommendations", tabIndex: 0, icon: "sparkles", keywords: "recommendations intelligence statistics рекомендации статистика"),
            SettingsSearchItem(titleKey: "haptic_feedback", tabIndex: 0, icon: "iphone.radiowaves.left.and.right", keywords: "haptic vibration intensity вибрация отклик"),
            SettingsSearchItem(titleKey: "progress_performance", tabIndex: 0, icon: "speedometer", keywords: "timeline refresh rate progress performance обновление"),
            SettingsSearchItem(titleKey: "reset_all_settings", tabIndex: 0, icon: "arrow.counterclockwise", keywords: "reset defaults settings сброс настройки"),
            SettingsSearchItem(titleKey: "reset_app_button", tabIndex: 0, icon: "trash.circle", keywords: "full reset wipe data database полный сброс"),
            SettingsSearchItem(titleKey: "accent_color", tabIndex: 1, icon: "paintpalette", keywords: "theme accent color reset accent тема цвет акцент"),
            SettingsSearchItem(titleKey: "animation_style_title", tabIndex: 1, icon: "wand.and.stars", keywords: "animation style standard immersive motion inertia анимации иммерсивные"),
            SettingsSearchItem(titleKey: "live_activity_customization", tabIndex: 1, icon: "waveform.badge.magnifyingglass", keywords: "live activity dynamic island lock screen lyrics gapless экран блокировки"),
            SettingsSearchItem(titleKey: "replaygain", tabIndex: 2, icon: "dial.low", keywords: "replaygain normalization volume loudness громкость"),
            SettingsSearchItem(titleKey: "equalizer", tabIndex: 2, icon: "slider.horizontal.3", keywords: "eq equalizer presets frequency bands эквалайзер пресеты"),
            SettingsSearchItem(titleKey: "transitions", tabIndex: 2, icon: "arrow.triangle.swap", keywords: "gapless crossfade silence skip переходы кроссфейд тишина"),
            SettingsSearchItem(titleKey: "effects", tabIndex: 2, icon: "waveform", keywords: "reverb delay echo lowpass feedback эффекты реверберация эхо"),
            SettingsSearchItem(titleKey: "spatial_audio", tabIndex: 2, icon: "dot.radiowaves.left.and.right", keywords: "spatial audio distance elevation pan room пространственный звук"),
            SettingsSearchItem(titleKey: "lrc_mode_title", tabIndex: 3, icon: "quote.bubble", keywords: "lyrics lrc mode word highlight translation metadata tags colors текст перевод"),
            SettingsSearchItem(titleKey: "folder_scanning", tabIndex: 4, icon: "folder.badge.gearshape", keywords: "scan rescan folder monitoring watch visibility delete cache папки сканирование кэш"),
            SettingsSearchItem(titleKey: "artwork_presets", tabIndex: 5, icon: "photo.stack", keywords: "artwork presets groups photos обложки пресеты"),
            SettingsSearchItem(titleKey: "settings_tab_developer", tabIndex: 6, icon: "hammer", keywords: "developer mode debug диагностика разработчик"),
            SettingsSearchItem(titleKey: "dev_diagnostics_title", tabIndex: 6, icon: "stethoscope", keywords: "diagnostics tests audio tone self-test диагностика тесты", requiresDevMode: true),
            SettingsSearchItem(titleKey: "dev_simulator_title", tabIndex: 6, icon: "wand.and.stars", keywords: "simulator scenarios inspector recommendation симулятор инспектор", requiresDevMode: true),
            SettingsSearchItem(titleKey: "dev_blocked_tracks_section", tabIndex: 6, icon: "hand.raised", keywords: "blocked tracks unblock skip заблокированные разблокировать", requiresDevMode: true),
            SettingsSearchItem(titleKey: "dev_reset_stats", tabIndex: 6, icon: "trash", keywords: "reset listening statistics stats статистика сброс", requiresDevMode: true)
        ]
    }

    private var matchingSearchItems: [SettingsSearchItem] {
        let q = settingsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return allSearchItems.filter { item in
            if item.requiresDevMode && !settings.developerModeEnabled {
                return false
            }
            let localizedTitle = NSLocalizedString(item.titleKey, comment: "").lowercased()
            return localizedTitle.contains(q) || item.keywords.lowercased().contains(q)
        }
    }

    private var activeLyricColorBinding: Binding<Color> {
        Binding(
            get: {
                if let hex = settings.lrcActiveColor.isEmpty ? nil : settings.lrcActiveColor, let c = Color(hex: hex) {
                    return c
                }
                return settings.lyricActive
            },
            set: { newColor in
                let hex = UIColor(newColor).toHex()
                settings.setLRCActiveColor(hex)
            }
        )
    }

    private var inactiveLyricColorBinding: Binding<Color> {
        Binding(
            get: {
                if let hex = settings.lrcInactiveColor.isEmpty ? nil : settings.lrcInactiveColor, let c = Color(hex: hex) {
                    return c
                }
                return settings.lyricInactive
            },
            set: { newColor in
                let hex = UIColor(newColor).toHex()
                settings.setLRCInactiveColor(hex)
            }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !settingsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    List {
                        if matchingSearchItems.isEmpty {
                            Text(LocalizedStringKey("search_no_results"))
                                .font(.system(size: 14))
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(matchingSearchItems) { item in
                                Button {
                                    HapticFeedbackService.shared.selection()
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                        selectedTab = item.tabIndex
                                    }
                                    settingsSearchText = ""
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.icon)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(theme.accentColor)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(LocalizedStringKey(item.titleKey))
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(.primary)
                                            if tabs.indices.contains(item.tabIndex) {
                                                Text(LocalizedStringKey(tabs[item.tabIndex].title))
                                                    .font(.system(size: 12))
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    // Horizontal scrolling tab bar
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(0..<tabs.count, id: \.self) { index in
                                Button {
                                    HapticFeedbackService.shared.selection()
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                        selectedTab = index
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: tabs[index].icon)
                                            .font(.system(size: 13, weight: .semibold))
                                        Text(LocalizedStringKey(tabs[index].title))
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                    .foregroundColor(selectedTab == index ? .white : Color(uiColor: .label))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(
                                        selectedTab == index ?
                                            theme.accentColor :
                                            Color(uiColor: .secondarySystemBackground)
                                    )
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .background(Color(uiColor: .systemBackground))

                    Divider()

                    // Feedback Banner (when an action is triggered)
                    if let message = feedbackMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text(message)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color(uiColor: .label))
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.green.opacity(0.12))
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // Tab Content
                    TabView(selection: $selectedTab) {
                        generalTab.tag(0)
                        themeTab.tag(1)
                        audioTab.tag(2)
                        lyricsTab.tag(3)
                        libraryTab.tag(4)
                        artworkTab.tag(5)
                        developerTab.tag(6)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .navigationTitle(LocalizedStringKey("settings"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $settingsSearchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(LocalizedStringKey("settings_search_placeholder"))
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey("done")) {
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.accentColor)
                }
            }
            .iosEQPresetEditorDestination(route: $presetEditorRoute)
            .photosPicker(isPresented: $showPresetPhotoPicker, selection: $selectedPresetPhotoItems, maxSelectionCount: 20, matching: .images)
            .onChange(of: selectedPresetPhotoItems) { _, items in
                guard !items.isEmpty, let group = targetPresetGroup else { return }
                Task {
                    var addedCount = 0
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let img = UIImage(data: data) {
                            await MainActor.run {
                                presetManager.addArtwork(image: img, to: group)
                                addedCount += 1
                            }
                        }
                    }
                    await MainActor.run {
                        selectedPresetPhotoItems = []
                        if addedCount > 0 {
                            showFeedback(String(format: NSLocalizedString("presets_added_count", comment: ""), addedCount))
                        }
                    }
                }
            }
            .fileImporter(isPresented: $showPresetFilePicker, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    guard let group = targetPresetGroup else { return }
                    var addedCount = 0
                    for url in urls {
                        let didAccess = SecurityScopeManager.shared.startAccessing(url)
                        defer {
                            if didAccess {
                                SecurityScopeManager.shared.stopAccessing(url)
                            }
                        }
                        if let data = try? Data(contentsOf: url),
                           let img = UIImage(data: data) {
                            presetManager.addArtwork(image: img, to: group)
                            addedCount += 1
                        }
                    }
                    if addedCount > 0 {
                        showFeedback(String(format: NSLocalizedString("presets_added_count", comment: ""), addedCount))
                    }
                case .failure:
                    break
                }
            }
            .sheet(isPresented: $showFolderPicker) {
                IOSFolderPicker { url in
                    libraryVM.addFolder(url)
                    showFeedback(String(format: NSLocalizedString("folder_added_format", comment: ""), url.lastPathComponent))
                }
            }
            .alert(LocalizedStringKey("new_artwork_group"), isPresented: $showAddArtworkGroup) {
                TextField(LocalizedStringKey("group_name"), text: $newArtworkGroupName)
                Button(LocalizedStringKey("create")) {
                    let name = newArtworkGroupName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        presetManager.addGroup(name: name)
                        newArtworkGroupName = ""
                        showFeedback(NSLocalizedString("preset_group_created", comment: ""))
                    }
                }
                Button(LocalizedStringKey("cancel"), role: .cancel) {
                    newArtworkGroupName = ""
                }
            }
        }
        .toggleStyle(.haptic)
    }

    private func showFeedback(_ text: String) {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        withAnimation(.easeInOut(duration: 0.2)) {
            feedbackMessage = text
        }
        feedbackTimer?.cancel()
        feedbackTimer = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        feedbackMessage = nil
                    }
                }
            }
        }
    }

    // MARK: - 1. General Tab (Language, Tile Size, Recommendations)

    private var generalTab: some View {
        List {
            Section(header: Text(LocalizedStringKey("language"))) {
                Picker(LocalizedStringKey("app_language"), selection: Binding(
                    get: { settings.language },
                    set: {
                        settings.setLanguage($0)
                        showFeedback(NSLocalizedString("language_updated_feedback", comment: ""))
                    }
                )) {
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                    Text("Deutsch").tag("de")
                    Text("Français").tag("fr")
                    Text("Italiano").tag("it")
                    Text("日本語").tag("ja")
                    Text("简体中文").tag("zh-Hans")
                }

                Text(LocalizedStringKey("language_change_hint"))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Section(header: Text(LocalizedStringKey("album_grid_appearance"))) {
                Picker(LocalizedStringKey("grid_density"), selection: Binding<Double>(
                    get: {
                        if settings.albumGridSize <= 135 { return 120.0 }
                        if settings.albumGridSize <= 175 { return 150.0 }
                        return 200.0
                    },
                    set: { settings.setAlbumGridSize($0) }
                )) {
                    Text(LocalizedStringKey("grid_density_compact")).tag(120.0)
                    Text(LocalizedStringKey("grid_density_standard")).tag(150.0)
                    Text(LocalizedStringKey("grid_density_large")).tag(200.0)
                }
                .pickerStyle(.segmented)
            }

            Section(header: Text(LocalizedStringKey("recommendations_and_intelligence"))) {
                Toggle(LocalizedStringKey("smart_recommendations"), isOn: Binding(
                    get: { settings.trackStatisticsEnabled },
                    set: {
                        settings.setTrackStatisticsEnabled($0)
                    }
                ))
                .tint(theme.accentColor)
            }

            Section(header: Text(NSLocalizedString("haptic_feedback", comment: "Haptic Feedback"))) {
                Toggle(
                    NSLocalizedString("enable_haptics", comment: "Haptic Feedback"),
                    isOn: $settings.hapticsEnabled
                )
                .tint(theme.accentColor)
                .onChange(of: settings.hapticsEnabled) { _, _ in
                    settings.save()
                }

                if settings.hapticsEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(NSLocalizedString("haptic_intensity", comment: "Haptic Intensity"))
                            Spacer()
                            Text(String(format: "%.1fx", settings.hapticIntensity))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundColor(theme.accentColor)
                        }

                        Slider(
                            value: Binding(
                                get: { settings.hapticIntensity },
                                set: { val in
                                    let rounded = (val * 10).rounded() / 10
                                    if rounded != settings.hapticIntensity {
                                        settings.hapticIntensity = rounded
                                        settings.save()
                                        HapticFeedbackService.shared.sliderChanged()
                                    }
                                }
                            ),
                            in: 0.2...2.0,
                            step: 0.1
                        )
                        .tint(theme.accentColor)

                        HStack {
                            Text("0.2x")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("1.0x")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("2.0x")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section(header: Text(LocalizedStringKey("progress_performance"))) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(LocalizedStringKey("timeline_refresh_rate"))
                        Spacer()
                        Text("\(Int(settings.progressUpdateInterval)) ms")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.accentColor)
                    }

                    Slider(
                        value: Binding(
                            get: { settings.progressUpdateInterval },
                            set: { settings.setProgressInterval($0) }
                        ),
                        in: 50...1000,
                        step: 25
                    )
                    .tint(theme.accentColor)

                    HStack {
                        Text(LocalizedStringKey("progress_smooth_50ms"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(LocalizedStringKey("progress_power_save_1000ms"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Button(role: .destructive) {
                    showResetSettingsAlert = true
                } label: {
                    HStack {
                        Spacer()
                        Text(LocalizedStringKey("reset_all_settings"))
                            .font(.system(size: 14, weight: .medium))
                        Spacer()
                    }
                }

                Button(role: .destructive) {
                    showFullResetAlert = true
                } label: {
                    HStack {
                        Spacer()
                        Text(LocalizedStringKey("reset_app_button"))
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                    }
                }
            }
        }
        .alert(LocalizedStringKey("reset_all_settings"), isPresented: $showResetSettingsAlert) {
            Button(LocalizedStringKey("reset_to_defaults"), role: .destructive) {
                settings.resetAllSettingsForIOS()
                theme.resetToDefault()
                NotificationCenter.default.post(name: NSNotification.Name("lrcSettingsChanged"), object: nil)
                HapticFeedbackService.shared.notification(.warning)
                showFeedback(NSLocalizedString("settings_reset_feedback", comment: ""))
            }
            Button(LocalizedStringKey("cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedStringKey("reset_settings_ios_message"))
        }
        .alert(LocalizedStringKey("reset_app_button"), isPresented: $showFullResetAlert) {
            Button(LocalizedStringKey("reset_app_confirm_action"), role: .destructive) {
                AppResetService.shared.executeFullReset(playerVM: playerVM, libraryVM: libraryVM)
                HapticFeedbackService.shared.notification(.warning)
                dismiss()
            }
            Button(LocalizedStringKey("cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedStringKey("reset_app_ios_message"))
        }
    }

    // MARK: - 2. Theme Tab (Accent Colors + Live Component Preview)

    private var themeTab: some View {
        List {
            Section(
                header: Text(LocalizedStringKey("animation_style_title")),
                footer: Text(LocalizedStringKey(
                    settings.animationStyle == .immersive
                        ? "animation_style_immersive_desc"
                        : "animation_style_standard_desc"
                ))
            ) {
                Picker("", selection: Binding(
                    get: { settings.animationStyle },
                    set: { newStyle in
                        HapticFeedbackService.shared.selection()
                        settings.setAnimationStyle(newStyle)
                        if newStyle == .standard {
                            ImmersiveMotionController.shared.resetImmediate()
                        }
                    }
                )) {
                    ForEach(AnimationStyleMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.localizedKey))
                            .tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            Section(
                header: Text(LocalizedStringKey("accent_color")),
                footer: Text(LocalizedStringKey("accent_color_footer"))
            ) {
                // Preset color swatches
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 6), spacing: 14) {
                    ForEach(IOSThemeManager.presetColors, id: \.hex) { preset in
                        let isSelected = theme.accentHex.uppercased() == preset.hex.uppercased()
                        Button {
                            HapticFeedbackService.shared.selection()
                            theme.setAccent(hex: preset.hex)
                        } label: {
                            Circle()
                                .fill(Color(hex: preset.hex) ?? .red)
                                .frame(width: 38, height: 38)
                                .overlay(
                                    Circle()
                                        .stroke(Color.primary, lineWidth: isSelected ? 3 : 0)
                                        .padding(-3)
                                )
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(.white)
                                        .opacity(isSelected ? 1 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)

                // Custom Color Picker
                ColorPicker(LocalizedStringKey("custom_accent_color"), selection: Binding(
                    get: { theme.accentColor },
                    set: { newColor in
                        if let hex = UIColor(newColor).toHexString() {
                            theme.setAccent(hex: hex)
                            HapticFeedbackService.shared.selection()
                        }
                    }
                ), supportsOpacity: false)

                Button(role: .destructive) {
                    theme.resetToDefault()
                    HapticFeedbackService.shared.selection()
                    showFeedback(NSLocalizedString("accent_reset_feedback", comment: ""))
                } label: {
                    Label(LocalizedStringKey("reset_accent_color"), systemImage: "arrow.counterclockwise")
                }
            }

            // Live Theme Preview Card
            Section(header: Text(LocalizedStringKey("theme_preview"))) {
                VStack(spacing: 14) {
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.8), theme.accentColor.opacity(0.3)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 54, height: 54)
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 22))
                                    .foregroundColor(.white)
                            )

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Melodica Music Player")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(Color(uiColor: .label))

                            Text("Hi-Res Audio • Lossless")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)

                            HStack(spacing: 6) {
                                Text("FLAC 24-bit")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(theme.accentColor.opacity(0.18))
                                    .foregroundColor(theme.accentColor)
                                    .clipShape(Capsule())

                                Text("RG -2.4 dB")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08))
                                    .foregroundColor(.secondary)
                                    .clipShape(Capsule())
                            }
                        }

                        Spacer()

                        Image(systemName: "star.fill")
                            .font(.system(size: 18))
                            .foregroundColor(theme.accentColor)
                    }

                    // Progress bar preview
                    VStack(spacing: 4) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.1))
                                    .frame(height: 5)
                                Capsule()
                                    .fill(theme.accentColor)
                                    .frame(width: geo.size.width * 0.65, height: 5)
                            }
                        }
                        .frame(height: 5)

                        HStack {
                            Text("2:14")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("3:45")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }

                    // Interactive control buttons preview
                    HStack(spacing: 24) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 18))
                            .foregroundColor(Color(uiColor: .label))

                        Circle()
                            .fill(theme.accentColor)
                            .frame(width: 44, height: 44)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.white)
                                    .offset(x: 1.5)
                            )
                            .shadow(color: theme.accentColor.opacity(0.3), radius: 6, x: 0, y: 3)

                        Image(systemName: "forward.fill")
                            .font(.system(size: 18))
                            .foregroundColor(Color(uiColor: .label))
                    }
                }
                .padding(.vertical, 8)
            }

            // Live Activity & Lock Screen Customization Section
            Section(
                header: HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.magnifyingglass")
                        .foregroundColor(theme.accentColor)
                    Text(LocalizedStringKey("live_activity_customization"))
                },
                footer: Text(LocalizedStringKey("live_activity_customization_footer"))
            ) {
                Toggle(LocalizedStringKey("live_activity_enable"), isOn: $settings.liveActivityEnabled)
                    .tint(theme.accentColor)
                    .onChange(of: settings.liveActivityEnabled) { _, enabled in
                        settings.save()
                        if enabled {
                            LiveActivityManager.shared.updateNowPlaying()
                        } else {
                            LiveActivityManager.shared.endActivity(clearWidget: false)
                        }
                    }

                if settings.liveActivityEnabled {
                    // Live Activity Preview Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text(LocalizedStringKey("live_activity_preview_lock_screen"))
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)

                        // Mock Live Activity Card reflecting current theme & toggles
                        VStack(spacing: 8) {
                            HStack(alignment: .center, spacing: 6) {
                                if settings.liveActivityShowsSpecs {
                                    Text("FLAC 96kHz")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2.5)
                                        .background(Color.white.opacity(0.12))
                                        .clipShape(Capsule())
                                        .foregroundColor(.white)

                                    Text("-3.2 dB")
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2.5)
                                        .background(theme.accentColor.opacity(0.2))
                                        .clipShape(Capsule())
                                        .foregroundColor(theme.accentColor)
                                }

                                Spacer(minLength: 4)

                                if settings.liveActivityShowsEQ {
                                    HStack(spacing: 3) {
                                        Image(systemName: "slider.vertical.3")
                                            .font(.system(size: 9))
                                        Text("EQ")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(theme.accentColor)
                                    .clipShape(Capsule())
                                    .foregroundColor(.white)
                                }

                                if settings.liveActivityShowsSpatial {
                                    HStack(spacing: 3) {
                                        Image(systemName: "dot.radiowaves.left.and.right")
                                            .font(.system(size: 9))
                                        Text("Spatial")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(theme.accentColor)
                                    .clipShape(Capsule())
                                    .foregroundColor(.white)
                                }

                                if settings.liveActivityShowsCrossfade {
                                    HStack(spacing: 3) {
                                        Image(systemName: "arrow.triangle.swap")
                                            .font(.system(size: 9))
                                        Text("Fade")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(Color.white.opacity(0.14))
                                    .clipShape(Capsule())
                                    .foregroundColor(.white)
                                }

                                if settings.liveActivityShowsFavorite {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3.5)
                                        .background(theme.accentColor)
                                        .clipShape(Capsule())
                                        .foregroundColor(.white)
                                }
                            }

                            if settings.liveActivityShowsWaveform {
                                HStack(alignment: .center, spacing: 2) {
                                    ForEach(0..<24, id: \.self) { i in
                                        let sample = Float(0.25 + 0.65 * abs(sin(Double(i) * 0.4)))
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(theme.accentColor)
                                            .frame(height: max(4, CGFloat(sample) * 18))
                                    }
                                }
                                .frame(height: 18)
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(12)
                        .background(Color.black.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.white.opacity(0.15), lineWidth: 1)
                        )
                    }
                    .padding(.vertical, 6)

                    // Quick Action Buttons
                    DisclosureGroup(LocalizedStringKey("live_activity_quick_actions")) {
                        Toggle(LocalizedStringKey("live_activity_spatial_button"), isOn: $settings.liveActivityShowsSpatial)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsSpatial) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        Toggle(LocalizedStringKey("live_activity_eq_button"), isOn: $settings.liveActivityShowsEQ)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsEQ) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        Toggle(LocalizedStringKey("live_activity_crossfade_button"), isOn: $settings.liveActivityShowsCrossfade)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsCrossfade) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        Toggle(LocalizedStringKey("live_activity_favorite_button"), isOn: $settings.liveActivityShowsFavorite)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsFavorite) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        Toggle(LocalizedStringKey("live_activity_gapless_button"), isOn: $settings.liveActivityShowsGapless)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsGapless) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }
                    }

                    // Waveform & Visuals
                    DisclosureGroup(LocalizedStringKey("live_activity_waveform_visuals")) {
                        Toggle(LocalizedStringKey("live_activity_audio_waveform"), isOn: $settings.liveActivityShowsWaveform)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsWaveform) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        if settings.liveActivityShowsWaveform {
                            Toggle(LocalizedStringKey("live_activity_real_waveform"), isOn: $settings.liveActivityShowsRealWaveform)
                                .tint(theme.accentColor)
                                .onChange(of: settings.liveActivityShowsRealWaveform) { _, _ in
                                    settings.save()
                                    LiveActivityManager.shared.updateNowPlaying()
                                }
                        }
                    }

                    // Audiophile Specs & Info
                    DisclosureGroup(LocalizedStringKey("live_activity_badges_info")) {
                        Toggle(LocalizedStringKey("live_activity_format_specs"), isOn: $settings.liveActivityShowsSpecs)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsSpecs) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }

                        Toggle(LocalizedStringKey("live_activity_lyrics_line"), isOn: $settings.liveActivityShowsLyrics)
                            .tint(theme.accentColor)
                            .onChange(of: settings.liveActivityShowsLyrics) { _, _ in
                                settings.save()
                                LiveActivityManager.shared.updateNowPlaying()
                            }
                    }
                }
            }

            // Dynamic Island Customization Section
            Section(
                header: Text(LocalizedStringKey("dynamic_island_customization")),
                footer: Text(LocalizedStringKey("dynamic_island_customization_footer"))
            ) {
                // Mock Dynamic Island Preview Card
                VStack(alignment: .leading, spacing: 10) {
                    Text(LocalizedStringKey("dynamic_island_preview"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                    VStack(spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            // Artwork
                            RoundedRectangle(cornerRadius: 6)
                                .fill(theme.accentColor.opacity(0.35))
                                .frame(width: 32, height: 32)
                                .overlay(
                                    Image(systemName: "music.note")
                                        .font(.system(size: 14))
                                        .foregroundColor(theme.accentColor)
                                )

                            // Center title
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Now Playing Track")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                Text("Artist Name")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.white.opacity(0.7))
                            }

                            Spacer()

                            // Specs Badges
                            if settings.dynamicIslandShowsSpecs {
                                Text("FLAC 96k")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(theme.accentColor.opacity(0.25))
                                    .clipShape(Capsule())
                                    .foregroundColor(theme.accentColor)
                            }
                        }

                        // Bottom Island Region
                        if settings.dynamicIslandShowsWaveform {
                            HStack(alignment: .center, spacing: 2) {
                                ForEach(0..<18, id: \.self) { i in
                                    let h = CGFloat(4 + (i % 4) * 3)
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(theme.accentColor)
                                        .frame(height: h)
                                }
                            }
                            .frame(height: 14)
                            .frame(maxWidth: .infinity)
                        }

                        if settings.dynamicIslandShowsControls {
                            HStack(spacing: 24) {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                Image(systemName: "play.fill")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(theme.accentColor)
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(12)
                    .background(Color.black.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    )
                }
                .padding(.vertical, 6)

                // Island Toggles
                Toggle(LocalizedStringKey("dynamic_island_waveform"), isOn: $settings.dynamicIslandShowsWaveform)
                    .tint(theme.accentColor)
                    .onChange(of: settings.dynamicIslandShowsWaveform) { _, _ in
                        settings.save()
                        LiveActivityManager.shared.updateNowPlaying()
                    }

                Toggle(LocalizedStringKey("dynamic_island_specs"), isOn: $settings.dynamicIslandShowsSpecs)
                    .tint(theme.accentColor)
                    .onChange(of: settings.dynamicIslandShowsSpecs) { _, _ in
                        settings.save()
                        LiveActivityManager.shared.updateNowPlaying()
                    }

                Toggle(LocalizedStringKey("dynamic_island_controls"), isOn: $settings.dynamicIslandShowsControls)
                    .tint(theme.accentColor)
                    .onChange(of: settings.dynamicIslandShowsControls) { _, _ in
                        settings.save()
                        LiveActivityManager.shared.updateNowPlaying()
                    }

                Toggle(LocalizedStringKey("dynamic_island_trailing_bars"), isOn: $settings.dynamicIslandShowsTrailingBars)
                    .tint(theme.accentColor)
                    .onChange(of: settings.dynamicIslandShowsTrailingBars) { _, _ in
                        settings.save()
                        LiveActivityManager.shared.updateNowPlaying()
                    }
            }
        }
    }

    // MARK: - 3. Audio Tab (10-Band EQ, Audio Effects, Spatial, Volume)

    private var audioTab: some View {
        List {
            // ReplayGain & Volume Leveling Section
            IOSReplayGainSection()

            // Equalizer, Presets & 10-Band Sliders
            IOSEqualizerBandsSection(presetEditorRoute: $presetEditorRoute)

            // Playback Transitions (Gapless, Crossfade, Silence Skip)
            IOSTransitionsSection()

            // Audio Effects (Reverb & Delay)
            IOSAudioEffectsSections()

            // Spatial Audio Section
            IOSSpatialAudioSection()

            // Reset All Sound
            Section {
                Button(role: .destructive) {
                    showResetSoundAlert = true
                } label: {
                    Label(LocalizedStringKey("reset_all_sound"), systemImage: "arrow.counterclockwise")
                }
            }
            .alert(LocalizedStringKey("reset_sound_confirm_title"), isPresented: $showResetSoundAlert) {
                Button(LocalizedStringKey("reset"), role: .destructive) {
                    settings.resetAllSoundSettings()
                    HapticFeedbackService.shared.notification(.warning)
                    showFeedback(NSLocalizedString("sound_reset_feedback", comment: ""))
                }
                Button(LocalizedStringKey("cancel"), role: .cancel) {}
            } message: {
                Text(LocalizedStringKey("reset_sound_confirm_message"))
            }

            // Live Activity & Lock Screen Section
            Section(
                header: Text(LocalizedStringKey("live_activity_lock_screen")),
                footer: Text(LocalizedStringKey("live_activity_theme_footer"))
            ) {
                Toggle(LocalizedStringKey("live_activity_enable"), isOn: $settings.liveActivityEnabled)
                    .tint(theme.accentColor)
                    .onChange(of: settings.liveActivityEnabled) { _, enabled in
                        settings.save()
                        if enabled {
                            LiveActivityManager.shared.updateNowPlaying()
                        } else {
                            LiveActivityManager.shared.endActivity(clearWidget: false)
                        }
                    }

                Button {
                    selectedTab = 1
                } label: {
                    HStack {
                        Image(systemName: "paintbrush.fill")
                            .foregroundColor(theme.accentColor)
                        Text(LocalizedStringKey("customize_live_activity_theme"))
                            .foregroundColor(Color(uiColor: .label))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 4. Lyrics Tab (LRC Modes, Line Colors, Advanced Tags)

    // MARK: - 4. Lyrics Tab (LRC Modes, Line Colors, Advanced Tags & Color Customization)

    private var lyricsTab: some View {
        List {
            // LRC Mode Section
            Section(
                header: HStack(spacing: 6) {
                    Text(LocalizedStringKey("lrc_mode_title"))
                    Button {
                        showLRCModeHelp.toggle()
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 13))
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showLRCModeHelp) {
                        Text(LocalizedStringKey("lrc_mode_help_description"))
                            .font(.system(size: 13))
                            .padding(14)
                            .frame(maxWidth: 300)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            ) {
                Picker(LocalizedStringKey("lrc_mode_title"), selection: Binding(
                    get: { settings.lrcMode },
                    set: { settings.setLRCMode($0) }
                )) {
                    Text(LocalizedStringKey("lrc_mode_off")).tag("off")
                    Text(LocalizedStringKey("lrc_mode_auto")).tag("auto")
                    Text(LocalizedStringKey("lrc_mode_on")).tag("on")                }
                .pickerStyle(.segmented)
            }

            // Categories horizontal picker
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(lrcCategories, id: \.key) { cat in
                            let isSelected = selectedLRCTab == cat.key
                            Button {
                                selectedLRCTab = cat.key
                            } label: {
                                Text(cat.name)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? .white : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(isSelected ? theme.accentColor : Color.secondary.opacity(0.15))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // Category-specific controls
            if selectedLRCTab == "general" {
                Section(header: Text(LocalizedStringKey("lrc_cat_general"))) {
                    Toggle(LocalizedStringKey("lrc_word_highlight"), isOn: Binding(
                        get: { settings.lrcWordHighlight },
                        set: { settings.setLRCWordHighlight($0) }
                    ))
                    .tint(theme.accentColor)
                }
            } else if selectedLRCTab == "languages" {
                Section(header: Text(LocalizedStringKey("lrc_cat_languages")), footer: Text(LocalizedStringKey("lrc_auto_translate_disclaimer"))) {
                    Toggle(LocalizedStringKey("lrc_auto_translate"), isOn: Binding(
                        get: { settings.lrcAutoTranslate },
                        set: { settings.setLRCAutoTranslate($0) }
                    ))
                    .tint(theme.accentColor)

                    if settings.lrcAutoTranslate {
                        Toggle(LocalizedStringKey("lrc_translate_standard"), isOn: Binding(
                            get: { settings.lrcTranslateStandardLRC },
                            set: { settings.setLRCTranslateStandardLRC($0) }
                        ))
                        .tint(theme.accentColor)
                    }
                }
            } else if selectedLRCTab == "metadata" {
                Section(header: Text(LocalizedStringKey("lrc_cat_metadata"))) {
                    Toggle(LocalizedStringKey("lrc_show_metadata"), isOn: Binding(
                        get: { settings.lrcShowMetadata },
                        set: { settings.setLRCShowMetadata($0) }
                    ))
                    .tint(theme.accentColor)

                    if settings.lrcShowMetadata {
                        Picker(LocalizedStringKey("lrc_metadata_position"), selection: Binding(
                            get: { settings.lrcMetadataPosition },
                            set: { settings.setLRCMetadataPosition($0) }
                        )) {
                            Text(LocalizedStringKey("lrc_position_before")).tag("before")
                            Text(LocalizedStringKey("lrc_position_after")).tag("after")
                        }
                        .pickerStyle(.segmented)

                        ColorPicker(LocalizedStringKey("lrc_metadata_color"), selection: metadataColorBinding, supportsOpacity: true)

                        let metaFields = ["title", "artist", "album", "author", "length"]
                        let metaLabels = [
                            "title": NSLocalizedString("lrc_meta_title", comment: ""),
                            "artist": NSLocalizedString("lrc_meta_artist", comment: ""),
                            "album": NSLocalizedString("lrc_meta_album", comment: ""),
                            "author": NSLocalizedString("lrc_meta_author", comment: ""),
                            "length": NSLocalizedString("lrc_meta_length", comment: "")
                        ]
                        ForEach(metaFields, id: \.self) { field in
                            Toggle(metaLabels[field] ?? field, isOn: Binding(
                                get: { settings.lrcMetadataFields[field] ?? false },
                                set: { newValue in
                                    var fields = settings.lrcMetadataFields
                                    fields[field] = newValue
                                    settings.setLRCMetadataFields(fields)
                                }
                            ))
                            .tint(theme.accentColor)
                        }
                    }
                }
            }

            // Tags for the active category (except metadata)
            if selectedLRCTab != "metadata" {
                let tags = lrcCategories.first(where: { $0.key == selectedLRCTab })?.tags ?? []
                let infoTags = ["orig"] + LyricsParser.languageTags.map { $0 } + LyricsParser.pronunciationTags.map { $0 } + ["trans", "lit", "bg", "rap", "chord"]
                let enabledCount = infoTags.filter { settings.lrcEnabledTags[$0] == true }.count

                Section(
                    header: Text(LocalizedStringKey("lrc_tags_and_colors")),
                    footer: VStack(alignment: .leading, spacing: 2) {
                        if settings.lrcUnlimitedFields {
                            Text(LocalizedStringKey("lrc_fields_unlimited"))
                        } else {
                            let atLimit = enabledCount >= 5
                            Text(String(format: NSLocalizedString("lrc_fields_count", comment: ""), enabledCount, 5))
                                .foregroundColor(atLimit ? .red : .secondary)
                            if atLimit {
                                Text(LocalizedStringKey("lrc_max_fields_reached_hint"))
                                    .foregroundColor(.red)
                            }
                        }
                    }
                ) {
                    ForEach(tags, id: \.tag) { tagInfo in
                        let isEnabled = settings.lrcEnabledTags[tagInfo.tag] ?? (tagInfo.tag == "orig" || tagInfo.tag == "inst")
                        let tagColor = settings.lrcTagColors[tagInfo.tag].flatMap { Color(hex: $0) } ?? defaultColorForTag(tagInfo.tag)

                        HStack(spacing: 12) {
                            Toggle("", isOn: Binding(
                                get: { settings.lrcEnabledTags[tagInfo.tag] ?? (tagInfo.tag == "orig" || tagInfo.tag == "inst") },
                                set: { newValue in
                                    var t = settings.lrcEnabledTags
                                    let n = infoTags.filter { t[$0] == true }.count
                                    let nonCountingTags: Set<String> = ["note", "inst"]
                                    if !settings.lrcUnlimitedFields && newValue && n >= 5 && !nonCountingTags.contains(tagInfo.tag) && !(t[tagInfo.tag] ?? false) {
                                        return
                                    }
                                    t[tagInfo.tag] = newValue
                                    settings.setLRCEnabledTags(t)
                                }
                            ))
                            .labelsHidden()
                            .tint(theme.accentColor)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(tagInfo.label)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(isEnabled ? .primary : .secondary.opacity(0.45))
                                Text("<\(tagInfo.tag)>")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary.opacity(0.55))
                            }

                            Spacer()

                            Text("Aa")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(isEnabled ? tagColor : Color.clear)
                                .frame(width: 26)

                            ColorPicker("", selection: colorBindingForTag(tagInfo.tag), supportsOpacity: true)
                                .labelsHidden()
                                .disabled(!isEnabled)
                        }
                    }

                    if selectedLRCTab == "general" {
                        Toggle(LocalizedStringKey("lrc_orig_override"), isOn: Binding(
                            get: { settings.lrcOrigOverride },
                            set: { settings.setLRCOrigOverride($0) }
                        ))
                        .tint(theme.accentColor)
                    }
                }
            }

            // General Lyrics Options & Reset
            Section(header: Text(LocalizedStringKey("options"))) {
                Toggle(LocalizedStringKey("lrc_unlimited_label"), isOn: Binding(
                    get: { settings.lrcUnlimitedFields },
                    set: {
                        settings.lrcUnlimitedFields = $0
                        settings.save()
                    }
                ))
                .tint(theme.accentColor)

                Toggle(LocalizedStringKey("tint_inactive"), isOn: Binding(
                    get: { settings.lrcDimInactive },
                    set: { settings.setLRCDimInactive($0) }
                ))
                .tint(theme.accentColor)
            }

            Section(header: Text(LocalizedStringKey("lyrics_text_colors"))) {
                ColorPicker(LocalizedStringKey("active_line_color"), selection: activeLyricColorBinding, supportsOpacity: true)
                ColorPicker(LocalizedStringKey("inactive_line_color"), selection: inactiveLyricColorBinding, supportsOpacity: true)
            }

            Section {
                Button(role: .destructive) {
                    settings.resetLRCSettings()
                    showFeedback(NSLocalizedString("lrc_settings_reset_feedback", comment: ""))
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise")
                        Text(LocalizedStringKey("lrc_reset"))
                    }
                }
            }
        }
    }

    // MARK: - 5. Library Tab (Scanning, Monitoring, Cache)

    private var libraryTab: some View {
        List {
            Section(header: Text(LocalizedStringKey("folder_scanning"))) {
                Button {
                    libraryVM.checkForNewFiles()
                    showFeedback(NSLocalizedString("quick_scan_started_feedback", comment: ""))
                } label: {
                    Label(LocalizedStringKey("quick_scan_incremental"), systemImage: "arrow.triangle.2.circlepath")
                        .foregroundColor(theme.accentColor)
                }

                Button {
                    libraryVM.rescanAllFolders()
                    showFeedback(NSLocalizedString("full_rescan_started_feedback", comment: ""))
                } label: {
                    Label(LocalizedStringKey("full_rescan"), systemImage: "arrow.clockwise")
                        .foregroundColor(theme.accentColor)
                }

                Button {
                    showFolderPicker = true
                } label: {
                    Label(LocalizedStringKey("add_folder_from_files"), systemImage: "folder.badge.plus")
                        .foregroundColor(theme.accentColor)
                }
            }

            Section(header: Text(LocalizedStringKey("folder_monitoring"))) {
                if libraryVM.watchedFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .foregroundColor(theme.accentColor)
                            Text("Documents / Music")
                                .font(.system(size: 14, weight: .medium))
                        }
                        Text(LocalizedStringKey("documents_music_auto_scan_hint"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(libraryVM.watchedFolders, id: \.url) { folder in
                        let currentWatchMode = libraryVM.watchMode(for: folder.url)

                        HStack(spacing: 0) {
                            ScrollingText(
                                text: folder.url.lastPathComponent,
                                font: .system(size: 14, weight: .medium),
                                color: Color(uiColor: .label),
                                expandToFill: false
                            )
                            .opacity(folder.isVisible ? 1.0 : 0.45)

                            Spacer(minLength: 8)
                                .layoutPriority(-1)

                            Button {
                                HapticFeedbackService.shared.selection()
                                libraryVM.toggleFolderVisibility(folder.url)
                            } label: {
                                Image(systemName: folder.isVisible ? "eye" : "eye.slash")
                                    .font(.system(size: 14))
                                    .foregroundColor(folder.isVisible ? theme.accentColor : .secondary)
                                    .padding(4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)

                            Menu {
                                Picker("", selection: Binding(
                                    get: { libraryVM.watchMode(for: folder.url) },
                                    set: {
                                        HapticFeedbackService.shared.selection()
                                        libraryVM.setWatchMode($0, for: folder.url)
                                    }
                                )) {
                                    Text(LocalizedStringKey("folder_watch_auto")).tag(FolderWatchMode.auto)
                                    Text(LocalizedStringKey("folder_watch_off")).tag(FolderWatchMode.off)
                                    Text(LocalizedStringKey("folder_watch_1min")).tag(FolderWatchMode.poll1)
                                    Text(LocalizedStringKey("folder_watch_10min")).tag(FolderWatchMode.poll10)
                                    Text(LocalizedStringKey("folder_watch_30min")).tag(FolderWatchMode.poll30)
                                    Text(LocalizedStringKey("folder_watch_60min")).tag(FolderWatchMode.poll60)
                                }
                                .pickerStyle(.inline)
                            } label: {
                                HStack(spacing: 4) {
                                    ScrollingText(
                                        text: watchModeLabel(currentWatchMode),
                                        font: .system(size: 14, weight: .regular),
                                        color: theme.accentColor,
                                        expandToFill: false
                                    )
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(theme.accentColor)
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .padding(.leading, 8)

                            Button(role: .destructive) {
                                folderToDelete = folder.url
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14))
                                    .foregroundColor(.red)
                                    .padding(4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .padding(.leading, 8)
                        }
                    }
                }
            }
            .alert(
                LocalizedStringKey("delete_folder_confirm_title"),
                isPresented: Binding(
                    get: { folderToDelete != nil },
                    set: { if !$0 { folderToDelete = nil } }
                )
            ) {
                Button(LocalizedStringKey("delete"), role: .destructive) {
                    if let url = folderToDelete {
                        let name = url.lastPathComponent
                        libraryVM.removeWatchedFolder(url)
                        folderToDelete = nil
                        showFeedback(String(format: NSLocalizedString("folder_removed_format", comment: ""), name))
                    }
                }
                Button(LocalizedStringKey("cancel"), role: .cancel) {
                    folderToDelete = nil
                }
            } message: {
                Text(folderToDelete?.lastPathComponent ?? "")
            }

            Section(header: Text(LocalizedStringKey("cache_management"))) {
                Button {
                    ImageCache.shared.clearMemory()
                    showFeedback(NSLocalizedString("memory_cache_cleared_feedback", comment: ""))
                } label: {
                    Label(LocalizedStringKey("clear_memory_cache"), systemImage: "memorychip")
                        .foregroundColor(Color(uiColor: .label))
                }

                Button {
                    ImageCache.shared.clearDiskCache()
                    showFeedback(NSLocalizedString("artwork_disk_cache_cleared_feedback", comment: ""))
                } label: {
                    Label(LocalizedStringKey("clear_artwork_disk_cache"), systemImage: "photo.stack")
                        .foregroundColor(Color(uiColor: .label))
                }

                Button {
                    Task {
                        await TrackMetadataCacheService.shared.clearAll()
                        await WaveformCache.shared.clearAll()
                        await MainActor.run {
                            showFeedback(NSLocalizedString("metadata_waveform_cache_cleared_feedback", comment: ""))
                        }
                    }
                } label: {
                    Label(LocalizedStringKey("clear_metadata_waveform_cache"), systemImage: "waveform.slash")
                        .foregroundColor(.red)
                }
            }
        }
    }

    private func watchModeLabel(_ mode: FolderWatchMode) -> String {
        switch mode {
        case .auto:   return NSLocalizedString("folder_watch_auto", comment: "")
        case .off:    return NSLocalizedString("folder_watch_off", comment: "")
        case .poll1:  return NSLocalizedString("folder_watch_1min", comment: "")
        case .poll10: return NSLocalizedString("folder_watch_10min", comment: "")
        case .poll30: return NSLocalizedString("folder_watch_30min", comment: "")
        case .poll60: return NSLocalizedString("folder_watch_60min", comment: "")
        }
    }

    // MARK: - 6. Artwork Tab (Artwork Presets & Groups)

    private var artworkTab: some View {
        List {
            Section(
                header: HStack {
                    Text(LocalizedStringKey("artwork_presets"))
                    Spacer()
                    Button {
                        showAddArtworkGroup = true
                    } label: {
                        Label(LocalizedStringKey("add_group"), systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                },
                footer: Text(LocalizedStringKey("artwork_presets_footer_ios"))
            ) {
                if presetManager.groups.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(LocalizedStringKey("no_artwork_preset_groups"))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Color(uiColor: .label))
                        Text(LocalizedStringKey("create_group_presets_hint"))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(presetManager.groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(group.name)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(Color(uiColor: .label))

                                Spacer()

                                Text(String(format: NSLocalizedString("items_count_format", comment: ""), group.artworkPaths.count))
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)

                                Menu {
                                    Button {
                                        targetPresetGroup = group
                                        showPresetPhotoPicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_photos", comment: "Choose from Photos"), systemImage: "photo.on.rectangle")
                                    }

                                    Button {
                                        targetPresetGroup = group
                                        showPresetFilePicker = true
                                    } label: {
                                        Label(NSLocalizedString("choose_from_files", comment: "Choose from Files"), systemImage: "folder")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(theme.accentColor)
                                        .frame(width: 26, height: 26)
                                        .background(Color(uiColor: .tertiarySystemFill))
                                        .clipShape(Circle())
                                }
                                .padding(.leading, 4)

                                Button(role: .destructive) {
                                    presetManager.removeGroup(group)
                                    showFeedback(NSLocalizedString("group_removed_feedback", comment: ""))
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 13))
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 8)
                            }

                            if !group.artworkPaths.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(group.artworkPaths, id: \.self) { path in
                                            let url = presetManager.resolvedURL(for: path)
                                            ZStack(alignment: .topTrailing) {
                                                IOSArtworkView(artURL: url, size: 70, cornerRadius: 8)

                                                Button {
                                                    presetManager.removeArtwork(path, from: group)
                                                    showFeedback(NSLocalizedString("preset_image_removed_feedback", comment: ""))
                                                } label: {
                                                    Image(systemName: "xmark.circle.fill")
                                                        .font(.system(size: 16))
                                                        .foregroundColor(.white)
                                                        .background(Circle().fill(Color.black.opacity(0.6)))
                                                }
                                                .buttonStyle(.plain)
                                                .offset(x: 4, y: -4)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    // MARK: - 7. Developer Tab

    private var developerTab: some View {
        List {
            if !settings.developerModeEnabled {
                Section(footer: Text(LocalizedStringKey("dev_mode_description"))) {
                    VStack(spacing: 14) {
                        Image(systemName: "hammer.circle")
                            .font(.system(size: 42))
                            .foregroundColor(.secondary)

                        Text(LocalizedStringKey("settings_tab_developer"))
                            .font(.system(size: 17, weight: .semibold))

                        Button {
                            showEnableDevAlert = true
                        } label: {
                            Text(LocalizedStringKey("dev_mode_enable_button"))
                                .font(.system(size: 15, weight: .semibold))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(theme.accentColor)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                Section(header: Text(LocalizedStringKey("dev_tools_section"))) {
                    NavigationLink {
                        IOSDeveloperDiagnosticsView()
                    } label: {
                        Label(LocalizedStringKey("dev_diagnostics_title"), systemImage: "stethoscope")
                    }

                    NavigationLink {
                        IOSRecommendationSimulatorView(libraryVM: libraryVM)
                    } label: {
                        Label(LocalizedStringKey("dev_simulator_title"), systemImage: "wand.and.stars")
                    }
                }

                Section(header: Text(LocalizedStringKey("dev_blocked_tracks_section"))) {
                    if blockedTracks.isEmpty {
                        Text(LocalizedStringKey("dev_no_blocked_tracks"))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(blockedTracks, id: \.track.id) { item in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.track.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .lineLimit(1)
                                    Text(item.track.artist)
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Text(item.reason)
                                        .font(.system(size: 11))
                                        .foregroundColor(.red)
                                        .lineLimit(2)
                                }

                                Spacer()

                                Button {
                                    Task {
                                        await TrackStatisticsService.shared.unblockTrack(track: item.track)
                                        await reloadBlockedTracks()
                                        NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
                                    }
                                } label: {
                                    Text(LocalizedStringKey("dev_unblock_track"))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(theme.accentColor)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(theme.accentColor.opacity(0.12))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section(header: Text(LocalizedStringKey("dev_data_section"))) {
                    Button(role: .destructive) {
                        showResetDevStatsAlert = true
                    } label: {
                        Label(LocalizedStringKey("dev_reset_stats"), systemImage: "trash")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        HapticFeedbackService.shared.selection()
                        settings.setDeveloperModeEnabled(false)
                    } label: {
                        HStack {
                            Spacer()
                            Text(LocalizedStringKey("dev_mode_disable_button"))
                                .font(.system(size: 14, weight: .medium))
                            Spacer()
                        }
                    }
                }
            }
        }
        .task(id: settings.developerModeEnabled) {
            if settings.developerModeEnabled {
                await reloadBlockedTracks()
            } else {
                blockedTracks = []
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .recommendationsDidUpdate)) { _ in
            guard settings.developerModeEnabled else { return }
            Task {
                await reloadBlockedTracks()
            }
        }
        .alert(LocalizedStringKey("dev_mode_enable_confirm_title"), isPresented: $showEnableDevAlert) {
            Button(LocalizedStringKey("enable")) {
                settings.setDeveloperModeEnabled(true)
                HapticFeedbackService.shared.notification(.success)
            }
            Button(LocalizedStringKey("cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedStringKey("dev_mode_enable_confirm_message"))
        }
        .alert(LocalizedStringKey("dev_reset_stats"), isPresented: $showResetDevStatsAlert) {
            Button(LocalizedStringKey("reset"), role: .destructive) {
                Task {
                    await TrackStatisticsService.shared.resetAll()
                    await reloadBlockedTracks()
                    NotificationCenter.default.post(name: .recommendationsDidUpdate, object: nil)
                    await MainActor.run {
                        HapticFeedbackService.shared.notification(.warning)
                        showFeedback(NSLocalizedString("dev_stats_reset_feedback", comment: ""))
                    }
                }
            }
            Button(LocalizedStringKey("cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedStringKey("dev_reset_stats_confirm_message"))
        }
    }

    private func isSkipBlocked(_ stats: TrackStatistics) -> Bool {
        if let blockedUntil = stats.blockedUntil, Date() < blockedUntil {
            return true
        }
        if stats.skipCount >= 4 && stats.totalTimeListened < 10 {
            return true
        }
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        let recentSkips = stats.skipHistory.filter { $0 >= cutoff }.count
        let recentPlays = stats.playHistory.filter { $0 >= cutoff }.count
        if recentSkips >= 3 && recentPlays == 0 {
            return true
        }
        if (recentSkips + recentPlays) >= 4 {
            let skipRate = Double(recentSkips) / Double(recentSkips + recentPlays)
            if skipRate > 0.65 {
                return true
            }
        }
        return false
    }

    private func reloadBlockedTracks() async {
        let allStats = await TrackStatisticsService.shared.allStatistics()
        let libraryTracks = libraryVM.tracks
        var blocked: [(track: Track, reason: String)] = []
        for track in libraryTracks {
            let hash = TrackStatisticsService.hash(for: track)
            if let stats = allStats[hash], isSkipBlocked(stats), let reason = stats.blockReason {
                blocked.append((track, reason))
            }
        }
        await MainActor.run {
            self.blockedTracks = blocked
        }
    }
}

// MARK: - Folder Picker Representable for iOS

/// UIKit document picker wrapper for selecting security-scoped audio folders on iOS.
struct IOSFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        /// Passes the picked folder URL to `onPick`, where `SecurityScopeManager` manages reference-counted access.
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }
    }
}

// Helper extension for UIColor to hex string
private extension UIColor {
    func toHexString() -> String? {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(
            format: "#%02lX%02lX%02lX",
            lroundf(Float(r * 255)),
            lroundf(Float(g * 255)),
            lroundf(Float(b * 255))
        )
    }
}

#endif
