// Views,IOSSmartPlaylistEditorSheet.swift
// Native iOS sheet for creating and editing rule-based Smart Playlists.

#if os(iOS)
import SwiftUI

/// Form sheet allowing the user to configure a smart playlist's name, icon, match mode, and filtering rules.
struct IOSSmartPlaylistEditorSheet: View {
    @ObservedObject var vm: SmartPlaylistViewModel
    let playlist: SmartPlaylist?
    var onSaved: ((SmartPlaylist) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = IOSThemeManager.shared

    @State private var name: String
    @State private var icon: String
    @State private var matchAll: Bool
    @State private var rules: [EditableRule]

    private let availableIcons = [
        "sparkles", "star.fill", "flame.fill", "heart.fill", "bolt.fill",
        "music.note", "music.note.list", "guitars.fill", "headphones",
        "waveform", "clock.fill", "calendar", "trophy.fill", "tag.fill",
        "opticaldisc", "radio.fill", "slider.horizontal.3", "dial.low.fill"
    ]

    init(vm: SmartPlaylistViewModel, playlist: SmartPlaylist?, onSaved: ((SmartPlaylist) -> Void)? = nil) {
        self.vm = vm
        self.playlist = playlist
        self.onSaved = onSaved

        _name = State(initialValue: playlist?.name ?? "")
        _icon = State(initialValue: playlist?.icon ?? "sparkles")
        _matchAll = State(initialValue: playlist?.matchAll ?? true)
        _rules = State(initialValue: playlist?.rules.map { EditableRule(rule: $0) } ?? [])
    }

    private var isSaveDisabled: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty { return true }
        if rules.isEmpty { return true }
        for rule in rules {
            if !isRuleValid(rule) {
                return true
            }
        }
        return false
    }

    private func isRuleValid(_ rule: EditableRule) -> Bool {
        switch rule.kind {
        case .titleContains, .artistContains, .artistEquals, .albumContains, .albumEquals, .genreContains, .genreEquals:
            return !rule.textValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .yearGreaterThan, .yearLessThan, .yearEquals, .durationGreaterThan, .durationLessThan, .ratingGreaterThan, .ratingLessThan, .ratingEquals:
            let trimmed = rule.numberValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && Int(trimmed) != nil
        case .hasLyrics, .hasReplayGain, .isFavorite, .hasRating:
            return true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // Section: Name
                Section(header: Text(NSLocalizedString("smart_playlist_name", comment: "Name"))) {
                    TextField(NSLocalizedString("smart_playlist_name_placeholder", comment: "Playlist Name"), text: $name)
                        .textInputAutocapitalization(.sentences)
                        .autocorrectionDisabled(false)
                }

                // Section: Icon & Logic
                Section(header: Text(NSLocalizedString("settings", comment: "Settings"))) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(NSLocalizedString("Icon", comment: "Icon"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(availableIcons, id: \.self) { sym in
                                    Button {
                                        icon = sym
                                    } label: {
                                        Image(systemName: sym)
                                            .font(.system(size: 18))
                                            .foregroundColor(icon == sym ? .white : .primary)
                                            .frame(width: 38, height: 38)
                                            .background(icon == sym ? theme.accentColor : Color(uiColor: .secondarySystemBackground))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Picker(NSLocalizedString("smart_playlist_match_all", comment: "Match all rules"), selection: $matchAll) {
                        Text(LocalizedStringKey("smart_playlist_match_all_and")).tag(true)
                        Text(LocalizedStringKey("smart_playlist_match_any_or")).tag(false)
                    }
                    .pickerStyle(.menu)
                }

                // Section: Rules
                Section(header: HStack {
                    Text(NSLocalizedString("smart_playlist_rules", comment: "Rules"))
                    Spacer()
                    Menu {
                        ForEach(EditableRule.RuleKind.allCases) { kind in
                            Button(NSLocalizedString(kind.localizationKey, comment: "")) {
                                rules.append(EditableRule(kind: kind))
                                HapticFeedbackService.shared.impact(style: .light)
                            }
                        }
                    } label: {
                        Label(NSLocalizedString("smart_playlist_add_rule", comment: "Add Rule"), systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.accentColor)
                    }
                    .buttonStyle(.borderless)
                }) {
                    if rules.isEmpty {
                        Text(LocalizedStringKey("smart_playlist_no_rules"))
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach($rules) { $rule in
                            ruleRow(rule: $rule, onDelete: {
                                HapticFeedbackService.shared.impact(style: .light)
                                rules.removeAll(where: { $0.id == $rule.id })
                            })
                        }
                        .onDelete { indexSet in
                            HapticFeedbackService.shared.impact(style: .light)
                            rules.remove(atOffsets: indexSet)
                        }
                    }
                }
            }
            .toggleStyle(.haptic)
            .navigationTitle(playlist == nil
                ? NSLocalizedString("smart_playlist_new_title", comment: "New Smart Playlist")
                : NSLocalizedString("smart_playlist_edit_title", comment: "Edit Smart Playlist")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("cancel", comment: "Cancel")) {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("save", comment: "Save")) {
                        save()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(isSaveDisabled ? Color(uiColor: .systemGray3) : theme.accentColor)
                    .disabled(isSaveDisabled)
                }
            }
        }
    }

    // MARK: - Rule Row

    @ViewBuilder
    private func ruleRow(rule: Binding<EditableRule>, onDelete: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: rule.kind) {
                    ForEach(EditableRule.RuleKind.allCases) { kind in
                        Text(NSLocalizedString(kind.localizationKey, comment: "")).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()

                Spacer()

                Button(action: onDelete) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundColor(.red)
                }
                .buttonStyle(.borderless)
            }

            let kind = rule.wrappedValue.kind
            if kind == .genreContains || kind == .genreEquals {
                genrePicker(rule: rule)
            } else if kind == .titleContains || kind == .artistContains || kind == .artistEquals ||
                      kind == .albumContains || kind == .albumEquals {
                TextField(NSLocalizedString("smart_playlist_value", comment: "Value"), text: rule.textValue)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            } else if kind == .yearGreaterThan || kind == .yearLessThan || kind == .yearEquals ||
                      kind == .durationGreaterThan || kind == .durationLessThan ||
                      kind == .ratingGreaterThan || kind == .ratingLessThan || kind == .ratingEquals {
                HStack {
                    TextField(NSLocalizedString("smart_playlist_number", comment: "Number"), text: rule.numberValue)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)

                    if kind == .durationGreaterThan || kind == .durationLessThan {
                        Text(LocalizedStringKey("sec_short"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else if kind == .hasLyrics || kind == .hasReplayGain || kind == .isFavorite || kind == .hasRating {
                Toggle(NSLocalizedString("smart_playlist_value", comment: "Value"), isOn: rule.boolValue)
                    .tint(theme.accentColor)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func genrePicker(rule: Binding<EditableRule>) -> some View {
        let availableGenres = LibraryViewModel.shared?.availableGenres ?? []
        HStack(spacing: 8) {
            TextField(NSLocalizedString("smart_playlist_value", comment: "Value"), text: rule.textValue)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !availableGenres.isEmpty {
                Menu {
                    ForEach(availableGenres, id: \.self) { genre in
                        Button(genre) {
                            rule.wrappedValue.textValue = genre
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13))
                        .padding(8)
                        .background(Color(uiColor: .tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: - Save

    private func save() {
        let finalRules = rules.compactMap { $0.toRule() }
        let finalPlaylist = SmartPlaylist(
            id: playlist?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            rules: finalRules,
            matchAll: matchAll
        )

        if playlist == nil {
            vm.add(finalPlaylist)
        } else {
            vm.update(finalPlaylist)
        }

        HapticFeedbackService.shared.notification(.success)
        onSaved?(finalPlaylist)
        dismiss()
    }
}
#endif
