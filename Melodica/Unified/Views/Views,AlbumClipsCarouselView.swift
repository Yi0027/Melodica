// Views,AlbumClipsCarouselView.swift
// Cross-platform horizontal carousel displaying 16:9 music video clip previews at the bottom of an album.

import SwiftUI

/// Visual style adaptation for standard macOS dark theme, macOS Liquid Glass, or iOS.
enum AlbumClipsCarouselStyle {
    case standard
    case liquidGlass
    case ios
}

/// Horizontal carousel of music video clips belonging to tracks in the current album.
struct AlbumClipsCarouselView: View {
    let tracks: [Track]
    let playerVM: PlayerViewModel
    var style: AlbumClipsCarouselStyle = .standard

    private var clipTracks: [Track] {
        tracks.filter { $0.hasVideo }
    }

    var body: some View {
        if !clipTracks.isEmpty {
            VStack(alignment: .leading, spacing: headerSpacing) {
                headerView
                    .padding(.horizontal, horizontalPadding)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(clipTracks) { track in
                            ClipCarouselCard(
                                track: track,
                                style: style,
                                onTap: {
                                    #if os(iOS)
                                    HapticFeedbackService.shared.selection()
                                    #endif
                                    ClipPlayerCoordinator.shared.present(
                                        track: track,
                                        in: clipTracks,
                                        playerVM: playerVM
                                    )
                                }
                            )
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, 2)
                }
            }
            .padding(.top, topPadding)
            .padding(.bottom, bottomPadding)
        }
    }

    private var headerView: some View {
        HStack(spacing: 7) {
            Image(systemName: "film.stack")
                .font(.system(size: style == .ios ? 15 : 13, weight: .semibold))
                .foregroundColor(accentTint)

            Text(LocalizedStringKey("clips_section_title"))
                .font(.system(size: style == .ios ? 18 : 13.5, weight: .bold))
                .foregroundColor(primaryTextColor)

            Text("\(clipTracks.count)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(secondaryTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(badgeBackgroundColor)
                .clipShape(Capsule())

            Spacer()
        }
    }

    private var horizontalPadding: CGFloat {
        style == .ios ? 16 : 14
    }

    private var headerSpacing: CGFloat {
        style == .ios ? 12 : 10
    }

    private var topPadding: CGFloat {
        style == .ios ? 4 : 12
    }

    private var bottomPadding: CGFloat {
        style == .ios ? 4 : 10
    }

    private var primaryTextColor: Color {
        switch style {
        case .standard: return .textMain
        case .liquidGlass: return .primary
        case .ios:
            #if os(iOS)
            return Color(uiColor: .label)
            #else
            return .primary
            #endif
        }
    }

    private var secondaryTextColor: Color {
        switch style {
        case .standard: return .textMuted
        case .liquidGlass: return .secondary
        case .ios:
            #if os(iOS)
            return Color(uiColor: .secondaryLabel)
            #else
            return .secondary
            #endif
        }
    }

    private var accentTint: Color {
        switch style {
        case .standard: return .accent
        case .liquidGlass: return .accentColor
        case .ios:
            #if os(iOS)
            return IOSThemeManager.shared.accentColor
            #else
            return .accentColor
            #endif
        }
    }

    private var badgeBackgroundColor: Color {
        switch style {
        case .standard: return Color.white.opacity(0.08)
        case .liquidGlass: return Color.primary.opacity(0.08)
        case .ios:
            #if os(iOS)
            return Color(uiColor: .secondarySystemFill)
            #else
            return Color.primary.opacity(0.08)
            #endif
        }
    }
}

// MARK: - Carousel Card

private struct ClipCarouselCard: View {
    let track: Track
    let style: AlbumClipsCarouselStyle
    let onTap: () -> Void

    @State private var thumbnail: PlatformImage? = nil
    @State private var videoDuration: TimeInterval? = nil
    @State private var isHovered: Bool = false

    private var cardWidth: CGFloat {
        style == .ios ? 210 : 196
    }

    private var previewHeight: CGFloat {
        cardWidth * 9.0 / 16.0
    }

    private var displayedDuration: TimeInterval {
        if let d = videoDuration, d > 0 { return d }
        return track.duration
    }

    private var titleColor: Color {
        switch style {
        case .standard: return .textMain
        case .liquidGlass: return .primary
        case .ios:
            #if os(iOS)
            return Color(uiColor: .label)
            #else
            return .primary
            #endif
        }
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.black.opacity(0.75), Color.black.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    if let thumbnail {
                        Image(platformImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: cardWidth, height: previewHeight)
                            .clipped()
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 24, weight: .light))
                            .foregroundColor(.white.opacity(0.35))
                    }

                    // Subtle bottom scrim + bottom-left play badge & bottom-right duration pill
                    LinearGradient(
                        colors: [Color.clear, Color.black.opacity(0.45)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    VStack {
                        Spacer()
                        HStack(alignment: .bottom) {
                            Circle()
                                .fill(.ultraThinMaterial)
                                .background(Circle().fill(Color.black.opacity(0.35)))
                                .frame(width: 24, height: 24)
                                .overlay {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(.white)
                                        .offset(x: 0.8)
                                }
                                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                                .scaleEffect(isHovered ? 1.08 : 1.0)

                            Spacer()

                            if displayedDuration > 0 {
                                Text(formatTime(displayedDuration))
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Color.black.opacity(0.72))
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                        }
                        .padding(7)
                    }
                }
                .frame(width: cardWidth, height: previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(isHovered ? 0.28 : 0.10), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(isHovered ? 0.30 : 0.16), radius: isHovered ? 8 : 5, y: 3)

                Text(track.title.isEmpty ? track.fileName : track.title)
                    .font(.system(size: style == .ios ? 13.5 : 12, weight: .semibold))
                    .foregroundColor(titleColor)
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        #endif
        .task(id: track.videoURL) {
            guard let videoURL = track.videoURL else { return }
            async let thumbTask = ClipManager.shared.thumbnail(for: videoURL)
            async let durTask = ClipManager.shared.videoDuration(for: videoURL)
            let (loadedThumb, loadedDur) = await (thumbTask, durTask)
            if !Task.isCancelled {
                thumbnail = loadedThumb
                videoDuration = loadedDur
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
