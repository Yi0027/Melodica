// Components,IOSGridLayoutHelper.swift
// Maps SettingsManager.albumGridSize into responsive SwiftUI GridItem columns for iPhone and iPad.

#if os(iOS)
import SwiftUI

/// Computes grid column layouts from `albumGridSize` tailored to compact iPhone widths and regular iPad widths.
enum IOSGridLayoutHelper {
    static func columns(for gridSize: Double, sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        if sizeClass == .regular {
            return [GridItem(.adaptive(minimum: max(120, gridSize)), spacing: 16)]
        }

        if gridSize <= 135 {
            // Compact: 3 columns on iPhone
            return Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        } else if gridSize <= 175 {
            // Standard: 2 columns on iPhone
            return Array(repeating: GridItem(.flexible(), spacing: 16), count: 2)
        } else {
            // Large: 1 column on iPhone
            return [GridItem(.flexible(), spacing: 18)]
        }
    }
}
#endif
