// Models,SmartPlaylist.swift
// Model representing a user-defined or preset rule-based smart playlist.

import Foundation

/// Defines a smart playlist with a name, icon, list of filter rules, and match mode (all vs. any).
struct SmartPlaylist: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var icon: String
    var rules: [SmartPlaylistRule]
    var matchAll: Bool

    init(
        id: UUID = UUID(),
        name: String,
        icon: String = "sparkles",
        rules: [SmartPlaylistRule],
        matchAll: Bool = true
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.rules = rules
        self.matchAll = matchAll
    }
}
