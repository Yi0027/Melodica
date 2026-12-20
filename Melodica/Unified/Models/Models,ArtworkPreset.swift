// Models,ArtworkPreset.swift
// Data model representing a named group of reusable custom cover artwork presets.

import Foundation

/// Stores a user-created artwork preset collection and the file paths of its saved cover images.
struct ArtworkPresetGroup: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var artworkPaths: [String]
    var artworkNames: [String: String]?

    init(
        id: UUID = UUID(),
        name: String,
        artworkPaths: [String] = [],
        artworkNames: [String: String]? = nil
    ) {
        self.id = id
        self.name = name
        self.artworkPaths = artworkPaths
        self.artworkNames = artworkNames
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        artworkPaths = try c.decodeIfPresent([String].self, forKey: .artworkPaths) ?? []
        artworkNames = try c.decodeIfPresent([String: String].self, forKey: .artworkNames)
    }

    func label(for storedPath: String) -> String {
        let filename = URL(fileURLWithPath: storedPath).lastPathComponent
        if let custom = artworkNames?[filename], !custom.isEmpty {
            return custom
        }
        return URL(fileURLWithPath: storedPath).deletingPathExtension().lastPathComponent
    }
}
