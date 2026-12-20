// Services,SmartPlaylistEngine.swift
// Evaluates Smart Playlist filter rules against library tracks.

import Foundation

/// Rule evaluation engine for filtering tracks in Smart Playlists.
struct SmartPlaylistEngine {

    /// Builds a lookup set of favorite track identifiers supporting both single-file and CUE virtual tracks.
    static func buildFavoriteKeySet(from favorites: [Track]) -> Set<String> {
        var keys = Set<String>()
        keys.reserveCapacity(favorites.count * 3)
        for fav in favorites {
            if let hash = fav.smartHash, !hash.isEmpty {
                keys.insert(hash)
            }
            if let fragment = fav.url.fragment, !fragment.isEmpty {
                keys.insert("\(fav.url.standardizedFileURL.path)#\(fragment)")
                keys.insert(fav.url.absoluteString)
            } else {
                keys.insert(fav.url.standardizedFileURL.path)
            }
        }
        return keys
    }

    /// Evaluates whether a track satisfies a list of smart playlist rules.
    static func evaluate(
        _ track: Track,
        rules: [SmartPlaylistRule],
        matchAll: Bool,
        favoriteURLs: Set<String>
    ) -> Bool {
        guard !rules.isEmpty else { return false }

        let results = rules.map {
            evaluate(track, rule: $0, favoriteURLs: favoriteURLs)
        }

        return matchAll ? results.allSatisfy { $0 } : results.contains(true)
    }

    /// Evaluates a single smart playlist rule against a track.
    static func evaluate(
        _ track: Track,
        rule: SmartPlaylistRule,
        favoriteURLs: Set<String>
    ) -> Bool {
        switch rule {
        case .titleContains(let text):
            return track.title.normalized().localizedCaseInsensitiveContains(text.normalized())

        case .artistContains(let text):
            return track.artist.normalized().localizedCaseInsensitiveContains(text.normalized())

        case .artistEquals(let text):
            let normalizedExpected = text.normalized()
            if track.artist.normalized().caseInsensitiveCompare(normalizedExpected) == .orderedSame {
                return true
            }
            let artists = track.artist
                .components(separatedBy: CharacterSet(charactersIn: "&,/;"))
                .map { $0.normalized() }

            return artists.contains {
                $0.caseInsensitiveCompare(normalizedExpected) == .orderedSame
            }

        case .albumContains(let text):
            return track.album.normalized().localizedCaseInsensitiveContains(text.normalized())

        case .albumEquals(let text):
            return track.album.normalized().caseInsensitiveCompare(text.normalized()) == .orderedSame

        case .genreContains(let text):
            return (track.genre ?? "").normalized().localizedCaseInsensitiveContains(text.normalized())

        case .genreEquals(let text):
            let normalizedExpected = text.normalized()
            let genreStr = (track.genre ?? "").normalized()
            if genreStr.caseInsensitiveCompare(normalizedExpected) == .orderedSame {
                return true
            }
            let genres = genreStr
                .components(separatedBy: CharacterSet(charactersIn: "&,/;"))
                .map { $0.normalized() }

            return genres.contains {
                $0.caseInsensitiveCompare(normalizedExpected) == .orderedSame
            }

        case .yearGreaterThan(let year):
            return (track.year ?? .min) > year

        case .yearLessThan(let year):
            return (track.year ?? .max) < year

        case .yearEquals(let year):
            return track.year == year

        case .durationGreaterThan(let duration):
            return track.duration > duration

        case .durationLessThan(let duration):
            return track.duration < duration

        case .hasLyrics(let value):
            return (track.hasLyrics || track.unsyncedLyrics != nil) == value

        case .hasReplayGain(let value):
            return (track.replayGain != nil) == value

        case .hasRating(let value):
            let hasRating = (track.rating ?? 0) > 0
            return hasRating == value

        case .ratingGreaterThan(let value):
            let stars = track.starRating
            return stars > value

        case .ratingLessThan(let value):
            let stars = track.starRating
            return stars < value

        case .ratingEquals(let value):
            let stars = track.starRating
            return stars == value

        case .isFavorite(let value):
            let isFav: Bool
            if let hash = track.smartHash, !hash.isEmpty, favoriteURLs.contains(hash) {
                isFav = true
            } else if let fragment = track.url.fragment, !fragment.isEmpty {
                let fragKey = "\(track.url.standardizedFileURL.path)#\(fragment)"
                isFav = favoriteURLs.contains(fragKey) || favoriteURLs.contains(track.url.absoluteString)
            } else {
                let key = track.url.standardizedFileURL.path
                isFav = favoriteURLs.contains(key)
            }
            return isFav == value
        }
    }
}

private extension String {
    /// Collapses redundant whitespace and trims leading/trailing spaces.
    func normalized() -> String {
        self
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
