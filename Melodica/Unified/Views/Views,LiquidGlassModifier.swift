// Views,LiquidGlassModifier.swift
// SwiftUI view modifier applying Apple's native Liquid Glass effect with an ultra-thin material fallback.

import SwiftUI

/// View modifier that wraps content in an interactive or static Liquid Glass shape.
public struct LiquidGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool

    public init(shape: S, interactive: Bool = true) {
        self.shape = shape
        self.interactive = interactive
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 27.0, *) {
            content
                .background(shape.fill(.ultraThinMaterial))
                .glassEffect(.regular, in: shape)
                .clipShape(shape)
        } else {
            content
                .background(shape.fill(.ultraThinMaterial))
                .clipShape(shape)
        }
    }
}

public extension View {
    /// Applies pure Apple Liquid Glass to the view within the specified shape.
    /// The OS handles refraction, specularity, and depth dynamically.
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S, interactive: Bool = true) -> some View {
        self.modifier(LiquidGlassModifier(shape: shape, interactive: interactive))
    }

    /// Applies pure Apple Liquid Glass in a Capsule shape.
    @ViewBuilder
    func liquidGlass(interactive: Bool = true) -> some View {
        self.liquidGlass(Capsule(), interactive: interactive)
    }
}
