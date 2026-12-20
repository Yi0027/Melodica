// Components,IOSTrackMenuContent.swift
// Reusable SwiftUI context/dots menu content shared across iOS track rows, Now Playing, and Queue views.

#if os(iOS)
import SwiftUI
import UIKit

/// Renders standardized single-track actions (queue, favorite, star rating, navigation, playlist, clipboard, share, bitrate, tags).
struct IOSTrackMenuContent: View {
    let track: Track
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel

    var onGoToAlbum: ((String, UUID?) -> Void)? = nil
    var onGoToArtist: ((String) -> Void)? = nil
    var onGoToGenre: ((String) -> Void)? = nil
    var onEditTags: ((Track) -> Void)? = nil
    var onAddToPlaylist: ((Track) -> Void)? = nil
    var onRemoveFromPlaylist: ((Track) -> Void)? = nil
    var onCheckBitrate: ((Track) -> Void)? = nil

    private var isCueTrack: Bool {
        track.cueStartTime != nil
    }

    private var isQueued: Bool {
        playerVM.queue.contains(where: { $0.track.id == track.id })
    }

    private var shareURL: URL {
        if track.url.fragment?.hasPrefix("cue_") == true {
            var comps = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
            comps?.fragment = nil
            return comps?.url ?? track.url
        }
        return track.url
    }

    var body: some View {
        // 0. Watch Video Clip
        if track.hasVideo {
            Button {
                HapticFeedbackService.shared.selection()
                ClipPlayerCoordinator.shared.present(track: track, libraryVM: libraryVM, playerVM: playerVM)
            } label: {
                Label(NSLocalizedString("watch_clip", comment: "Watch Video"), systemImage: "play.rectangle.fill")
            }

            Divider()
        }

        // 1. Play Next
        Button {
            HapticFeedbackService.shared.impact(style: .light)
            playerVM.playNext(track)
        } label: {
            Label(NSLocalizedString("play_next", comment: "Play Next"), systemImage: "text.insert")
        }

        // 2. Add to Queue
        Button {
            HapticFeedbackService.shared.impact(style: .light)
            playerVM.addToQueue(track)
        } label: {
            Label(NSLocalizedString("add_to_queue", comment: "Add to Queue"), systemImage: "text.badge.plus")
        }

        // 3. Remove from Queue (when already queued)
        if isQueued {
            Button(role: .destructive) {
                HapticFeedbackService.shared.impact(style: .light)
                playerVM.removeFromQueue(track)
            } label: {
                Label(NSLocalizedString("remove_from_queue", comment: "Remove from Queue"), systemImage: "text.badge.minus")
            }
        }

        // 4. Favorite toggle
        Button {
            playerVM.toggleFavorite(track)
        } label: {
            if playerVM.isFavorite(track) {
                Label(NSLocalizedString("remove_from_favorites", comment: "Remove from Favorites"), systemImage: "star.slash")
            } else {
                Label(NSLocalizedString("add_to_favorites", comment: "Add to Favorites"), systemImage: "star")
            }
        }

        // 5. Star Rating submenu (hidden for CUE virtual tracks)
        if !isCueTrack {
            Menu {
                ForEach(1...5, id: \.self) { stars in
                    Button {
                        HapticFeedbackService.shared.selection()
                        libraryVM.setRating(stars, for: track)
                    } label: {
                        let isSelected = track.starRating == stars
                        Label(
                            String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars),
                            systemImage: isSelected ? "checkmark" : "star.fill"
                        )
                    }
                }

                if track.rating != nil {
                    Divider()
                    Button(role: .destructive) {
                        HapticFeedbackService.shared.selection()
                        libraryVM.setRating(nil, for: track)
                    } label: {
                        Label(NSLocalizedString("clear_rating", comment: "Clear Rating"), systemImage: "star.slash")
                    }
                }
            } label: {
                Label(NSLocalizedString("rate_track", comment: "Rate Track"), systemImage: track.starRating > 0 ? "star.fill" : "star")
            }
        }

        // 6. Navigation (Go to Album / Artist / Genre)
        if !isCueTrack && track.hasKnownAlbum, let onGoToAlbum {
            Button {
                HapticFeedbackService.shared.selection()
                onGoToAlbum(track.album, track.id)
            } label: {
                Label(NSLocalizedString("go_to_album", comment: "Go to Album"), systemImage: "opticaldisc")
            }
        }

        if let onGoToArtist {
            let artists = TrackMetadataHelper.extractArtists(from: track)
            if artists.count == 1 {
                Button {
                    HapticFeedbackService.shared.selection()
                    onGoToArtist(artists[0])
                } label: {
                    Label(TrackMetadataHelper.localizedGoToArtist(), systemImage: "music.mic")
                }
            } else if artists.count > 1 {
                ForEach(artists, id: \.self) { artistName in
                    Button {
                        HapticFeedbackService.shared.selection()
                        onGoToArtist(artistName)
                    } label: {
                        Label(TrackMetadataHelper.localizedGoToArtist(named: artistName), systemImage: "music.mic")
                    }
                }
            }
        }

        if let onGoToGenre {
            let genres = TrackMetadataHelper.extractGenres(from: track)
            if genres.count == 1 {
                Button {
                    HapticFeedbackService.shared.selection()
                    onGoToGenre(genres[0])
                } label: {
                    Label(TrackMetadataHelper.localizedGoToGenre(), systemImage: "guitars")
                }
            } else if genres.count > 1 {
                ForEach(genres, id: \.self) { genreName in
                    Button {
                        HapticFeedbackService.shared.selection()
                        onGoToGenre(genreName)
                    } label: {
                        Label(TrackMetadataHelper.localizedGoToGenre(named: genreName), systemImage: "guitars")
                    }
                }
            }
        }

        // 7. Playlist actions
        if !isCueTrack, let onAddToPlaylist {
            Button {
                onAddToPlaylist(track)
            } label: {
                Label(NSLocalizedString("add_to_playlist", comment: "Add to Playlist"), systemImage: "music.note.list")
            }
        }

        if let onRemoveFromPlaylist {
            Button(role: .destructive) {
                HapticFeedbackService.shared.impact(style: .medium)
                onRemoveFromPlaylist(track)
            } label: {
                Label(NSLocalizedString("remove_from_playlist", comment: "Remove from Playlist"), systemImage: "minus.circle")
            }
        }

        Divider()

        // 8. Copy Title & Share File
        Button {
            let title = track.title.isEmpty ? track.fileName : track.title
            UIPasteboard.general.string = title
            HapticFeedbackService.shared.selection()
        } label: {
            Label(NSLocalizedString("copy_title", comment: "Copy Title"), systemImage: "doc.on.doc")
        }

        ShareLink(item: shareURL) {
            Label(NSLocalizedString("share_file", comment: "Share File"), systemImage: "square.and.arrow.up")
        }

        Divider()

        // 9. Edit Tags (hidden for CUE virtual tracks) & Check Bitrate
        if !isCueTrack, let onEditTags {
            Button {
                onEditTags(track)
            } label: {
                Label(NSLocalizedString("edit_tags", comment: "Edit Tags"), systemImage: "pencil")
            }
        }

        Button {
            if let onCheckBitrate {
                onCheckBitrate(track)
            } else {
                IOSBitrateScanCoordinator.shared.enqueue(tracks: [track])
            }
        } label: {
            Label(NSLocalizedString("check_bitrate", comment: "Check Bitrate"), systemImage: "waveform.badge.magnifyingglass")
        }
    }
}
#endif
