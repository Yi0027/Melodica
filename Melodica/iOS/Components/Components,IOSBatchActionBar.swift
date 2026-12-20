// Components,IOSBatchActionBar.swift
// Floating Liquid Glass batch-action bar and selection header for iOS multi-select track mode.

#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// Coordinates multi-select edit mode across library root lists and pushed collection detail views.
@MainActor
final class IOSMultiSelectController: ObservableObject {
    @Published var isActive: Bool = false
    @Published var selectedIDs: Set<UUID> = []
    @Published var availableTracks: [Track] = []
    var onRemoveFromPlaylist: (([Track]) -> Void)? = nil

    var selectedTracks: [Track] {
        availableTracks.filter { selectedIDs.contains($0.id) }
    }

    func begin(tracks: [Track], onRemoveFromPlaylist: (([Track]) -> Void)? = nil) {
        self.availableTracks = tracks
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.selectedIDs.removeAll()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            self.isActive = true
        }
        HapticFeedbackService.shared.selection()
    }

    func updateAvailableTracks(_ tracks: [Track]) {
        self.availableTracks = tracks
        let validIDs = Set(tracks.map(\.id))
        selectedIDs = selectedIDs.intersection(validIDs)
    }

    func toggle(_ track: Track) {
        if selectedIDs.contains(track.id) {
            selectedIDs.remove(track.id)
        } else {
            selectedIDs.insert(track.id)
        }
    }

    func toggleSelectAll() {
        let allIDs = Set(availableTracks.map(\.id))
        if !allIDs.isEmpty && selectedIDs == allIDs {
            selectedIDs.removeAll()
        } else {
            selectedIDs = allIDs
        }
        HapticFeedbackService.shared.selection()
    }

    func end() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            isActive = false
            selectedIDs.removeAll()
        }
        onRemoveFromPlaylist = nil
    }
}

/// Floating capsule bar replacing the mini-player when selecting multiple tracks for batch actions.
struct IOSBatchActionBar: View {
    let selectedTracks: [Track]
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    var onAddToPlaylist: ([Track]) -> Void
    var onEditTags: ([Track]) -> Void
    var onRemoveFromPlaylist: (([Track]) -> Void)? = nil
    var onDone: () -> Void

    @ObservedObject private var theme = IOSThemeManager.shared

    private var nonCueTracks: [Track] {
        selectedTracks.filter { $0.cueStartTime == nil }
    }

    private var allFavorited: Bool {
        !selectedTracks.isEmpty && selectedTracks.allSatisfy { playerVM.isFavorite($0) }
    }

    private var noneFavorited: Bool {
        selectedTracks.allSatisfy { !playerVM.isFavorite($0) }
    }

    private var anyInQueue: Bool {
        let queuedIDs = Set(playerVM.queue.map(\.track.id))
        return selectedTracks.contains { queuedIDs.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 10) {
            // 1. Queue Menu
            Menu {
                Button {
                    HapticFeedbackService.shared.impact(style: .light)
                    playerVM.playNext(selectedTracks)
                    onDone()
                } label: {
                    Label(NSLocalizedString("play_next", comment: "Play Next"), systemImage: "text.insert")
                }

                Button {
                    HapticFeedbackService.shared.impact(style: .light)
                    playerVM.addToQueue(selectedTracks)
                    onDone()
                } label: {
                    Label(NSLocalizedString("add_to_queue", comment: "Add to Queue"), systemImage: "text.badge.plus")
                }

                if anyInQueue {
                    Button(role: .destructive) {
                        HapticFeedbackService.shared.impact(style: .light)
                        playerVM.removeFromQueue(selectedTracks)
                        onDone()
                    } label: {
                        Label(NSLocalizedString("remove_from_queue", comment: "Remove from Queue"), systemImage: "text.badge.minus")
                    }
                }
            } label: {
                actionChip(icon: "text.badge.plus", title: NSLocalizedString("queue", comment: "Queue"))
            }
            .disabled(selectedTracks.isEmpty)

            // 2. Add to Playlist
            Button {
                HapticFeedbackService.shared.impact(style: .light)
                onAddToPlaylist(nonCueTracks)
            } label: {
                actionChip(icon: "music.note.list", title: NSLocalizedString("playlists", comment: "Playlist"))
            }
            .buttonStyle(.plain)
            .disabled(nonCueTracks.isEmpty)

            // 3. Smart Favorite toggle
            if allFavorited || noneFavorited {
                Button {
                    HapticFeedbackService.shared.selection()
                    for t in selectedTracks {
                        playerVM.toggleFavorite(t)
                    }
                } label: {
                    actionChip(
                        icon: allFavorited ? "star.slash" : "star.fill",
                        title: NSLocalizedString("favorites", comment: "Favorites"),
                        tint: allFavorited ? Color(uiColor: .label) : theme.accentColor
                    )
                }
                .buttonStyle(.plain)
                .disabled(selectedTracks.isEmpty)
            } else {
                Menu {
                    Button {
                        for t in selectedTracks where !playerVM.isFavorite(t) {
                            playerVM.toggleFavorite(t)
                        }
                    } label: {
                        Label(NSLocalizedString("add_to_favorites", comment: "Add to Favorites"), systemImage: "star")
                    }

                    Button(role: .destructive) {
                        for t in selectedTracks where playerVM.isFavorite(t) {
                            playerVM.toggleFavorite(t)
                        }
                    } label: {
                        Label(NSLocalizedString("remove_from_favorites", comment: "Remove from Favorites"), systemImage: "star.slash")
                    }
                } label: {
                    actionChip(
                        icon: "star.leadinghalf.filled",
                        title: NSLocalizedString("favorites", comment: "Favorites"),
                        tint: theme.accentColor
                    )
                }
            }

            Spacer(minLength: 4)

            // 4. More Menu
            Menu {
                if !nonCueTracks.isEmpty {
                    Menu {
                        ForEach(1...5, id: \.self) { stars in
                            Button {
                                HapticFeedbackService.shared.selection()
                                for t in nonCueTracks {
                                    libraryVM.setRating(stars, for: t)
                                }
                            } label: {
                                Label(String(repeating: "★", count: stars), systemImage: "star.fill")
                            }
                        }

                        if nonCueTracks.contains(where: { $0.rating != nil }) {
                            Divider()
                            Button(role: .destructive) {
                                HapticFeedbackService.shared.selection()
                                for t in nonCueTracks {
                                    libraryVM.setRating(nil, for: t)
                                }
                            } label: {
                                Label(NSLocalizedString("clear_rating", comment: "Clear Rating"), systemImage: "star.slash")
                            }
                        }
                    } label: {
                        Label(NSLocalizedString("rate_track", comment: "Rate"), systemImage: "star")
                    }

                    Button {
                        onEditTags(nonCueTracks)
                    } label: {
                        Label(NSLocalizedString("edit_tags", comment: "Edit Tags"), systemImage: "pencil")
                    }
                }

                Button {
                    IOSBitrateScanCoordinator.shared.enqueue(tracks: selectedTracks)
                    onDone()
                } label: {
                    Label(NSLocalizedString("check_bitrate", comment: "Check Bitrate"), systemImage: "waveform.badge.magnifyingglass")
                }

                Button {
                    let text = selectedTracks
                        .map { $0.title.isEmpty ? $0.fileName : $0.title }
                        .joined(separator: "\n")
                    UIPasteboard.general.string = text
                    HapticFeedbackService.shared.selection()
                } label: {
                    Label(NSLocalizedString("copy_title", comment: "Copy Titles"), systemImage: "doc.on.doc")
                }

                if let onRemoveFromPlaylist {
                    Divider()
                    Button(role: .destructive) {
                        HapticFeedbackService.shared.impact(style: .medium)
                        onRemoveFromPlaylist(selectedTracks)
                    } label: {
                        Label(NSLocalizedString("remove_from_playlist", comment: "Remove from Playlist"), systemImage: "minus.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(theme.accentColor)
                    .frame(width: 34, height: 34)
            }
            .disabled(selectedTracks.isEmpty)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .liquidGlass(Capsule(), interactive: true)
        .opacity(selectedTracks.isEmpty ? 0.65 : 1.0)
    }

    private func actionChip(icon: String, title: String, tint: Color = Color(uiColor: .label)) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.08))
        .clipShape(Capsule())
    }
}

/// Compact selection mode header strip with Selected count, Select/Deselect All toggle, and Done button.
struct IOSSelectionHeaderBar: View {
    let selectedCount: Int
    let totalCount: Int
    let onToggleSelectAll: () -> Void
    let onDone: () -> Void

    @ObservedObject private var theme = IOSThemeManager.shared

    private var allSelected: Bool {
        totalCount > 0 && selectedCount == totalCount
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: NSLocalizedString("selected_count_format", comment: "Selected: %d"), selectedCount))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(uiColor: .label))
                .monospacedDigit()

            Spacer()

            Button(action: onToggleSelectAll) {
                Text(allSelected
                     ? NSLocalizedString("deselect_all", comment: "Deselect All")
                     : NSLocalizedString("select_all", comment: "Select All"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.accentColor)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .liquidGlass(Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            .buttonStyle(.borderless)

            Button {
                HapticFeedbackService.shared.selection()
                onDone()
            } label: {
                Text(NSLocalizedString("done", comment: "Done"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 30)
                    .background(theme.accentColor)
                    .clipShape(Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.borderless)
        }
    }
}
#endif
