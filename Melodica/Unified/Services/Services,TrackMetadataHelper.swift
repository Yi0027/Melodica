// Services,TrackMetadataHelper.swift
// Multi-artist/genre parsing helpers, group lookup, and hover-clickable metadata text for iOS and macOS.

#if os(macOS) || os(iOS)
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Represents a clickable or delimiter text token for multi-artist and multi-genre labels.
struct TextSegment: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let isClickable: Bool
    let value: String
}

/// Parses composite artist/genre strings and resolves matching library groups.
enum TrackMetadataHelper {
    /// Splits a raw artist string by common delimiters while preserving `"AC/DC"`.
    static func splitArtistString(_ raw: String) -> [String] {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let placeholder = "__ACDC_PLACEHOLDER__"
        let protected = clean.replacingOccurrences(of: "AC/DC", with: placeholder, options: .caseInsensitive)

        let pattern = #"(?i)(?:\s*(?:,|;|&|\/|\||•|\\)\s*|\s+(?:feat\.?|ft\.?|with|vs\.?|x)\s+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [clean]
        }

        let nsString = protected as NSString
        let matches = regex.matches(in: protected, range: NSRange(location: 0, length: nsString.length))

        var results: [String] = []
        var lastEnd = 0
        for match in matches {
            let range = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let part = nsString.substring(with: range).replacingOccurrences(of: placeholder, with: "AC/DC").trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty && !results.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                results.append(part)
            }
            lastEnd = match.range.location + match.range.length
        }
        if lastEnd < nsString.length {
            let part = nsString.substring(from: lastEnd).replacingOccurrences(of: placeholder, with: "AC/DC").trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty && !results.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                results.append(part)
            }
        }
        return results.isEmpty ? [clean] : results
    }

    /// Splits a raw genre string by standard separators into individual genre names.
    static func splitGenreString(_ raw: String) -> [String] {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let pattern = #"(?i)(?:\s*(?:,|;|&|\/|\||•)\s*|\s+and\s+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [clean]
        }

        let nsString = clean as NSString
        let matches = regex.matches(in: clean, range: NSRange(location: 0, length: nsString.length))

        var results: [String] = []
        var lastEnd = 0
        for match in matches {
            let range = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let part = nsString.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty && !results.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                results.append(part)
            }
            lastEnd = match.range.location + match.range.length
        }
        if lastEnd < nsString.length {
            let part = nsString.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty && !results.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) {
                results.append(part)
            }
        }
        return results.isEmpty ? [clean] : results
    }

    /// Extracts all primary and featured artists from a track's artist and title fields.
    static func extractArtists(from track: Track) -> [String] {
        var results = splitArtistString(track.artist)

        let pattern = #"(?i)[\(\[]\s*(?:feat\.?|ft\.?)\s+([^\)\]]+)[\)\]]"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let nsTitle = track.title as NSString
            let matches = regex.matches(in: track.title, range: NSRange(location: 0, length: nsTitle.length))
            for match in matches {
                if match.numberOfRanges > 1 {
                    let featStr = nsTitle.substring(with: match.range(at: 1))
                    let featArtists = splitArtistString(featStr)
                    for fa in featArtists {
                        if !results.contains(where: { $0.caseInsensitiveCompare(fa) == .orderedSame }) {
                            results.append(fa)
                        }
                    }
                }
            }
        }
        return results.filter { !$0.isEmpty }
    }

    /// Extracts all distinct genres from a track.
    static func extractGenres(from track: Track) -> [String] {
        guard let genre = track.genre, !genre.isEmpty else { return [] }
        return splitGenreString(genre)
    }

    /// Splits an artist string into interactive segments preserving intermediate delimiters.
    static func splitArtistSegments(_ raw: String) -> [TextSegment] {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let placeholder = "__ACDC_PLACEHOLDER__"
        let protected = clean.replacingOccurrences(of: "AC/DC", with: placeholder, options: .caseInsensitive)

        let pattern = #"(?i)(?:\s*(?:,|;|&|\/|\||•|\\)\s*|\s+(?:feat\.?|ft\.?|with|vs\.?|x)\s+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [TextSegment(text: clean, isClickable: true, value: clean)]
        }

        let nsString = protected as NSString
        let matches = regex.matches(in: protected, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else {
            return [TextSegment(text: clean, isClickable: true, value: clean)]
        }

        var segments: [TextSegment] = []
        var lastEnd = 0
        for match in matches {
            let textRange = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let artistText = nsString.substring(with: textRange).replacingOccurrences(of: placeholder, with: "AC/DC")
            let trimmedArtist = artistText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedArtist.isEmpty {
                segments.append(TextSegment(text: trimmedArtist, isClickable: true, value: trimmedArtist))
            }

            let delimText = nsString.substring(with: match.range)
            segments.append(TextSegment(text: delimText, isClickable: false, value: ""))

            lastEnd = match.range.location + match.range.length
        }
        if lastEnd < nsString.length {
            let remaining = nsString.substring(from: lastEnd).replacingOccurrences(of: placeholder, with: "AC/DC")
            let trimmed = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                segments.append(TextSegment(text: trimmed, isClickable: true, value: trimmed))
            }
        }
        return segments
    }

    /// Splits a genre string into interactive segments preserving intermediate delimiters.
    static func splitGenreSegments(_ raw: String) -> [TextSegment] {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let pattern = #"(?i)(?:\s*(?:,|;|&|\/|\||•)\s*|\s+and\s+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [TextSegment(text: clean, isClickable: true, value: clean)]
        }

        let nsString = clean as NSString
        let matches = regex.matches(in: clean, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else {
            return [TextSegment(text: clean, isClickable: true, value: clean)]
        }

        var segments: [TextSegment] = []
        var lastEnd = 0
        for match in matches {
            let textRange = NSRange(location: lastEnd, length: match.range.location - lastEnd)
            let genreText = nsString.substring(with: textRange).trimmingCharacters(in: .whitespacesAndNewlines)
            if !genreText.isEmpty {
                segments.append(TextSegment(text: genreText, isClickable: true, value: genreText))
            }

            let delimText = nsString.substring(with: match.range)
            segments.append(TextSegment(text: delimText, isClickable: false, value: ""))

            lastEnd = match.range.location + match.range.length
        }
        if lastEnd < nsString.length {
            let remaining = nsString.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            if !remaining.isEmpty {
                segments.append(TextSegment(text: remaining, isClickable: true, value: remaining))
            }
        }
        return segments
    }

    /// Returns a localized context menu title for navigating to an artist.
    @MainActor
    static func localizedGoToArtist(named name: String? = nil) -> String {
        let isRussian = SettingsManager.shared.language.hasPrefix("ru")
        if let name = name, !name.isEmpty {
            return isRussian ? "Перейти к исполнителю: \(name)" : "Go to Artist: \(name)"
        } else {
            return isRussian ? "Перейти к исполнителю" : "Go to Artist"
        }
    }

    /// Returns a localized context menu title for navigating to a genre.
    @MainActor
    static func localizedGoToGenre(named name: String? = nil) -> String {
        let isRussian = SettingsManager.shared.language.hasPrefix("ru")
        if let name = name, !name.isEmpty {
            return isRussian ? "Перейти к жанру: \(name)" : "Go to Genre: \(name)"
        } else {
            return isRussian ? "Перейти к жанру" : "Go to Genre"
        }
    }

    /// Resolves the canonical album group key containing `track` in the library.
    @MainActor
    static func findAlbumName(for track: Track, libraryVM: LibraryViewModel) -> String {
        if let exact = libraryVM.albumGroups.first(where: { $0.tracks.contains(where: { $0.id == track.id }) }) {
            return exact.album
        }
        let clean = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty,
           let matched = libraryVM.albumGroups.first(where: { $0.album.localizedCaseInsensitiveCompare(clean) == .orderedSame }) {
            return matched.album
        }
        return track.album
    }

    /// Finds an artist group and its artwork in the library by name.
    @MainActor
    static func findArtistGroup(named name: String, libraryVM: LibraryViewModel) -> (artist: String, tracks: [Track], artURL: URL?)? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let g = libraryVM.artistGroups.first(where: {
            $0.artist.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) {
            let art = UserArtworkManager.imageURL(for: .artist(g.artist)) ?? g.artURL
            return (g.artist, g.tracks, art)
        }
        if let g = libraryVM.artistGroups.first(where: {
            $0.artist.localizedCaseInsensitiveContains(clean) || clean.localizedCaseInsensitiveContains($0.artist)
        }) {
            let art = UserArtworkManager.imageURL(for: .artist(g.artist)) ?? g.artURL
            return (g.artist, g.tracks, art)
        }
        let matchingTracks = libraryVM.tracks.filter {
            $0.artist.localizedCaseInsensitiveContains(clean)
        }
        if !matchingTracks.isEmpty {
            return (clean, matchingTracks, matchingTracks.first?.albumArtURL)
        }
        return nil
    }

    /// Finds a genre group and its artwork in the library by name.
    @MainActor
    static func findGenreGroup(named name: String, libraryVM: LibraryViewModel) -> (genre: String, tracks: [Track], artURL: URL?)? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let g = libraryVM.genreGroups.first(where: {
            $0.genre.localizedCaseInsensitiveCompare(clean) == .orderedSame
        }) {
            let art = UserArtworkManager.imageURL(for: .genre(g.genre)) ?? g.artURL
            return (g.genre, g.tracks, art)
        }
        if let g = libraryVM.genreGroups.first(where: {
            $0.genre.localizedCaseInsensitiveContains(clean) || clean.localizedCaseInsensitiveContains($0.genre)
        }) {
            let art = UserArtworkManager.imageURL(for: .genre(g.genre)) ?? g.artURL
            return (g.genre, g.tracks, art)
        }
        let matchingTracks = libraryVM.tracks.filter {
            ($0.genre ?? "").localizedCaseInsensitiveContains(clean)
        }
        if !matchingTracks.isEmpty {
            return (clean, matchingTracks, matchingTracks.first?.albumArtURL)
        }
        return nil
    }
}

#if os(macOS)
/// Hover-interactive text label for clickable Artist, Album, and Genre metadata on macOS.
struct ClickableMetadataText: View {
    let text: String
    let font: Font
    let color: Color
    var lineLimit: Int? = 1
    var onTap: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        if let onTap {
            Button(action: onTap) {
                Text(text)
                    .font(font)
                    .foregroundColor(color)
                    .underline(isHovered, color: color)
                    .lineLimit(lineLimit)
                    .opacity(isHovered ? 0.85 : 1.0)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                guard hovering != isHovered else { return }
                isHovered = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isHovered {
                    isHovered = false
                    NSCursor.pop()
                }
            }
        } else {
            Text(text)
                .font(font)
                .foregroundColor(color)
                .lineLimit(lineLimit)
        }
    }
}

/// Renders multi-segment Artist/Genre labels where individual tokens are clickable while delimiters remain static.
struct ClickableMetadataSegmentsRow: View {
    let segments: [TextSegment]
    let font: Font
    let color: Color
    var onSelect: ((String) -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            ForEach(segments) { segment in
                if segment.isClickable, let onSelect {
                    ClickableMetadataText(
                        text: segment.text,
                        font: font,
                        color: color,
                        lineLimit: 1,
                        onTap: { onSelect(segment.value) }
                    )
                } else {
                    Text(segment.text)
                        .font(font)
                        .foregroundColor(color)
                        .lineLimit(1)
                }
            }
        }
    }
}
#endif
#endif
