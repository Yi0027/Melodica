// Views,IOSPlaylistPickerSheet.swift
// Modal sheet for adding one or more tracks to an existing user playlist or creating a new playlist on iOS.

#if os(iOS)
import SwiftUI

/// Sheet presenting existing playlists and an inline creator to add one or more selected tracks.
struct IOSPlaylistPickerSheet: View {
    let tracks: [Track]
    @ObservedObject var libraryVM: LibraryViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var newPlaylistName: String = ""
    @State private var showCreateField: Bool = false
    @ObservedObject private var theme = IOSThemeManager.shared

    init(tracks: [Track], libraryVM: LibraryViewModel) {
        self.tracks = tracks
        self.libraryVM = libraryVM
    }

    init(track: Track, libraryVM: LibraryViewModel) {
        self.tracks = [track]
        self.libraryVM = libraryVM
    }

    private var eligibleTracks: [Track] {
        tracks.filter { $0.cueStartTime == nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showCreateField.toggle()
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                                .foregroundColor(theme.accentColor)
                            Text(NSLocalizedString("new_playlist", comment: "New Playlist..."))
                                .foregroundColor(.primary)
                        }
                    }

                    if showCreateField {
                        HStack {
                            TextField(NSLocalizedString("playlist_name_placeholder", comment: "Playlist Name"), text: $newPlaylistName)
                            Button(NSLocalizedString("create", comment: "Create")) {
                                createPlaylistAndAdd()
                            }
                            .foregroundColor(theme.accentColor)
                            .disabled(newPlaylistName.trimmingCharacters(in: .whitespaces).isEmpty || eligibleTracks.isEmpty)
                        }
                    }
                }

                Section(header: Text(NSLocalizedString("your_playlists", comment: "Your Playlists"))) {
                    if libraryVM.playlists.isEmpty {
                        Text(NSLocalizedString("no_playlists_yet", comment: "No playlists yet"))
                            .foregroundColor(.secondary)
                    } else {
                        let targetIDs = Set(eligibleTracks.map(\.id))
                        ForEach(libraryVM.playlists, id: \.name) { playlist in
                            Button {
                                addToPlaylist(playlist.name)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .foregroundColor(.primary)
                                            .font(.system(size: 16, weight: .medium))
                                        Text(String(format: NSLocalizedString("tracks_count_format", comment: "%d tracks"), playlist.tracks.count))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if !targetIDs.isEmpty && targetIDs.isSubset(of: Set(playlist.tracks.map(\.id))) {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(theme.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("add_to_playlist", comment: "Add to Playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("done", comment: "Done")) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func createPlaylistAndAdd() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !eligibleTracks.isEmpty else { return }
        libraryVM.createPlaylist(name: name, initialTracks: eligibleTracks)
        newPlaylistName = ""
        showCreateField = false
        dismiss()
    }

    private func addToPlaylist(_ name: String) {
        guard !eligibleTracks.isEmpty else { return }
        libraryVM.addTracksToPlaylist(name: name, newTracks: eligibleTracks)
        dismiss()
    }
}
#endif
