// Theme,IOSThemeManager.swift
// Dedicated iOS theme manager providing dynamic native colors and an independent iOS accent color setting.

#if os(iOS)
import SwiftUI
import UIKit
import Combine

/// Manages the active accent color and preset color palette for the iOS interface.
@MainActor
final class IOSThemeManager: ObservableObject {
    static let shared = IOSThemeManager()

    private let accentKey = "ios_accent_color_hex"

    // Default accent: Apple Music signature red/pink
    static let defaultAccentHex = "#FA2D48"

    static let presetColors: [(name: String, hex: String)] = [
        ("Apple Pink", "#FA2D48"),
        ("Crimson", "#FF3B30"),
        ("Sunset Orange", "#FF9500"),
        ("Amber Gold", "#FFCC00"),
        ("Emerald Green", "#34C759"),
        ("Teal", "#30B0C7"),
        ("Electric Cyan", "#32ADE6"),
        ("System Blue", "#007AFF"),
        ("Indigo", "#5856D6"),
        ("Vivid Purple", "#AF52DE"),
        ("Hot Magenta", "#FF2D55"),
        ("Graphite", "#8E8E93")
    ]

    @Published var accentHex: String {
        didSet {
            UserDefaults.standard.set(accentHex, forKey: accentKey)
        }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: accentKey)
        self.accentHex = (saved?.isEmpty == false) ? saved! : Self.defaultAccentHex
    }

    var accentColor: Color {
        Color(hex: accentHex) ?? Color(hex: Self.defaultAccentHex) ?? .red
    }

    var accentUIColor: UIColor {
        UIColor(accentColor)
    }

    func setAccent(hex: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            self.accentHex = hex
        }
    }

    func resetToDefault() {
        setAccent(hex: Self.defaultAccentHex)
    }
}
#endif
