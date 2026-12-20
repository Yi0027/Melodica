// ViewModels,ClipPlayerCoordinator.swift
// Cross-platform coordinator launching the music video player window on macOS or full-screen cover on iOS.

import Foundation
import Combine

/// Payload passed when presenting the music video clip player sheet/cover on iOS.
struct ClipPresentationPayload: Identifiable {
    let id = UUID()
    let clips: [Track]
    let startTrack: Track
}

/// Coordinates opening and dismissing the music video clip player from any carousel or track context menu.
@MainActor
final class ClipPlayerCoordinator: ObservableObject {
    static let shared = ClipPlayerCoordinator()

    @Published var activePresentation: ClipPresentationPayload? = nil

    private init() {}

    /// Presents the clip player starting at `track` within the provided list of clip tracks.
    func present(track: Track, in clips: [Track], playerVM: PlayerViewModel? = nil) {
        guard track.hasVideo else { return }
        let validClips = clips.filter { $0.hasVideo }
        let queue = validClips.contains(where: { $0.id == track.id }) ? validClips : [track]

        #if os(macOS)
        let resolvedPlayerVM = playerVM ?? PlayerViewModel.shared ?? PlayerViewModel()
        ClipPlayerWindowController.shared.present(
            clips: queue,
            startTrack: track,
            playerVM: resolvedPlayerVM
        )
        #elseif os(iOS)
        _ = playerVM
        activePresentation = ClipPresentationPayload(clips: queue, startTrack: track)
        #endif
    }

    /// Resolves sibling album clips for `track` from `libraryVM` and opens the clip player.
    func present(track: Track, libraryVM: LibraryViewModel, playerVM: PlayerViewModel? = nil) {
        guard track.hasVideo else { return }

        if track.hasKnownAlbum,
           let group = libraryVM.albumGroups.first(where: {
               $0.album.localizedCaseInsensitiveCompare(track.album) == .orderedSame &&
               $0.tracks.contains(where: { $0.id == track.id })
           }) {
            let albumClips = group.tracks.filter { $0.hasVideo }
            if !albumClips.isEmpty {
                present(track: track, in: albumClips, playerVM: playerVM)
                return
            }
        }

        if let cueAlbum = libraryVM.cueAlbums.first(where: { $0.title == track.album }) {
            let cueClips = cueAlbum.makeTracks().filter { $0.hasVideo }
            if cueClips.contains(where: { $0.id == track.id }) {
                present(track: track, in: cueClips, playerVM: playerVM)
                return
            }
        }

        present(track: track, in: [track], playerVM: playerVM)
    }

    /// Closes any active clip player window or presentation.
    func dismiss() {
        #if os(macOS)
        ClipPlayerWindowController.shared.closeWindow()
        #elseif os(iOS)
        activePresentation = nil
        #endif
    }
}
