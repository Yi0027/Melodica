// Components,IOSLibraryExtensions.swift
// Sort field localization and playlist management extensions for LibraryViewModel on iOS.

#if os(iOS)
import Foundation
import SwiftUI

extension Track.SortField {
    var localizedKey: String {
        switch self {
        case .recommendations: return "sort_recommendations"
        case .title: return "sort_title"
        case .artist: return "sort_artist"
        case .album: return "sort_album"
        case .genre: return "sort_genre"
        case .year: return "sort_year"
        case .rating: return "sort_rating"
        case .duration: return "sort_duration"
        case .playlists: return "sort_playlists"
        case .smart: return "sort_smart"
        case .cue: return "sort_cue"
        }
    }
}

/// Convenience playlist creation and track insertion methods for iOS views.
extension LibraryViewModel {
    /// Creates a new user playlist with optional initial tracks and persists it.
    func createPlaylist(name: String, initialTracks: [Track] = []) {
        playlists.append((name: name, tracks: initialTracks))
        savePlaylistsToCache()
    }

    /// Appends unique tracks to an existing playlist and persists the change.
    func addTracksToPlaylist(name: String, newTracks: [Track]) {
        guard let idx = playlists.firstIndex(where: { $0.name == name }) else { return }
        var current = playlists[idx].tracks
        for t in newTracks {
            if !current.contains(where: { $0.id == t.id }) {
                current.append(t)
            }
        }
        playlists[idx] = (name: name, tracks: current)
        savePlaylistsToCache()
    }
}
#endif
