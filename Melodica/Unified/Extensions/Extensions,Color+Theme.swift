// Extensions,Color+Theme.swift
// Theme color extensions and hex string conversion helpers for SwiftUI, AppKit, and UIKit.

import SwiftUI

#if os(macOS)
import AppKit

/// SwiftUI Color extensions providing dynamic theme colors and hex initialization on macOS.
extension Color {
    static var darkBg: Color { SettingsManager.shared.darkBg }
    static var darkSurface: Color { SettingsManager.shared.darkSurface }
    static var accent: Color { SettingsManager.shared.accent }
    static var textMain: Color { SettingsManager.shared.textMain }
    static var textMuted: Color { SettingsManager.shared.textMuted }
    static var lyricActive: Color { SettingsManager.shared.lyricActive }

    /// Initializes a SwiftUI Color from a 6-digit or 8-digit hex string.
    init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b, a: CGFloat
        switch hex.count {
        case 6:
            r = CGFloat((int >> 16) & 0xFF) / 255
            g = CGFloat((int >> 8) & 0xFF) / 255
            b = CGFloat(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = CGFloat((int >> 24) & 0xFF) / 255
            g = CGFloat((int >> 16) & 0xFF) / 255
            b = CGFloat((int >> 8) & 0xFF) / 255
            a = CGFloat(int & 0xFF) / 255
        default:
            return nil
        }
        self.init(red: r, green: g, blue: b, opacity: a)
    }
}

// MARK: - AppKit Theme Bridge

/// AppKit NSColor extensions providing dynamic theme colors.
extension NSColor {
    static var darkBg: NSColor {
        NSColor(SettingsManager.shared.darkBg)
    }
    static var darkSurface: NSColor {
        NSColor(SettingsManager.shared.darkSurface)
    }
    static var accent: NSColor {
        SettingsManager.shared.accentNSColor
    }
    static var textMain: NSColor {
        NSColor(SettingsManager.shared.textMain)
    }
    static var textMuted: NSColor {
        NSColor(SettingsManager.shared.textMuted)
    }
    static var lyricActive: NSColor {
        SettingsManager.shared.lyricActiveNSColor
    }
}

/// AppKit NSColor hex parsing and serialization utilities.
extension NSColor {
    /// Initializes an NSColor from a 6-digit or 8-digit hex string.
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b, a: CGFloat
        switch hex.count {
        case 6:
            r = CGFloat((int >> 16) & 0xFF) / 255
            g = CGFloat((int >> 8) & 0xFF) / 255
            b = CGFloat(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = CGFloat((int >> 24) & 0xFF) / 255
            g = CGFloat((int >> 16) & 0xFF) / 255
            b = CGFloat((int >> 8) & 0xFF) / 255
            a = CGFloat(int & 0xFF) / 255
        default:
            return nil
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    /// Converts the color to a `#RRGGBB` or `#RRGGBBAA` hex string.
    func toHex() -> String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#888888" }
        let r = Int(rgb.redComponent * 255)
        let g = Int(rgb.greenComponent * 255)
        let b = Int(rgb.blueComponent * 255)
        let a = Int(rgb.alphaComponent * 255)
        if a < 255 {
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

#elseif os(iOS)
import UIKit

/// SwiftUI Color extensions providing dynamic theme colors and hex initialization on iOS.
extension Color {
    static var darkBg: Color { SettingsManager.shared.darkBg }
    static var darkSurface: Color { SettingsManager.shared.darkSurface }
    static var accent: Color { SettingsManager.shared.accent }
    static var textMain: Color { SettingsManager.shared.textMain }
    static var textMuted: Color { SettingsManager.shared.textMuted }
    static var lyricActive: Color { SettingsManager.shared.lyricActive }

    /// Initializes a SwiftUI Color from a 6-digit or 8-digit hex string.
    init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b, a: CGFloat
        switch hex.count {
        case 6:
            r = CGFloat((int >> 16) & 0xFF) / 255
            g = CGFloat((int >> 8) & 0xFF) / 255
            b = CGFloat(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = CGFloat((int >> 24) & 0xFF) / 255
            g = CGFloat((int >> 16) & 0xFF) / 255
            b = CGFloat((int >> 8) & 0xFF) / 255
            a = CGFloat(int & 0xFF) / 255
        default:
            return nil
        }
        self.init(red: r, green: g, blue: b, opacity: a)
    }
}

// MARK: - UIKit Theme Bridge

/// UIKit UIColor extensions providing dynamic theme colors and hex conversion on iOS.
extension UIColor {
    static var darkBg: UIColor {
        UIColor(SettingsManager.shared.darkBg)
    }
    static var darkSurface: UIColor {
        UIColor(SettingsManager.shared.darkSurface)
    }
    static var accent: UIColor {
        UIColor(SettingsManager.shared.accent)
    }
    static var textMain: UIColor {
        UIColor(SettingsManager.shared.textMain)
    }
    static var textMuted: UIColor {
        UIColor(SettingsManager.shared.textMuted)
    }
    static var lyricActive: UIColor {
        UIColor(SettingsManager.shared.lyricActive)
    }

    /// Initializes a UIColor from a 6-digit or 8-digit hex string.
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r, g, b, a: CGFloat
        switch hex.count {
        case 6:
            r = CGFloat((int >> 16) & 0xFF) / 255
            g = CGFloat((int >> 8) & 0xFF) / 255
            b = CGFloat(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = CGFloat((int >> 24) & 0xFF) / 255
            g = CGFloat((int >> 16) & 0xFF) / 255
            b = CGFloat((int >> 8) & 0xFF) / 255
            a = CGFloat(int & 0xFF) / 255
        default:
            return nil
        }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    /// Converts the color to a `#RRGGBB` or `#RRGGBBAA` hex string.
    func toHex() -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#888888" }
        let ri = Int(r * 255)
        let gi = Int(g * 255)
        let bi = Int(b * 255)
        let ai = Int(a * 255)
        if ai < 255 {
            return String(format: "#%02X%02X%02X%02X", ri, gi, bi, ai)
        }
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}
#endif
