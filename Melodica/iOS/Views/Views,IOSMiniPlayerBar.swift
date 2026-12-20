// Views,IOSMiniPlayerBar.swift
// Floating Liquid Glass mini-player capsule for iOS with artwork, marquee track info, transport buttons, context menu, and progress scrubber.

#if os(iOS)
import SwiftUI
import UIKit

/// Compact floating mini-player bar docked at the bottom of the iOS interface.
struct IOSMiniPlayerBar: View {
    @ObservedObject var playerVM: PlayerViewModel
    @ObservedObject var libraryVM: LibraryViewModel
    @ObservedObject private var progress: PlaybackProgress
    var onTap: () -> Void
    var onPlayFromIdle: (() -> Void)? = nil
    var onOpenQueue: (() -> Void)? = nil
    var onGoToAlbum: ((String, UUID?) -> Void)? = nil

    init(
        playerVM: PlayerViewModel,
        libraryVM: LibraryViewModel = LibraryViewModel.shared ?? LibraryViewModel(),
        onTap: @escaping () -> Void,
        onPlayFromIdle: (() -> Void)? = nil,
        onOpenQueue: (() -> Void)? = nil,
        onGoToAlbum: ((String, UUID?) -> Void)? = nil
    ) {
        self.playerVM = playerVM
        self.libraryVM = libraryVM
        self.progress = playerVM.progress
        self.onTap = onTap
        self.onPlayFromIdle = onPlayFromIdle
        self.onOpenQueue = onOpenQueue
        self.onGoToAlbum = onGoToAlbum
    }

    @ObservedObject private var theme = IOSThemeManager.shared
    @ObservedObject private var settings = SettingsManager.shared
    @State private var isInteractingWithProgress: Bool = false
    @State private var dragFraction: Double? = nil

    private var currentTrack: Track? { playerVM.currentTrack }

    private var currentFraction: Double {
        if let drag = dragFraction {
            return drag
        }
        guard progress.duration > 0 else { return 0 }
        return min(max(progress.currentTime / progress.duration, 0), 1)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard !seconds.isNaN && !seconds.isInfinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Expanding timestamps row during touch / scrubbing
            if isInteractingWithProgress && progress.duration > 0 {
                let displayTime = (dragFraction ?? currentFraction) * progress.duration
                let remaining = max(0, progress.duration - displayTime)

                HStack {
                    Text(formatTime(displayTime))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)

                    Spacer()

                    Text("-" + formatTime(remaining))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 2)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // Main Bar Content
            HStack(alignment: .center, spacing: 10) {
                if let track = currentTrack {
                    IOSArtworkView(
                        artURL: track.thumbURL(size: "84") ?? track.albumArtURL,
                        trackURL: track.url,
                        size: 30,
                        cornerRadius: 6,
                        showShadow: true
                    )
                } else {
                    idlePlaceholderArtwork
                }

                // Title & Artist
                if let track = currentTrack {
                    SynchronizedScrollingTrackInfo(
                        title: track.title.isEmpty ? track.fileName : track.title,
                        artist: track.artist.isEmpty ? NSLocalizedString("unknown_artist", comment: "") : track.artist,
                        titleFont: .system(size: 14, weight: .semibold),
                        titleColor: .white,
                        artistFont: .system(size: 12, weight: .regular),
                        artistColor: .white.opacity(0.72),
                        spacing: 1
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(NSLocalizedString("not_playing", comment: ""))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(1)

                        Text("Melodica")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                }

                Spacer(minLength: 2)

                // Play/Pause button (also starts playback from idle)
                Button {
                    if currentTrack != nil {
                        playerVM.togglePlayPause()
                    } else if let onPlayFromIdle {
                        HapticFeedbackService.shared.playPause()
                        onPlayFromIdle()
                    } else {
                        playerVM.togglePlayPause()
                    }
                } label: {
                    Image(systemName: playerVM.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ImmersivePressableStyle(pressedScale: 0.88))
                .disabled(currentTrack == nil && libraryVM.filteredTracks.isEmpty && playerVM.queue.isEmpty)

                // Next track button
                Button {
                    if currentTrack != nil {
                        playerVM.skipToNextTrack()
                    }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(currentTrack != nil ? .white : .white.opacity(0.35))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ImmersivePressableStyle())
                .disabled(currentTrack == nil)
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .frame(maxWidth: .infinity)
            .padding(.bottom, isInteractingWithProgress && progress.duration > 0 ? 8 : 0)
            .contentShape(Rectangle())
            .onTapGesture {
                if currentTrack != nil {
                    HapticFeedbackService.shared.impact(style: .light)
                    onTap()
                } else if let onOpenQueue {
                    HapticFeedbackService.shared.impact(style: .light)
                    onOpenQueue()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if progress.duration > 0 {
                progressBar
            }
        }
        .frame(maxWidth: .infinity)
        .liquidGlass(Capsule(), interactive: true)
        .contextMenu {
            miniPlayerContextMenu
        }
        .animation(
            settings.isImmersiveAnimationsEnabled
                ? .spring(response: 0.35, dampingFraction: 0.8)
                : .easeInOut(duration: 0.18),
            value: isInteractingWithProgress
        )
    }

    // MARK: - Context Menu

    @ViewBuilder
    private var miniPlayerContextMenu: some View {
        // Repeat Mode submenu
        Menu {
            Button {
                playerVM.repeatMode = .off
                HapticFeedbackService.shared.modeToggle()
            } label: {
                Label(NSLocalizedString("repeat_mode_off", comment: "Off"), systemImage: playerVM.repeatMode == .off ? "checkmark" : "repeat")
            }

            Button {
                playerVM.repeatMode = .all
                HapticFeedbackService.shared.modeToggle()
            } label: {
                Label(NSLocalizedString("repeat_mode_all", comment: "Repeat All"), systemImage: playerVM.repeatMode == .all ? "checkmark" : "repeat")
            }

            Button {
                playerVM.repeatMode = .one
                HapticFeedbackService.shared.modeToggle()
            } label: {
                Label(NSLocalizedString("repeat_mode_one", comment: "Repeat One"), systemImage: playerVM.repeatMode == .one ? "checkmark" : "repeat.1")
            }
        } label: {
            Label(NSLocalizedString("repeat_mode", comment: "Repeat"), systemImage: playerVM.repeatMode.icon)
        }

        // Shuffle toggle
        Button {
            playerVM.shuffleMode.toggle()
            playerVM.service.clearPreload()
            HapticFeedbackService.shared.modeToggle()
        } label: {
            Label(
                NSLocalizedString("shuffle", comment: "Shuffle"),
                systemImage: playerVM.shuffleMode ? "checkmark" : "shuffle"
            )
        }

        // Open Queue (always reachable)
        if let onOpenQueue {
            Button {
                onOpenQueue()
            } label: {
                Label(NSLocalizedString("queue", comment: "Queue"), systemImage: "list.bullet")
            }
        }

        if let track = currentTrack {
            Divider()

            if track.cueStartTime == nil && track.hasKnownAlbum, let onGoToAlbum {
                Button {
                    onGoToAlbum(track.album, track.id)
                } label: {
                    Label(NSLocalizedString("go_to_album", comment: "Go to Album"), systemImage: "opticaldisc")
                }
            }

            if track.cueStartTime == nil {
                Menu {
                    ForEach(1...5, id: \.self) { stars in
                        Button {
                            libraryVM.setRating(stars, for: track)
                            HapticFeedbackService.shared.selection()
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
                            libraryVM.setRating(nil, for: track)
                        } label: {
                            Label(NSLocalizedString("clear_rating", comment: "Clear Rating"), systemImage: "star.slash")
                        }
                    }
                } label: {
                    Label(NSLocalizedString("rate_track", comment: "Rating"), systemImage: track.starRating > 0 ? "star.fill" : "star")
                }
            }

            Button {
                UIPasteboard.general.string = track.title.isEmpty ? track.fileName : track.title
                HapticFeedbackService.shared.selection()
            } label: {
                Label(NSLocalizedString("copy_title", comment: "Copy Title"), systemImage: "doc.on.doc")
            }

            let shareURL: URL = {
                if track.url.fragment?.hasPrefix("cue_") == true {
                    var c = URLComponents(url: track.url, resolvingAgainstBaseURL: false)
                    c?.fragment = nil
                    return c?.url ?? track.url
                }
                return track.url
            }()

            ShareLink(item: shareURL) {
                Label(NSLocalizedString("share_file", comment: "Share File"), systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: - Idle Placeholder Artwork

    private var idlePlaceholderArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.white.opacity(0.16),
                    Color.white.opacity(0.06)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: "music.note")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.6))
        }
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }

    // MARK: - Bottom Progress Bar

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(isInteractingWithProgress ? 0.28 : 0.12))
                    .frame(height: isInteractingWithProgress ? 4 : 2)

                Capsule()
                    .fill(theme.accentColor)
                    .frame(
                        width: max(0, min(geo.size.width * CGFloat(currentFraction), geo.size.width)),
                        height: isInteractingWithProgress ? 4 : 2
                    )
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isInteractingWithProgress {
                            HapticFeedbackService.shared.impact(style: .light)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                                isInteractingWithProgress = true
                            }
                        }
                        let width = geo.size.width
                        guard width > 0 else { return }
                        let fraction = min(max(Double(value.location.x / width), 0), 1)
                        let oldPercent = Int((dragFraction ?? currentFraction) * 100)
                        let newPercent = Int(fraction * 100)
                        if abs(newPercent - oldPercent) >= 2 {
                            HapticFeedbackService.shared.sliderChanged()
                        }
                        dragFraction = fraction
                    }
                    .onEnded { value in
                        let width = geo.size.width
                        if width > 0 {
                            let fraction = min(max(Double(value.location.x / width), 0), 1)
                            playerVM.seek(to: fraction)
                        }
                        dragFraction = nil
                        HapticFeedbackService.shared.impact(style: .medium)
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            isInteractingWithProgress = false
                        }
                    }
            )
        }
        .frame(height: isInteractingWithProgress ? 10 : 8)
        .padding(.horizontal, 20)
        .padding(.bottom, isInteractingWithProgress ? 4 : 3)
    }
}
#endif
