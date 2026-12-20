//
//  LiquidGlass,LiquidGlassSurfaceStyle.swift
//  Configurable Liquid Glass surface style modifier for macOS 26+ UI elements.
//

#if os(macOS)
import SwiftUI

/// Applies the user-selected Liquid Glass surface preset for a given macOS UI element category.
@available(macOS 26.0, *)
struct MacOSLiquidGlassModifier<S: Shape>: ViewModifier {
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.colorScheme) private var colorScheme

    let element: LiquidGlassElement
    let shape: S
    let interactive: Bool

    private var isDark: Bool {
        colorScheme == .dark
    }

    private func applyInteractive(_ glass: Glass) -> Glass {
        interactive ? glass.interactive(true) : glass
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        switch settings.liquidGlassStyles[element] {
        case .original:
            content
                .glassEffect(applyInteractive(.regular), in: shape)
        case .clear:
            content
                .glassEffect(applyInteractive(.clear), in: shape)
        case .clearTint:
            content
                .glassEffect(
                    applyInteractive(.clear.tint(isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.35))),
                    in: shape
                )
        case .regularTint:
            content
                .glassEffect(
                    applyInteractive(.regular.tint(isDark ? Color.black.opacity(0.65) : Color.white.opacity(0.40))),
                    in: shape
                )
        case .clearBackdrop:
            content
                .background(
                    shape.fill(isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.25))
                )
                .glassEffect(applyInteractive(.clear), in: shape)
        case .custom:
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.25))
                    }
                }
                .overlay {
                    shape.stroke(
                        LinearGradient(
                            colors: isDark
                                ? [.white.opacity(0.16), .white.opacity(0.05), .white.opacity(0.10)]
                                : [.white.opacity(0.65), .black.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )
                    .clipShape(shape)
                }
                .clipShape(shape)
        }
    }
}

@available(macOS 26.0, *)
extension View {
    /// Applies the configured Liquid Glass surface style for the given UI element within `shape`.
    func macOSLiquidGlass<S: Shape>(_ element: LiquidGlassElement, in shape: S, interactive: Bool = false) -> some View {
        modifier(MacOSLiquidGlassModifier(element: element, shape: shape, interactive: interactive))
    }

    /// Applies the configured Liquid Glass surface style for the given UI element using the default glass shape.
    func macOSLiquidGlass(_ element: LiquidGlassElement, interactive: Bool = false) -> some View {
        modifier(MacOSLiquidGlassModifier(element: element, shape: DefaultGlassEffectShape(), interactive: interactive))
    }
}
#endif
