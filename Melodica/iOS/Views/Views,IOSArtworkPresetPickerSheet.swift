// Views,IOSArtworkPresetPickerSheet.swift
// Sheet view for picking and applying saved artwork presets to artists, genres, and playlists on iOS.

#if os(iOS)
import SwiftUI

/// Presents a grid of user-defined artwork presets organized by group.
struct IOSArtworkPresetPickerSheet: View {
    let type: UserArtworkManager.ArtworkType
    var onSelected: (() -> Void)? = nil

    @ObservedObject private var presetManager = ArtworkPresetManager.shared
    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedGroupID: UUID? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 95, maximum: 120), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if presetManager.groups.isEmpty {
                    emptyStateView
                } else {
                    groupPickerView
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 6)

                    // Grid of preset artworks
                    ScrollView {
                        let activeGroup = presetManager.groups.first(where: { $0.id == selectedGroupID }) ?? presetManager.groups.first
                        if let group = activeGroup, !group.artworkPaths.isEmpty {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(group.artworkPaths, id: \.self) { path in
                                    Button {
                                        selectArtwork(path: path)
                                    } label: {
                                        ZStack {
                                            let url = presetManager.resolvedURL(for: path)
                                            IOSArtworkView(artURL: url, size: 105, cornerRadius: 10, showShadow: true)
                                        }
                                        .aspectRatio(1, contentMode: .fit)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 36))
                                    .foregroundColor(.secondary.opacity(0.5))
                                Text(NSLocalizedString("no_presets_in_group", comment: "No presets in this group"))
                                    .font(.system(size: 14))
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("choose_preset", comment: "Choose Preset"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("cancel", comment: "Cancel")) {
                        dismiss()
                    }
                }
                if UserArtworkManager.load(for: type) != nil {
                    ToolbarItem(placement: .destructiveAction) {
                        Button(role: .destructive) {
                            UserArtworkManager.delete(for: type)
                            ImageCache.shared.clearMemory()
                            onSelected?()
                            dismiss()
                        } label: {
                            Label(NSLocalizedString("reset_artwork", comment: "Reset Artwork"), systemImage: "trash")
                        }
                    }
                }
            }
            .onAppear {
                if selectedGroupID == nil {
                    selectedGroupID = presetManager.groups.first?.id
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 44, weight: .light))
                .foregroundColor(.secondary.opacity(0.6))
            Text(NSLocalizedString("no_artwork_groups", comment: "No artwork presets available"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Color(uiColor: .label))
            Text(NSLocalizedString("no_artwork_groups_hint", comment: "Add presets in Settings > Artwork"))
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var groupPickerView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(presetManager.groups) { group in
                    let isSelected = (group.id == selectedGroupID)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedGroupID = group.id
                        }
                    } label: {
                        Text(group.name)
                            .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(isSelected ? theme.accentColor : Color(uiColor: .secondarySystemFill))
                            .foregroundColor(isSelected ? .white : Color(uiColor: .label))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Loads the selected preset image from its re-anchored sandbox path and assigns it to the target item.
    private func selectArtwork(path: String) {
        let resolved = presetManager.resolvedPath(for: path)
        if let img = UIImage(contentsOfFile: resolved) {
            UserArtworkManager.save(img, for: type)
            ImageCache.shared.clearMemory()
            onSelected?()
            dismiss()
        }
    }
}
#endif
