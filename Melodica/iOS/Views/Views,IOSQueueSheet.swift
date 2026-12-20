// Views,IOSQueueSheet.swift
// Apple Music-styled playback queue management sheet for iOS.

#if os(iOS)
import SwiftUI

/// Displays the currently playing track and an editable list of upcoming queued tracks with metadata and context actions.
struct IOSQueueSheet: View {
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    var onGoToAlbum: ((String, UUID?) -> Void)? = nil
    var onGoToArtist: ((String) -> Void)? = nil
    var onGoToGenre: ((String) -> Void)? = nil

    init(
        playerVM: PlayerViewModel,
        libraryVM: LibraryViewModel = LibraryViewModel.shared ?? LibraryViewModel(),
        onGoToAlbum: ((String, UUID?) -> Void)? = nil,
        onGoToArtist: ((String) -> Void)? = nil,
        onGoToGenre: ((String) -> Void)? = nil
    ) {
        self.playerVM = playerVM
        self.libraryVM = libraryVM
        self.onGoToAlbum = onGoToAlbum
        self.onGoToArtist = onGoToArtist
        self.onGoToGenre = onGoToGenre
    }

    @ObservedObject private var theme = IOSThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editingTrack: Track? = nil
    @State private var playlistPickerTrack: Track? = nil

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    var body: some View {
        NavigationStack {
            List {
                if let current = playerVM.currentTrack {
                    Section(header: Text(NSLocalizedString("now_playing", comment: "Now Playing"))) {
                        HStack(spacing: 12) {
                            IOSArtworkView(
                                artURL: current.thumbURL(size: "84") ?? current.albumArtURL,
                                trackURL: current.url,
                                size: 48,
                                cornerRadius: 6
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(current.title.isEmpty ? current.fileName : current.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(theme.accentColor)
                                    .lineLimit(1)
                                Text(current.artist)
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "waveform")
                                .foregroundColor(theme.accentColor)
                        }
                    }
                }

                Section(
                    header: HStack {
                        Text(NSLocalizedString("up_next", comment: "Up Next"))
                        Spacer()
                        if !playerVM.queue.isEmpty {
                            Button(NSLocalizedString("clear", comment: "Clear")) {
                                playerVM.clearQueue()
                                HapticFeedbackService.shared.impact(style: .medium)
                            }
                            .font(.caption)
                            .foregroundColor(theme.accentColor)
                        }
                    }
                ) {
                    if playerVM.queue.isEmpty {
                        Text(NSLocalizedString("queue_empty", comment: "Queue is empty"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(playerVM.queue) { item in
                            let isCurrentQueueItem = (playerVM.currentQueueItemID == item.id)
                            let subtitleParts = [
                                item.track.artist,
                                item.track.year.flatMap { $0 > 0 ? "\($0)" : nil }
                            ].compactMap { ($0?.isEmpty == false) ? $0 : nil }

                            HStack(spacing: 12) {
                                IOSArtworkView(
                                    artURL: item.track.thumbURL(size: "84") ?? item.track.albumArtURL,
                                    trackURL: item.track.url,
                                    size: 42,
                                    cornerRadius: 6
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(item.track.title.isEmpty ? item.track.fileName : item.track.title)
                                            .font(.system(size: 15, weight: isCurrentQueueItem ? .semibold : .regular))
                                            .foregroundColor(isCurrentQueueItem ? theme.accentColor : .primary)
                                            .lineLimit(1)

                                        if playerVM.isFavorite(item.track) {
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 10))
                                                .foregroundColor(theme.accentColor)
                                        }
                                    }

                                    if !subtitleParts.isEmpty {
                                        Text(subtitleParts.joined(separator: " • "))
                                            .font(.system(size: 13))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 6)

                                Text(formatDuration(item.track.duration))
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 2)
                            .listRowBackground(isCurrentQueueItem ? theme.accentColor.opacity(0.08) : nil)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                HapticFeedbackService.shared.selection()
                                playerVM.playNowFromQueue(item)
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    playerVM.toggleFavorite(item.track)
                                } label: {
                                    Label(
                                        playerVM.isFavorite(item.track)
                                            ? NSLocalizedString("remove_from_favorites", comment: "Remove")
                                            : NSLocalizedString("add_to_favorites", comment: "Favorite"),
                                        systemImage: playerVM.isFavorite(item.track) ? "star.slash" : "star.fill"
                                    )
                                }
                                .tint(.orange)
                            }
                            .iosTrackContextMenu(
                                track: item.track,
                                playerVM: playerVM,
                                libraryVM: libraryVM,
                                onGoToAlbum: onGoToAlbum.map { cb in
                                    { album, trackID in
                                        dismiss()
                                        cb(album, trackID)
                                    }
                                },
                                onGoToArtist: onGoToArtist.map { cb in
                                    { artist in
                                        dismiss()
                                        cb(artist)
                                    }
                                },
                                onGoToGenre: onGoToGenre.map { cb in
                                    { genre in
                                        dismiss()
                                        cb(genre)
                                    }
                                },
                                onEditTags: { t in editingTrack = t },
                                onAddToPlaylist: { t in playlistPickerTrack = t },
                                onCheckBitrate: { t in
                                    dismiss()
                                    IOSBitrateScanCoordinator.shared.enqueue(tracks: [t])
                                }
                            )
                        }
                        .onDelete { indexSet in
                            HapticFeedbackService.shared.impact(style: .light)
                            for idx in indexSet {
                                playerVM.removeQueueItem(playerVM.queue[idx])
                            }
                        }
                        .onMove { source, destination in
                            HapticFeedbackService.shared.selection()
                            playerVM.moveQueueItems(from: source, to: destination)
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("playing_next", comment: "Playing Next"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                        .tint(theme.accentColor)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("done", comment: "Done")) {
                        dismiss()
                    }
                    .foregroundColor(theme.accentColor)
                }
            }
            .sheet(item: $editingTrack) { track in
                IOSTagEditorSheet(track: track, libraryVM: libraryVM, playerVM: playerVM)
            }
            .sheet(item: $playlistPickerTrack) { track in
                IOSPlaylistPickerSheet(track: track, libraryVM: libraryVM)
            }
        }
    }
}
#endif
