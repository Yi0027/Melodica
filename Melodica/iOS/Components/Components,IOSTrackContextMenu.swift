// Components,IOSTrackContextMenu.swift
// Context menu modifier for track rows across iOS screens.

#if os(iOS)
import SwiftUI

/// View modifier attaching the unified iOS track context menu (queue, rating, favorite, navigation, share, bitrate, tags).
struct IOSTrackContextMenuModifier: ViewModifier {
    let track: Track
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    var isEnabled: Bool = true
    var onGoToAlbum: ((String, UUID?) -> Void)? = nil
    var onGoToArtist: ((String) -> Void)? = nil
    var onGoToGenre: ((String) -> Void)? = nil
    var onEditTags: ((Track) -> Void)? = nil
    var onAddToPlaylist: ((Track) -> Void)? = nil
    var onRemoveFromPlaylist: ((Track) -> Void)? = nil
    var onCheckBitrate: ((Track) -> Void)? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .contextMenu {
                    IOSTrackMenuContent(
                        track: track,
                        playerVM: playerVM,
                        libraryVM: libraryVM,
                        onGoToAlbum: onGoToAlbum,
                        onGoToArtist: onGoToArtist,
                        onGoToGenre: onGoToGenre,
                        onEditTags: onEditTags,
                        onAddToPlaylist: onAddToPlaylist,
                        onRemoveFromPlaylist: onRemoveFromPlaylist,
                        onCheckBitrate: onCheckBitrate
                    )
                }
        } else {
            content
        }
    }
}

extension View {
    func iosTrackContextMenu(
        track: Track,
        playerVM: PlayerViewModel,
        libraryVM: LibraryViewModel,
        isEnabled: Bool = true,
        onGoToAlbum: ((String, UUID?) -> Void)? = nil,
        onGoToArtist: ((String) -> Void)? = nil,
        onGoToGenre: ((String) -> Void)? = nil,
        onEditTags: ((Track) -> Void)? = nil,
        onAddToPlaylist: ((Track) -> Void)? = nil,
        onRemoveFromPlaylist: ((Track) -> Void)? = nil,
        onCheckBitrate: ((Track) -> Void)? = nil
    ) -> some View {
        self.modifier(
            IOSTrackContextMenuModifier(
                track: track,
                playerVM: playerVM,
                libraryVM: libraryVM,
                isEnabled: isEnabled,
                onGoToAlbum: onGoToAlbum,
                onGoToArtist: onGoToArtist,
                onGoToGenre: onGoToGenre,
                onEditTags: onEditTags,
                onAddToPlaylist: onAddToPlaylist,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                onCheckBitrate: onCheckBitrate
            )
        )
    }
}
#endif
