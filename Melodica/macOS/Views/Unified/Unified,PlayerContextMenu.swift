//
//  Unified,PlayerContextMenu.swift
//  Right-click context menu for the bottom player bar on macOS.
//

#if os(macOS)
import SwiftUI

/// Context menu providing repeat mode, shuffle toggle, rating, Finder reveal, and title copy actions for the current track.
struct PlayerContextMenu: View {
    @ObservedObject var playerVM: PlayerViewModel
    var onShowInAlbum: (() -> Void)? = nil
    var onShowInArtist: ((String) -> Void)? = nil
    var onShowInGenre: ((String) -> Void)? = nil

    var body: some View {
        Menu(LocalizedStringKey("repeat_mode")) {
            Button(action: { playerVM.repeatMode = .off }) {
                Label(LocalizedStringKey("repeat_off"),
                      systemImage: playerVM.repeatMode == .off ? "checkmark" : "repeat")
            }
            Button(action: { playerVM.repeatMode = .all }) {
                Label(LocalizedStringKey("repeat_all"),
                      systemImage: playerVM.repeatMode == .all ? "checkmark" : "repeat")
            }
            Button(action: { playerVM.repeatMode = .one }) {
                Label(LocalizedStringKey("repeat_one"),
                      systemImage: playerVM.repeatMode == .one ? "checkmark" : "repeat.1")
            }
        }

        Divider()

        Button(action: {
            playerVM.shuffleMode.toggle()
            playerVM.saveState()          // Always persist state change
        }) {
            Label(
                playerVM.shuffleMode ? LocalizedStringKey("shuffle_off") : LocalizedStringKey("shuffle_on"),
                systemImage: "shuffle"
            )
        }

        Divider()

        if let track = playerVM.currentTrack {
            if let onShowInAlbum, track.hasKnownAlbum {
                Button(action: onShowInAlbum) {
                    Label(LocalizedStringKey("show_in_album"), systemImage: "rectangle.stack")
                }
            }

            if let onShowInArtist {
                let artists = TrackMetadataHelper.extractArtists(from: track)
                if artists.count == 1 {
                    Button {
                        onShowInArtist(artists[0])
                    } label: {
                        Label(TrackMetadataHelper.localizedGoToArtist(), systemImage: "music.mic")
                    }
                } else if artists.count > 1 {
                    ForEach(artists, id: \.self) { artistName in
                        Button {
                            onShowInArtist(artistName)
                        } label: {
                            Label(TrackMetadataHelper.localizedGoToArtist(named: artistName), systemImage: "music.mic")
                        }
                    }
                }
            }

            if let onShowInGenre {
                let genres = TrackMetadataHelper.extractGenres(from: track)
                if genres.count == 1 {
                    Button {
                        onShowInGenre(genres[0])
                    } label: {
                        Label(TrackMetadataHelper.localizedGoToGenre(), systemImage: "guitars")
                    }
                } else if genres.count > 1 {
                    ForEach(genres, id: \.self) { genreName in
                        Button {
                            onShowInGenre(genreName)
                        } label: {
                            Label(TrackMetadataHelper.localizedGoToGenre(named: genreName), systemImage: "guitars")
                        }
                    }
                }
            }

            TrackRatingMenu(track: track)

            Divider()

            Button(action: {
                NSWorkspace.shared.activateFileViewerSelecting([track.url])
            }) {
                Label(LocalizedStringKey("show_in_finder"), systemImage: "folder")
            }
            Button(action: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(track.title, forType: .string)
            }) {
                Label(LocalizedStringKey("copy_title"), systemImage: "doc.on.doc")
            }
        }
    }
}

#endif
