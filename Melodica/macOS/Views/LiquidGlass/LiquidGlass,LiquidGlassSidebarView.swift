//
//  LiquidGlass,LiquidGlassSidebarView.swift
//  Left navigation sidebar for switching library categories, sort fields, and favorites in Liquid Glass style.
//

#if os(macOS)
import SwiftUI

private enum SidebarItem: Hashable {
    case sortField(Track.SortField)
    case favorites
}

private struct SidebarItemFrameKey: PreferenceKey {
    static let defaultValue: [SidebarItem: CGRect] = [:]
    static func reduce(value: inout [SidebarItem: CGRect], nextValue: () -> [SidebarItem: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Liquid Glass sidebar displaying library sections and favorites filter with press-drag scrubbing and accent pill indicator.
@available(macOS 26.0, *)
struct LiquidGlassSidebarView: View {
    @ObservedObject var libraryVM: LibraryViewModel
    @Binding var selectedTrackID: UUID?
    @ObservedObject var playerVM: PlayerViewModel
    @Binding var selectedAlbum: String?
    @Binding var selectedPlaylist: Int?
    @Binding var selectedSmartPlaylistID: UUID?
    @Binding var selectedArtist: String?
    @Binding var selectedGenre: String?
    @Binding var selectedCUEAlbum: CUEAlbum?
    @Binding var selectedRecommendationSectionID: UUID?

    @Binding var showFavoritesOnly: Bool
    @ObservedObject private var settings = SettingsManager.shared

    @Namespace private var activePillNamespace
    @State private var itemFrames: [SidebarItem: CGRect] = [:]
    @State private var hoveredItem: SidebarItem? = nil
    @State private var scrubbedItem: SidebarItem? = nil
    @State private var isPressingList: Bool = false

    private var visibleSortFields: [Track.SortField] {
        Track.SortField.allCases.filter { field in
            switch field {
            case .recommendations:
                return settings.trackStatisticsEnabled
            case .cue:
                return !libraryVM.cueAlbums.isEmpty
            case .playlists:
                return !libraryVM.playlists.isEmpty
            case .smart:
                return true
            case .rating:
                return libraryVM.tracks.contains { ($0.rating ?? 0) > 0 }
            default:
                return true
            }
        }
    }

    private var sidebarItems: [SidebarItem] {
        var items = visibleSortFields.map { SidebarItem.sortField($0) }
        if !playerVM.favorites.isEmpty || !playerVM.missingFavorites.isEmpty {
            items.append(.favorites)
        }
        return items
    }

    private var activeItem: SidebarItem {
        showFavoritesOnly ? .favorites : .sortField(libraryVM.sortField)
    }

    private var pillAnimation: Animation {
        settings.isImmersiveAnimationsEnabled
            ? .spring(response: 0.36, dampingFraction: 0.78)
            : .easeInOut(duration: 0.16)
    }

    private var scrubAnimation: Animation {
        settings.isImmersiveAnimationsEnabled
            ? .spring(response: 0.22, dampingFraction: 0.85)
            : .easeOut(duration: 0.10)
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 40)

            VStack(spacing: 3) {
                ForEach(sidebarItems, id: \.self) { item in
                    sidebarRow(for: item)
                }
            }
            .padding(.horizontal, 10)
            .coordinateSpace(name: "sidebarItemsSpace")
            .onPreferenceChange(SidebarItemFrameKey.self) { frames in
                itemFrames = frames
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("sidebarItemsSpace"))
                    .onChanged { value in
                        isPressingList = true
                        let hit = hitItem(at: value.location)
                        if scrubbedItem != hit {
                            withAnimation(scrubAnimation) {
                                scrubbedItem = hit
                            }
                        }
                    }
                    .onEnded { value in
                        let target = hitItem(at: value.location)
                        withAnimation(scrubAnimation) {
                            isPressingList = false
                            scrubbedItem = nil
                        }
                        if let target {
                            activate(target)
                        }
                    }
            )

            Spacer()
        }
        .macOSLiquidGlass(.sidebar, in: RoundedRectangle(cornerRadius: 15))
    }

    @ViewBuilder
    private func sidebarRow(for item: SidebarItem) -> some View {
        let isActive = (activeItem == item)
        let isScrubbed = (scrubbedItem == item)
        let isHovered = (hoveredItem == item && !isPressingList)
        let isImmersed = settings.isImmersiveAnimationsEnabled

        HStack(spacing: 8) {
            Image(systemName: icon(for: item))
                .font(.system(size: 11))
                .frame(width: 16)
            Text(LocalizedStringKey(localizedKey(for: item)))
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
        }
        .foregroundColor(
            isActive
                ? Color.accentColor
                : (isScrubbed ? Color.primary : .secondary)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            ZStack {
                if isActive {
                    let pill = RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.5)
                        )
                    if isImmersed {
                        pill.matchedGeometryEffect(id: "activeSidebarPill", in: activePillNamespace)
                    } else {
                        pill
                    }
                } else if isScrubbed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
                        )
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
        }
        .scaleEffect(isImmersed && isScrubbed ? 0.975 : 1.0)
        .contentShape(Rectangle())
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: SidebarItemFrameKey.self,
                    value: [item: geo.frame(in: .named("sidebarItemsSpace"))]
                )
            }
        )
        .onHover { hovering in
            if hovering {
                hoveredItem = item
            } else if hoveredItem == item {
                hoveredItem = nil
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func hitItem(at location: CGPoint) -> SidebarItem? {
        for (item, rect) in itemFrames {
            let expanded = CGRect(
                x: rect.minX - 10,
                y: rect.minY - 2,
                width: rect.width + 20,
                height: rect.height + 4
            )
            if expanded.contains(location) {
                return item
            }
        }
        return nil
    }

    private func activate(_ item: SidebarItem) {
        withAnimation(pillAnimation) {
            selectedAlbum = nil
            selectedPlaylist = nil
            selectedSmartPlaylistID = nil
            selectedRecommendationSectionID = nil
            selectedArtist = nil
            selectedGenre = nil
            selectedCUEAlbum = nil

            switch item {
            case .sortField(let field):
                libraryVM.sortField = field
                showFavoritesOnly = false
            case .favorites:
                if showFavoritesOnly {
                    showFavoritesOnly = false
                } else {
                    showFavoritesOnly = true
                }
            }
            ImmersiveMotionController.shared.resetImmediate()
        }
    }

    private func icon(for item: SidebarItem) -> String {
        switch item {
        case .favorites:
            return showFavoritesOnly ? "star.fill" : "star"
        case .sortField(let field):
            return iconForSortField(field)
        }
    }

    private func localizedKey(for item: SidebarItem) -> String {
        switch item {
        case .favorites:
            return "favorites"
        case .sortField(let field):
            return field.localizedKey
        }
    }

    private func iconForSortField(_ field: Track.SortField) -> String {
        switch field {
        case .recommendations: return "sparkles.rectangle.stack"
        case .title: return "textformat"
        case .artist: return "person"
        case .album: return "rectangle.stack"
        case .genre: return "tag"
        case .year: return "calendar"
        case .rating: return "star"
        case .duration: return "clock"
        case .playlists: return "music.note.list"
        case .smart: return "sparkles"
        case .cue: return "list.number"
        }
    }
}

#endif
