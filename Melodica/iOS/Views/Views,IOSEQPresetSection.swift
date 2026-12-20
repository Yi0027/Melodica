// Views,IOSEQPresetSection.swift
// iOS Equalizer presets management section with genre auto-apply, editing, conflict filtering, and NavigationStack push creation.

#if os(iOS)
import SwiftUI

/// Navigation destination route for creating a new EQ preset or editing an existing one.
enum IOSEQPresetEditorRoute: Identifiable, Hashable {
    case create
    case edit(UUID)

    var id: String {
        switch self {
        case .create:
            return "create"
        case .edit(let presetID):
            return presetID.uuidString
        }
    }
}

/// List section for selecting, creating, editing, and deleting 10-band equalizer presets on iOS.
struct IOSEQPresetSection: View {
    @Binding var editorRoute: IOSEQPresetEditorRoute?

    @ObservedObject private var manager = EQPresetManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared

    var body: some View {
        Section(header: Text(LocalizedStringKey("eq_presets"))) {
            Toggle(isOn: $manager.autoApplyByGenre) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey("eq_presets_auto"))
                        .font(.system(size: 15))
                    Text(LocalizedStringKey("eq_presets_auto_hint"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .tint(theme.accentColor)

            if manager.presets.isEmpty {
                Text(LocalizedStringKey("eq_presets_empty"))
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(manager.presets) { preset in
                    let isActive = manager.activePresetID == preset.id
                    HStack(spacing: 12) {
                        Button {
                            manager.applyPreset(preset)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18))
                                    .foregroundColor(isActive ? theme.accentColor : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.system(size: 15, weight: isActive ? .semibold : .regular))
                                        .foregroundColor(.primary)

                                    if !preset.genres.isEmpty {
                                        Text(preset.genres.joined(separator: ", "))
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            editorRoute = .edit(preset.id)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 14))
                                .foregroundColor(theme.accentColor)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(LocalizedStringKey("eq_preset_edit")))

                        Button(role: .destructive) {
                            manager.delete(preset)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14))
                                .foregroundColor(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button {
                            editorRoute = .edit(preset.id)
                        } label: {
                            Label(LocalizedStringKey("eq_preset_edit"), systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            manager.delete(preset)
                        } label: {
                            Label(LocalizedStringKey("delete"), systemImage: "trash")
                        }
                    }
                }
            }

            Button {
                editorRoute = .create
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                    Text(LocalizedStringKey("eq_preset_new"))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(theme.accentColor)
            }
        }
    }
}

extension View {
    /// Attaches a native `NavigationStack` push destination for creating or editing iOS equalizer presets.
    func iosEQPresetEditorDestination(route: Binding<IOSEQPresetEditorRoute?>) -> some View {
        navigationDestination(item: route) { activeRoute in
            let editingPreset: EQPreset? = {
                if case .edit(let id) = activeRoute {
                    return EQPresetManager.shared.presets.first(where: { $0.id == id })
                }
                return nil
            }()

            IOSEQPresetEditorView(editingPreset: editingPreset) { name, genres in
                let manager = EQPresetManager.shared
                if let preset = editingPreset {
                    manager.rename(preset, to: name)
                    manager.updateGenres(preset, genres: genres)
                } else {
                    let gains = EqualizerManager.shared.bands.map { $0.gain }
                    let created = manager.create(name: name, gains: gains, genres: genres)
                    manager.applyPreset(created)
                }
            }
        }
    }
}

// MARK: - Preset Editor Pushed View

/// Pushed editor screen for creating or modifying an EQ preset's name and associated genres with conflict detection.
struct IOSEQPresetEditorView: View {
    let editingPreset: EQPreset?
    let onSave: (String, [String]) -> Void

    @ObservedObject private var manager = EQPresetManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var selectedGenres: Set<String>
    @State private var genreSearchText: String = ""
    @State private var customGenreText: String = ""

    init(editingPreset: EQPreset?, onSave: @escaping (String, [String]) -> Void) {
        self.editingPreset = editingPreset
        self.onSave = onSave
        _name = State(initialValue: editingPreset?.name ?? "")
        _selectedGenres = State(initialValue: Set(editingPreset?.genres ?? []))
    }

    private var isEditing: Bool { editingPreset != nil }

    private var allLibraryGenres: [String] {
        LibraryViewModel.shared?.availableGenres ?? []
    }

    private var conflictingGenreMap: [String: EQPreset] {
        let conflicts = manager.conflicts(for: allLibraryGenres, excluding: editingPreset?.id)
        var map: [String: EQPreset] = [:]
        for item in conflicts {
            map[item.genre.lowercased()] = item.preset
        }
        return map
    }

    private var availableGenres: [String] {
        let map = conflictingGenreMap
        var combined = allLibraryGenres.filter { genre in
            let lower = genre.lowercased()
            return selectedGenres.contains(where: { $0.lowercased() == lower }) || map[lower] == nil
        }
        for selected in selectedGenres where !combined.contains(where: { $0.lowercased() == selected.lowercased() }) {
            combined.append(selected)
        }
        return combined.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var hiddenGenresCount: Int {
        let map = conflictingGenreMap
        return allLibraryGenres.filter { genre in
            let lower = genre.lowercased()
            return map[lower] != nil && !selectedGenres.contains(where: { $0.lowercased() == lower })
        }.count
    }

    private var filteredGenres: [String] {
        let q = genreSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return availableGenres }
        return availableGenres.filter { $0.lowercased().contains(q) }
    }

    private var customGenreConflict: EQPreset? {
        let trimmed = customGenreText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return manager.conflicts(for: [trimmed], excluding: editingPreset?.id).first?.preset
    }

    var body: some View {
        Form {
            Section(
                header: Text(LocalizedStringKey("eq_preset_name")),
                footer: Group {
                    if !isEditing {
                        Text(LocalizedStringKey("eq_preset_current_hint"))
                    }
                }
            ) {
                TextField(LocalizedStringKey("eq_preset_name"), text: $name)
            }

            Section(header: Text(LocalizedStringKey("eq_preset_genres"))) {
                if !allLibraryGenres.isEmpty || !selectedGenres.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(LocalizedStringKey("search_placeholder"), text: $genreSearchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !genreSearchText.isEmpty {
                            Button {
                                genreSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField(LocalizedStringKey("eq_preset_custom_genre"), text: $customGenreText)
                        .textInputAutocapitalization(.words)
                    Button {
                        addCustomGenre()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(customGenreConflict == nil ? theme.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(customGenreText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || customGenreConflict != nil)
                }

                if let conflictPreset = customGenreConflict {
                    Text(String(format: NSLocalizedString("eq_preset_genre_taken", comment: ""), conflictPreset.name))
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }

                if filteredGenres.isEmpty {
                    Text(LocalizedStringKey(allLibraryGenres.isEmpty && selectedGenres.isEmpty ? "eq_preset_no_genres" : "search_no_results"))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(filteredGenres, id: \.self) { genre in
                        let isSelected = selectedGenres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame })
                        Button {
                            toggleGenre(genre)
                        } label: {
                            HStack {
                                Text(genre)
                                    .foregroundColor(.primary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(theme.accentColor)
                                }
                            }
                        }
                    }
                }

                if hiddenGenresCount > 0 {
                    Text(String(
                        format: NSLocalizedString("eq_preset_hidden_genres", comment: ""),
                        Int32(hiddenGenresCount)
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle(LocalizedStringKey(isEditing ? "eq_preset_edit_title" : "eq_preset_create_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(LocalizedStringKey("save")) {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSave(trimmed, Array(selectedGenres).sorted())
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .foregroundColor(theme.accentColor)
            }
        }
    }

    private func toggleGenre(_ genre: String) {
        if let existing = selectedGenres.first(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) {
            selectedGenres.remove(existing)
        } else {
            selectedGenres.insert(genre)
        }
        HapticFeedbackService.shared.selection()
    }

    private func addCustomGenre() {
        let trimmed = customGenreText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, customGenreConflict == nil else { return }
        selectedGenres.insert(trimmed)
        customGenreText = ""
        HapticFeedbackService.shared.selection()
    }
}
#endif
