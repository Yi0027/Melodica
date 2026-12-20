//
//  Unified,TrackContextMenuBuilder.swift
//  Centralized AppKit NSMenu builder for single-track and multi-track context menus on macOS.
//

#if os(macOS)
import AppKit

// MARK: - Menu Action Dispatcher

/// Centralized target/action dispatcher for closure-backed `NSMenuItem` instances.
/// Avoids Swift 6 concurrency restrictions on subclassing `NSMenuItem`.
@MainActor
final class MenuActionDispatcher: NSObject {
    static let shared = MenuActionDispatcher()
    private var actions: [UUID: () -> Void] = [:]

    func register(_ id: UUID, _ action: @escaping () -> Void) {
        actions[id] = action
    }

    @objc func invoke(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        let action = actions.removeValue(forKey: id)
        action?()
    }
}

/// Helper that creates an `NSMenuItem` with an SF Symbol icon and closure action.
func closureItem(
    title: String,
    systemImage: String,
    action: @escaping () -> Void
) -> NSMenuItem {
    let id = UUID()
    MenuActionDispatcher.shared.register(id, action)
    let item = NSMenuItem(
        title: title,
        action: #selector(MenuActionDispatcher.invoke(_:)),
        keyEquivalent: ""
    )
    item.target = MenuActionDispatcher.shared
    item.representedObject = id
    if let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil) {
        item.image = img
    }
    return item
}

// MARK: - TrackContextMenuBuilder

/// Unified context menu builder for track lists supporting both single and multiple selection.
enum TrackContextMenuBuilder {

    static func build(
        tracks: [Track],
        libraryVM: LibraryViewModel,
        playerVM: PlayerViewModel,
        onRemoveFromPlaylist: (([Track]) -> Void)? = nil,
        onShowInAlbum: ((Track) -> Void)? = nil,
        onShowInArtist: ((String, Track) -> Void)? = nil,
        onShowInGenre: ((String, Track) -> Void)? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        guard !tracks.isEmpty else { return menu }
        let isMulti = tracks.count > 1
        let hasCue = tracks.contains { $0.cueStartTime != nil }

        // 0. Watch Video Clip — single track with video sidecar
        if !isMulti, let track = tracks.first, track.hasVideo {
            menu.addItem(closureItem(
                title: NSLocalizedString("watch_clip", comment: "Watch Video"),
                systemImage: "play.rectangle.fill"
            ) {
                ClipPlayerCoordinator.shared.present(track: track, libraryVM: libraryVM, playerVM: playerVM)
            })
            menu.addItem(.separator())
        }

        // 1. Show in Album / Artist / Genre — single non-CUE track only
        if !isMulti, !hasCue, let track = tracks.first {
            var addedNavigationItem = false

            if let onShowInAlbum, track.hasKnownAlbum {
                menu.addItem(closureItem(
                    title: NSLocalizedString("show_in_album", comment: ""),
                    systemImage: "rectangle.stack"
                ) {
                    onShowInAlbum(track)
                })
                addedNavigationItem = true
            }

            if let onShowInArtist {
                let artists = TrackMetadataHelper.extractArtists(from: track)
                if artists.count == 1 {
                    let artistName = artists[0]
                    menu.addItem(closureItem(
                        title: TrackMetadataHelper.localizedGoToArtist(),
                        systemImage: "music.mic"
                    ) {
                        onShowInArtist(artistName, track)
                    })
                    addedNavigationItem = true
                } else if artists.count > 1 {
                    for artistName in artists {
                        menu.addItem(closureItem(
                            title: TrackMetadataHelper.localizedGoToArtist(named: artistName),
                            systemImage: "music.mic"
                        ) {
                            onShowInArtist(artistName, track)
                        })
                    }
                    addedNavigationItem = true
                }
            }

            if let onShowInGenre {
                let genres = TrackMetadataHelper.extractGenres(from: track)
                if genres.count == 1 {
                    let genreName = genres[0]
                    menu.addItem(closureItem(
                        title: TrackMetadataHelper.localizedGoToGenre(),
                        systemImage: "guitars"
                    ) {
                        onShowInGenre(genreName, track)
                    })
                    addedNavigationItem = true
                } else if genres.count > 1 {
                    for genreName in genres {
                        menu.addItem(closureItem(
                            title: TrackMetadataHelper.localizedGoToGenre(named: genreName),
                            systemImage: "guitars"
                        ) {
                            onShowInGenre(genreName, track)
                        })
                    }
                    addedNavigationItem = true
                }
            }

            if addedNavigationItem {
                menu.addItem(.separator())
            }
        }

        // 2. Remove from playlist (when in a playlist context)
        if let onRemoveFromPlaylist {
            menu.addItem(closureItem(
                title: NSLocalizedString("remove_from_playlist", comment: ""),
                systemImage: "minus.circle"
            ) {
                onRemoveFromPlaylist(tracks)
            })
        }

        // 3. Favorites
        addFavoriteItem(to: menu, tracks: tracks, playerVM: playerVM)

        // 4. Rating and Tag Editor — disabled for CUE tracks (since a single file backs the entire CUE sheet).
        if !hasCue {
            addRatingItem(to: menu, tracks: tracks, libraryVM: libraryVM)
            menu.addItem(closureItem(
                title: NSLocalizedString("edit_tags", comment: "Edit Tags…"),
                systemImage: "tag"
            ) {
                TagEditorManager.shared.openEditor(for: tracks)
            })
        }

        // 5. Queue
        addQueueItem(to: menu, tracks: tracks, playerVM: playerVM)

        // 6. Add to playlist — disabled for CUE tracks (M3U export references whole files rather than CUE slices).
        if !hasCue {
            menu.addItem(.separator())
            addPlaylistItem(to: menu, tracks: tracks, libraryVM: libraryVM)
        }

        menu.addItem(.separator())

        // 7. Bitrate check
        menu.addItem(closureItem(
            title: NSLocalizedString("check_bitrate", comment: ""),
            systemImage: "waveform.badge.magnifyingglass"
        ) {
            showBitrateReport(for: tracks)
        })

        menu.addItem(.separator())

        // 8. Show in Finder — reveals all selected files
        menu.addItem(closureItem(
            title: NSLocalizedString("show_in_finder", comment: ""),
            systemImage: "folder"
        ) {
            NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.url))
        })

        // 9. Copy title — joins all selected titles with newlines
        menu.addItem(closureItem(
            title: NSLocalizedString("copy_title", comment: ""),
            systemImage: "doc.on.doc"
        ) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
                tracks.map(\.title).joined(separator: "\n"),
                forType: .string
            )
        })

        return menu
    }

    // MARK: - Favorites

    private static func addFavoriteItem(
        to menu: NSMenu,
        tracks: [Track],
        playerVM: PlayerViewModel
    ) {
        let states = tracks.map { playerVM.isFavorite($0) }
        let allFav  = states.allSatisfy { $0 }
        let noneFav = states.allSatisfy { !$0 }

        if allFav {
            menu.addItem(closureItem(
                title: NSLocalizedString("remove_from_favorites", comment: ""),
                systemImage: "star.slash"
            ) {
                tracks.forEach { playerVM.toggleFavorite($0) }
            })
        } else if noneFav {
            menu.addItem(closureItem(
                title: NSLocalizedString("add_to_favorites", comment: ""),
                systemImage: "star"
            ) {
                tracks.forEach { playerVM.toggleFavorite($0) }
            })
        } else {
            let root = NSMenuItem(
                title: NSLocalizedString("favorites", comment: ""),
                action: nil, keyEquivalent: ""
            )
            root.image = NSImage(
                systemSymbolName: "star.leadinghalf.filled",
                accessibilityDescription: nil
            )
            let sub = NSMenu()
            sub.addItem(closureItem(
                title: NSLocalizedString("add_to_favorites", comment: ""),
                systemImage: "star"
            ) {
                tracks
                    .filter { !playerVM.isFavorite($0) }
                    .forEach { playerVM.toggleFavorite($0) }
            })
            sub.addItem(closureItem(
                title: NSLocalizedString("remove_from_favorites", comment: ""),
                systemImage: "star.slash"
            ) {
                tracks
                    .filter { playerVM.isFavorite($0) }
                    .forEach { playerVM.toggleFavorite($0) }
            })
            root.submenu = sub
            menu.addItem(root)
        }
    }

    // MARK: - Rating

    private static func addRatingItem(
        to menu: NSMenu,
        tracks: [Track],
        libraryVM: LibraryViewModel
    ) {
        let root = NSMenuItem(
            title: NSLocalizedString("rating", comment: ""),
            action: nil, keyEquivalent: ""
        )
        root.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        let sub = NSMenu()

        let anyRated = tracks.contains { ($0.rating ?? 0) > 0 }
        if anyRated {
            sub.addItem(closureItem(
                title: NSLocalizedString("clear_rating", comment: ""),
                systemImage: "xmark.circle"
            ) {
                tracks.forEach { libraryVM.setRating(nil, for: $0) }
            })
            sub.addItem(.separator())
        }

        for stars in 1...5 {
            sub.addItem(closureItem(
                title: String(repeating: "★", count: stars),
                systemImage: "star.fill"
            ) {
                tracks.forEach { libraryVM.setRating(stars, for: $0) }
            })
        }
        root.submenu = sub
        menu.addItem(root)
    }

    // MARK: - Queue

    private static func addQueueItem(
        to menu: NSMenu,
        tracks: [Track],
        playerVM: PlayerViewModel
    ) {
        menu.addItem(closureItem(
            title: NSLocalizedString("add_to_queue", comment: ""),
            systemImage: "plus.circle"
        ) {
            tracks.forEach { playerVM.addToQueue($0) }
        })

        let anyIn = tracks.contains { track in
            playerVM.queue.contains(where: { $0.track.id == track.id })
        }
        if anyIn {
            menu.addItem(closureItem(
                title: NSLocalizedString("remove_from_queue", comment: ""),
                systemImage: "minus.circle"
            ) {
                tracks.forEach { playerVM.removeFromQueue($0) }
            })
        }
    }

    // MARK: - Playlist

    private static func addPlaylistItem(
        to menu: NSMenu,
        tracks: [Track],
        libraryVM: LibraryViewModel
    ) {
        let root = NSMenuItem(
            title: NSLocalizedString("add_to_playlist", comment: ""),
            action: nil, keyEquivalent: ""
        )
        let sub = NSMenu()

        sub.addItem(closureItem(
            title: NSLocalizedString("new_playlist", comment: ""),
            systemImage: "plus"
        ) {
            showNewPlaylistDialog(for: tracks, libraryVM: libraryVM)
        })

        if !libraryVM.playlists.isEmpty {
            sub.addItem(.separator())
            for (idx, pl) in libraryVM.playlists.enumerated() {
                sub.addItem(closureItem(
                    title: pl.name,
                    systemImage: "music.note.list"
                ) {
                    libraryVM.playlists[idx].tracks.append(contentsOf: tracks)
                    libraryVM.savePlaylistsToCache()
                })
            }
        }

        root.submenu = sub
        menu.addItem(root)
    }

    private static func showNewPlaylistDialog(
        for tracks: [Track],
        libraryVM: LibraryViewModel
    ) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("new_playlist_title", comment: "")
        alert.informativeText = NSLocalizedString("new_playlist_desc", comment: "")
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        textField.placeholderString = NSLocalizedString("playlist_name_placeholder", comment: "")
        alert.accessoryView = textField
        alert.addButton(withTitle: NSLocalizedString("create", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("cancel", comment: ""))
        alert.window.initialFirstResponder = textField
        if alert.runModal() == .alertFirstButtonReturn {
            var name = textField.stringValue.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = "Playlist \(libraryVM.playlists.count + 1)" }
            libraryVM.playlists.append((name, tracks))
            libraryVM.savePlaylistsToCache()
        }
    }

    // MARK: - Bitrate report

    private static func showBitrateReport(for tracks: [Track]) {
        Task { @MainActor in
            ScanWindowController.shared.present(tracks: tracks)
        }
    }
}

#endif
