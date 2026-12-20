// Components,IOSTrackRowView.swift
// Reusable Apple Music-styled track list row for iOS library, album, smart playlist, and recommendation screens.

#if os(iOS)
import SwiftUI

/// Displays a single track row with artwork or track number, contextual metadata, favorite/rating indicators, selection state, and actions menu.
struct IOSTrackRowView: View {
    let track: Track
    let index: Int
    var albumArtist: String? = nil
    var isAlbumContext: Bool = false
    var contextID: String = "library"
    var isHighlighted: Bool = false
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)? = nil

    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject private var theme = IOSThemeManager.shared

    var onPlay: () -> Void
    var onGoToAlbum: ((String, UUID?) -> Void)? = nil
    var onGoToArtist: ((String) -> Void)? = nil
    var onGoToGenre: ((String) -> Void)? = nil
    var onEditTags: ((Track) -> Void)? = nil
    var onAddToPlaylist: ((Track) -> Void)? = nil
    var onRemoveFromPlaylist: ((Track) -> Void)? = nil
    var onCheckBitrate: ((Track) -> Void)? = nil

    private var isCurrent: Bool {
        playerVM.isTrackCurrent(track, inContext: contextID)
    }

    private var isFav: Bool {
        playerVM.isFavorite(track)
    }

    private var showArtist: Bool {
        if !isAlbumContext { return true }
        guard let albumArtist = albumArtist, !albumArtist.isEmpty else { return false }
        return track.artist.caseInsensitiveCompare(albumArtist) != .orderedSame
    }

    private var subtitleText: String? {
        var parts: [String] = []
        if showArtist && !track.artist.isEmpty {
            parts.append(track.artist)
        }
        if !isAlbumContext {
            if let genre = track.genre, !genre.isEmpty {
                parts.append(genre)
            }
            if let year = track.year, year > 0 {
                parts.append("\(year)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private var formattedDuration: String {
        let total = max(0, Int(track.duration))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isSelectionMode {
                    HapticFeedbackService.shared.selection()
                    onToggleSelect?()
                } else {
                    HapticFeedbackService.shared.selection()
                    onPlay()
                }
            } label: {
                HStack(spacing: 12) {
                    if isSelectionMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 21))
                            .foregroundColor(isSelected ? theme.accentColor : Color(uiColor: .tertiaryLabel))
                            .frame(width: 26)
                            .transition(.scale.combined(with: .opacity))
                    }

                    // Leading column: track number (album/CUE) or disk thumbnail artwork
                    if isAlbumContext {
                        Text("\(track.trackNumber ?? (index + 1))")
                            .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundColor(isCurrent ? theme.accentColor : Color(uiColor: .tertiaryLabel))
                            .frame(minWidth: 26, alignment: .center)
                    } else {
                        IOSArtworkView(
                            artURL: track.thumbURL(size: "84") ?? track.albumArtURL,
                            trackURL: track.url,
                            size: 44,
                            cornerRadius: 6
                        )
                    }

                    // Title + Subtitle
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(track.title.isEmpty ? track.fileName : track.title)
                                .font(.system(size: 16, weight: isCurrent ? .semibold : .regular))
                                .foregroundColor(isCurrent ? theme.accentColor : Color(uiColor: .label))
                                .lineLimit(1)

                            if isFav {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(theme.accentColor)
                            }

                            if track.hasVideo {
                                Image(systemName: "film")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(Color(uiColor: .secondaryLabel))
                            }
                        }

                        if let subtitle = subtitleText {
                            Text(subtitle)
                                .font(.system(size: 13))
                                .foregroundColor(Color(uiColor: .secondaryLabel))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    // Compact star rating badge (when rated)
                    if track.starRating > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                            Text("\(track.starRating)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12))
                        .clipShape(Capsule())
                    }

                    // Duration
                    Text(formattedDuration)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            // Trailing 3-dots menu (sibling outside primary row Button, hidden during selection mode)
            if !isSelectionMode {
                Menu {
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
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isHighlighted
                        ? theme.accentColor.opacity(0.24)
                        : (isSelected && isSelectionMode
                            ? theme.accentColor.opacity(0.14)
                            : (isCurrent ? theme.accentColor.opacity(0.10) : Color.clear))
                )
        )
        .contentShape(Rectangle())
        .iosTrackContextMenu(
            track: track,
            playerVM: playerVM,
            libraryVM: libraryVM,
            isEnabled: !isSelectionMode,
            onGoToAlbum: onGoToAlbum,
            onGoToArtist: onGoToArtist,
            onGoToGenre: onGoToGenre,
            onEditTags: onEditTags,
            onAddToPlaylist: onAddToPlaylist,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            onCheckBitrate: onCheckBitrate
        )
    }
}

/// Reusable swipe actions modifier for track rows inside SwiftUI `List` containers.
struct IOSTrackSwipeActionsModifier: ViewModifier {
    let track: Track
    @ObservedObject var playerVM: PlayerViewModel
    var isSelectionMode: Bool = false
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @ObservedObject private var theme = IOSThemeManager.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSelectionMode {
            content
        } else {
            content
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        HapticFeedbackService.shared.impact(style: .light)
                        playerVM.playNext(track)
                    } label: {
                        Label(NSLocalizedString("play_next", comment: "Play Next"), systemImage: "text.insert")
                    }
                    .tint(theme.accentColor)

                    Button {
                        HapticFeedbackService.shared.impact(style: .light)
                        playerVM.addToQueue(track)
                    } label: {
                        Label(NSLocalizedString("add_to_queue", comment: "Add to Queue"), systemImage: "text.badge.plus")
                    }
                    .tint(.blue)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if let onRemoveFromPlaylist {
                        Button(role: .destructive) {
                            HapticFeedbackService.shared.impact(style: .medium)
                            onRemoveFromPlaylist()
                        } label: {
                            Label(NSLocalizedString("remove", comment: "Remove"), systemImage: "trash")
                        }
                    }

                    Button {
                        playerVM.toggleFavorite(track)
                    } label: {
                        if playerVM.isFavorite(track) {
                            Label(NSLocalizedString("remove_from_favorites", comment: "Unfavorite"), systemImage: "star.slash")
                        } else {
                            Label(NSLocalizedString("add_to_favorites", comment: "Favorite"), systemImage: "star.fill")
                        }
                    }
                    .tint(.orange)
                }
        }
    }
}

extension View {
    func iosTrackSwipeActions(
        track: Track,
        playerVM: PlayerViewModel,
        isSelectionMode: Bool = false,
        onRemoveFromPlaylist: (() -> Void)? = nil
    ) -> some View {
        modifier(
            IOSTrackSwipeActionsModifier(
                track: track,
                playerVM: playerVM,
                isSelectionMode: isSelectionMode,
                onRemoveFromPlaylist: onRemoveFromPlaylist
            )
        )
    }
}
#endif
