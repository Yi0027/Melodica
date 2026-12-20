//
//  Services,ImmersiveMotionController.swift
//  Lightweight velocity-driven scroll inertia & edge-impact motion engine for floating chrome surfaces.
//

#if os(iOS) || os(macOS)
import SwiftUI
import Combine

/// Snapshot of scroll offset and boundary overscroll used for scroll-linked physics.
nonisolated struct ScrollMotionMetrics: Equatable, Sendable {
    var offsetY: CGFloat
    var overscrollTop: CGFloat
    var overscrollBottom: CGFloat
    var contentInsetTop: CGFloat
    var isValid: Bool
}

/// Identifies whether a floating chrome bar sits at the top or bottom edge.
enum ImmersiveChromeEdge: Sendable {
    case top
    case bottom
}

/// Simplified scroll interaction phase passed to `ImmersiveMotionController`.
enum ImmersiveScrollPhase: Equatable, Sendable {
    case interacting
    case decelerating
    case unspecified
}

/// Drives velocity-gated scroll inertia and edge-impact bounce for floating UI chrome.
@MainActor
final class ImmersiveMotionController: ObservableObject {
    static let shared = ImmersiveMotionController()

    private struct PhysicsConfig {
        let activationSpeed: CGFloat      // minimum pt/s barrier to engage chrome deflection
        let deactivationSpeed: CGFloat    // lower pt/s hysteresis threshold to release chrome
        let velocityScale: CGFloat        // pt/s scaling constant for soft-capped curves
        let overscrollPullScale: CGFloat  // multiplier for log1p overscroll pull

        let maxScrollTopUp: CGFloat = 7.0
        let maxScrollTopDown: CGFloat = 8.0
        let maxScrollBottomUp: CGFloat = 9.0
        let maxScrollBottomDown: CGFloat = 8.5

        let maxEdgePrimary: CGFloat = 10.5
        let maxEdgeSecondary: CGFloat = 6.0
        let maxImpactBoost: CGFloat = 5.5

        let minPhysicsResponse: Double = 0.14
        let maxPhysicsResponse: Double = 0.34
        let minPhysicsDamping: Double = 0.78
        let maxPhysicsDamping: Double = 0.88
        let minFollowTau: Double = 0.028
        let maxFollowTau: Double = 0.090
    }

    #if os(iOS)
    private let config = PhysicsConfig(
        activationSpeed: 300,
        deactivationSpeed: 180,
        velocityScale: 1450,
        overscrollPullScale: 1.15
    )
    #else
    private let config = PhysicsConfig(
        activationSpeed: 240,
        deactivationSpeed: 140,
        velocityScale: 1100,
        overscrollPullScale: 1.55
    )
    #endif

    private(set) var topChromeOffset: CGFloat = 0
    private(set) var bottomChromeOffset: CGFloat = 0
    private(set) var currentAnimation: Animation? = nil

    private var settleWorkItem: DispatchWorkItem?
    private var lastUpdateTime: CFAbsoluteTime = 0
    private var lastSampleTime: CFAbsoluteTime = 0
    private var pendingDeltaY: CGFloat = 0

    private var smoothedVelocity: CGFloat = 0      // pt/s (+ = scrolling down, - = scrolling up)
    private var lastApproachVelocity: CGFloat = 0  // pt/s prior to boundary impact
    private var isMotionEngaged: Bool = false

    private var overscrollEdge: ImmersiveChromeEdge? = nil
    private var peakOverscroll: CGFloat = 0
    private var lastOverscrollAmount: CGFloat = 0
    private var wasRebounding: Bool = false
    private var currentImpactResponse: Double = 0.22
    private var impactBoost: CGFloat = 0

    private var reboundSuppressionEdge: ImmersiveChromeEdge? = nil
    private var reboundSuppressionUntil: CFAbsoluteTime = 0

    private let overscrollThreshold: CGFloat = 1.5
    private let minUpdateInterval: CFAbsoluteTime = 0.008

    var isEnabled: Bool {
        SettingsManager.shared.animationStyle == .immersive
    }

    private init() {}

    /// Clears post-overscroll rebound suppression when a new user scroll interaction starts.
    func reportInteractionBegan() {
        reboundSuppressionEdge = nil
        reboundSuppressionUntil = 0
        wasRebounding = false
    }

    /// Feeds scroll delta and edge overscroll values from AppKit scroll views or SwiftUI scroll reporters.
    func reportScroll(
        deltaY: CGFloat,
        overscrollTop: CGFloat = 0,
        overscrollBottom: CGFloat = 0,
        phase: ImmersiveScrollPhase = .unspecified
    ) {
        guard isEnabled else {
            if topChromeOffset != 0 || bottomChromeOffset != 0 {
                resetImmediate()
            }
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        let currentEdge: ImmersiveChromeEdge?
        let overscrollAmount: CGFloat
        if overscrollTop > overscrollThreshold {
            currentEdge = .top
            overscrollAmount = overscrollTop
        } else if overscrollBottom > overscrollThreshold {
            currentEdge = .bottom
            overscrollAmount = overscrollBottom
        } else {
            currentEdge = nil
            overscrollAmount = 0
        }

        let inOverscroll = currentEdge != nil
        let transitionOverscroll = (currentEdge != overscrollEdge)

        // Accumulate deltas so throttled high-frequency frames (e.g. 120Hz ProMotion) never skew velocity.
        pendingDeltaY += deltaY
        if !inOverscroll && !transitionOverscroll && lastUpdateTime > 0 && (now - lastUpdateTime) < minUpdateInterval {
            return
        }

        let rawDt = lastSampleTime > 0 ? (now - lastSampleTime) : 0.016
        if rawDt > 0.22 {
            smoothedVelocity = 0
            lastApproachVelocity = 0
            impactBoost = 0
            isMotionEngaged = false
        }

        let elapsed = min(max(rawDt, 0.006), 0.08)
        let stepDelta = pendingDeltaY
        pendingDeltaY = 0
        lastSampleTime = now
        lastUpdateTime = now

        // Guard against programmatic scroll jumps / restoration teleports.
        if !inOverscroll && abs(stepDelta) > 280 && abs(smoothedVelocity) < 220 {
            return
        }

        settleWorkItem?.cancel()

        // MARK: Overscroll / Edge Impact
        if let edge = currentEdge {
            if overscrollEdge != edge {
                let matchesEdge: Bool = (edge == .top && lastApproachVelocity < 0) || (edge == .bottom && lastApproachVelocity > 0)
                let priorSpeed = matchesEdge ? abs(lastApproachVelocity) : 0
                let approachSpeed = min(4500, max(priorSpeed, abs(stepDelta / elapsed)))
                let excessImpact = max(0, approachSpeed - config.deactivationSpeed)
                let impactFactor = tanh(excessImpact / config.velocityScale)

                impactBoost = impactFactor * config.maxImpactBoost
                currentImpactResponse = 0.28 - (0.28 - 0.12) * Double(impactFactor)

                overscrollEdge = edge
                peakOverscroll = overscrollAmount
                lastOverscrollAmount = overscrollAmount
                wasRebounding = false
                smoothedVelocity = 0
                lastApproachVelocity = 0
                isMotionEngaged = false
            } else {
                peakOverscroll = max(peakOverscroll, overscrollAmount)
                if overscrollAmount < lastOverscrollAmount - 0.5 && phase != .interacting {
                    wasRebounding = true
                    impactBoost *= pow(0.15, elapsed / 0.10)
                } else {
                    impactBoost *= pow(0.40, elapsed / 0.10)
                }
                lastOverscrollAmount = overscrollAmount
            }

            let rawPull = log1p(max(0, overscrollAmount - overscrollThreshold)) * config.overscrollPullScale + impactBoost
            var primary = config.maxEdgePrimary * tanh(rawPull / config.maxEdgePrimary)
            var secondary = config.maxEdgeSecondary * tanh((rawPull * 0.56) / config.maxEdgeSecondary)

            if wasRebounding && phase == .decelerating {
                let reboundScale = min(1.0, overscrollAmount / max(peakOverscroll, 1.0))
                primary *= reboundScale
                secondary *= reboundScale
            }

            let targetTop: CGFloat
            let targetBottom: CGFloat
            if edge == .top {
                // Hitting top edge: content pulls down (+y), bars deflect down (+y).
                targetTop = primary
                targetBottom = secondary
            } else {
                // Hitting bottom edge: content pulls up (-y), bars deflect up (-y).
                targetTop = -secondary
                targetBottom = -primary
            }

            commitOffsets(
                top: targetTop,
                bottom: targetBottom,
                animation: .interactiveSpring(response: currentImpactResponse, dampingFraction: 0.82)
            )

            // Do not auto-settle while a finger is actively holding in overscroll.
            if phase != .interacting {
                scheduleSettle(after: 0.12)
            }
            return
        }

        // MARK: Exiting Overscroll
        if let exitedEdge = overscrollEdge {
            if phase == .decelerating || wasRebounding {
                reboundSuppressionEdge = exitedEdge
                reboundSuppressionUntil = now + 0.18
            }
            overscrollEdge = nil
            peakOverscroll = 0
            lastOverscrollAmount = 0
            wasRebounding = false
            impactBoost = 0
            smoothedVelocity = 0
            lastApproachVelocity = 0
            isMotionEngaged = false
            pendingDeltaY = 0
            settle()
            return
        }

        // MARK: Free Scroll (Velocity-Gated & Soft-Capped)
        if phase == .interacting {
            reboundSuppressionEdge = nil
            reboundSuppressionUntil = 0
        } else if let supEdge = reboundSuppressionEdge, now < reboundSuppressionUntil {
            let movingAwayFromEdge = (supEdge == .top && stepDelta > 0) || (supEdge == .bottom && stepDelta < 0)
            if movingAwayFromEdge {
                return
            }
        }

        if abs(stepDelta) < 0.25 {
            scheduleSettle(after: 0.12)
            return
        }

        let instantVelocity = max(-4800, min(4800, stepDelta / elapsed))
        let velAlpha = CGFloat(1.0 - exp(-elapsed / 0.045))
        smoothedVelocity += (instantVelocity - smoothedVelocity) * velAlpha
        lastApproachVelocity = smoothedVelocity

        let speed = abs(smoothedVelocity)
        if !isMotionEngaged {
            if speed >= config.activationSpeed {
                isMotionEngaged = true
            } else {
                if topChromeOffset != 0 || bottomChromeOffset != 0 {
                    commitOffsets(
                        top: 0,
                        bottom: 0,
                        animation: .spring(response: 0.34, dampingFraction: 0.86)
                    )
                }
                scheduleSettle(after: 0.12)
                return
            }
        } else if speed < config.deactivationSpeed {
            isMotionEngaged = false
            commitOffsets(
                top: 0,
                bottom: 0,
                animation: .spring(response: 0.34, dampingFraction: 0.86)
            )
            scheduleSettle(after: 0.12)
            return
        }

        let excessSpeed = max(0, speed - config.deactivationSpeed)
        let normalized = excessSpeed / config.velocityScale
        let heightFactor = tanh(pow(normalized, 1.15))
        let speedFactor = tanh(normalized * 0.95)

        // Opposite to scroll direction (follows content momentum):
        // - Scrolling down (stepDelta > 0, content moves up) -> negative y (bars shift UP)
        // - Scrolling up   (stepDelta < 0, content moves down) -> positive y (bars shift DOWN)
        let directionSign: CGFloat = smoothedVelocity >= 0 ? -1.0 : 1.0
        let targetTop = directionSign < 0
            ? (-heightFactor * config.maxScrollTopUp)
            : (heightFactor * config.maxScrollTopDown)
        let targetBottom = directionSign < 0
            ? (-heightFactor * config.maxScrollBottomUp)
            : (heightFactor * config.maxScrollBottomDown)

        let followTau = config.maxFollowTau - (config.maxFollowTau - config.minFollowTau) * Double(speedFactor)
        let blendAlpha = CGFloat(1.0 - exp(-elapsed / followTau))
        let newTop = topChromeOffset + (targetTop - topChromeOffset) * blendAlpha
        let newBottom = bottomChromeOffset + (targetBottom - bottomChromeOffset) * blendAlpha

        let springResponse = config.maxPhysicsResponse - (config.maxPhysicsResponse - config.minPhysicsResponse) * Double(speedFactor)
        let springDamping = config.maxPhysicsDamping - (config.maxPhysicsDamping - config.minPhysicsDamping) * Double(speedFactor)

        commitOffsets(
            top: newTop,
            bottom: newBottom,
            animation: .interactiveSpring(response: springResponse, dampingFraction: springDamping)
        )
        scheduleSettle(after: 0.12)
    }

    /// Smoothly springs panels back to their resting position when scrolling ends.
    func reportScrollEnded() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        settle()
    }

    /// Springs floating panels back to zero offset (preserving any active rebound suppression window).
    func settle() {
        smoothedVelocity = 0
        lastApproachVelocity = 0
        isMotionEngaged = false
        overscrollEdge = nil
        peakOverscroll = 0
        lastOverscrollAmount = 0
        wasRebounding = false
        impactBoost = 0
        pendingDeltaY = 0
        guard topChromeOffset != 0 || bottomChromeOffset != 0 else { return }

        let maxDeflection = max(abs(topChromeOffset), abs(bottomChromeOffset))
        let ratio = Double(min(1.0, maxDeflection / config.maxEdgePrimary))
        let response = 0.36 + 0.08 * ratio
        let damping = 0.84 - 0.10 * ratio
        commitOffsets(
            top: 0,
            bottom: 0,
            animation: .spring(response: response, dampingFraction: damping)
        )
    }

    /// Immediately clears any motion offset without triggering a trailing bounce (e.g., on tab/category switch).
    func resetImmediate() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        lastUpdateTime = 0
        lastSampleTime = 0
        pendingDeltaY = 0
        smoothedVelocity = 0
        lastApproachVelocity = 0
        isMotionEngaged = false
        overscrollEdge = nil
        peakOverscroll = 0
        lastOverscrollAmount = 0
        wasRebounding = false
        impactBoost = 0
        reboundSuppressionEdge = nil
        reboundSuppressionUntil = 0
        if topChromeOffset != 0 || bottomChromeOffset != 0 || currentAnimation != nil {
            commitOffsets(top: 0, bottom: 0, animation: nil, force: true)
        }
    }

    private func scheduleSettle(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.settle()
        }
        settleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func commitOffsets(top: CGFloat, bottom: CGFloat, animation: Animation?, force: Bool = false) {
        let isZeroSnap = (top == 0 && bottom == 0 && (topChromeOffset != 0 || bottomChromeOffset != 0))
        let movedEnough = abs(top - topChromeOffset) >= 0.04 || abs(bottom - bottomChromeOffset) >= 0.04
        guard force || isZeroSnap || movedEnough else { return }
        objectWillChange.send()
        topChromeOffset = top
        bottomChromeOffset = bottom
        currentAnimation = animation
    }
}

/// Leaf modifier so only floating chrome views observe `ImmersiveMotionController`.
struct ImmersiveChromeMotionModifier: ViewModifier {
    @ObservedObject private var motion = ImmersiveMotionController.shared
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let edge: ImmersiveChromeEdge
    let scale: CGFloat

    func body(content: Content) -> some View {
        let active = settings.animationStyle == .immersive && !reduceMotion
        let rawOffset = edge == .top ? motion.topChromeOffset : motion.bottomChromeOffset
        let appliedOffset = active ? rawOffset * scale : 0
        content
            .offset(y: appliedOffset)
            .animation(active ? motion.currentAnimation : nil, value: appliedOffset)
    }
}

/// Tactile spring press scale for toolbar/player buttons when Immersive animations are enabled.
struct ImmersivePressableStyle: ButtonStyle {
    @ObservedObject private var settings = SettingsManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var pressedScale: CGFloat = 0.92

    func makeBody(configuration: Configuration) -> some View {
        let enabled = settings.animationStyle == .immersive && !reduceMotion
        configuration.label
            .scaleEffect(enabled && configuration.isPressed ? pressedScale : 1.0)
            .animation(
                enabled ? .spring(response: 0.22, dampingFraction: 0.72) : .none,
                value: configuration.isPressed
            )
    }
}

private struct ImmersiveScrollReporterModifier: ViewModifier {
    var isScrolledDown: Binding<Bool>?
    let threshold: CGFloat

    @State private var scrollPhase: ScrollPhase = .idle
    @State private var hasInitializedBaseline: Bool = false

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { oldPhase, newPhase in
                scrollPhase = newPhase
                if newPhase == .interacting {
                    ImmersiveMotionController.shared.reportInteractionBegan()
                } else if (newPhase == .idle || newPhase == .animating) &&
                            (oldPhase == .interacting || oldPhase == .decelerating) {
                    ImmersiveMotionController.shared.reportScrollEnded()
                }
            }
            .onScrollGeometryChange(for: ScrollMotionMetrics.self) { geo in
                let isValid = geo.containerSize.height > 1 && geo.contentSize.height > 1
                let offsetY = geo.contentOffset.y + geo.contentInsets.top
                let overscrollTop = max(0, -offsetY)
                let maxContentEnd = max(0, geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom)
                let maxScrollableOffset = max(0, maxContentEnd - geo.containerSize.height)
                let overscrollBottom = max(0, offsetY - maxScrollableOffset)
                return ScrollMotionMetrics(
                    offsetY: offsetY,
                    overscrollTop: overscrollTop,
                    overscrollBottom: overscrollBottom,
                    contentInsetTop: geo.contentInsets.top,
                    isValid: isValid
                )
            } action: { oldValue, newValue in
                if let isScrolledDown, newValue.isValid {
                    let scrolled = newValue.offsetY > threshold
                    if isScrolledDown.wrappedValue != scrolled {
                        isScrolledDown.wrappedValue = scrolled
                    }
                }

                guard hasInitializedBaseline else {
                    if newValue.isValid {
                        hasInitializedBaseline = true
                    }
                    return
                }
                guard oldValue.isValid, newValue.isValid else { return }
                guard abs(newValue.contentInsetTop - oldValue.contentInsetTop) <= 0.5 else { return }
                guard scrollPhase == .interacting || scrollPhase == .decelerating else { return }

                let deltaY = newValue.offsetY - oldValue.offsetY
                let phase: ImmersiveScrollPhase = scrollPhase == .interacting ? .interacting : .decelerating
                ImmersiveMotionController.shared.reportScroll(
                    deltaY: deltaY,
                    overscrollTop: newValue.overscrollTop,
                    overscrollBottom: newValue.overscrollBottom,
                    phase: phase
                )
            }
            .onDisappear {
                if scrollPhase == .interacting || scrollPhase == .decelerating {
                    scrollPhase = .idle
                    ImmersiveMotionController.shared.reportScrollEnded()
                }
            }
    }
}

extension View {
    /// Applies scroll-linked inertia & boundary rubber-band offset to floating top or bottom chrome.
    func immersiveChromeMotion(_ edge: ImmersiveChromeEdge, scale: CGFloat = 1.0) -> some View {
        modifier(ImmersiveChromeMotionModifier(edge: edge, scale: scale))
    }

    /// Reports SwiftUI `ScrollView` offset deltas and overscroll bounds to `ImmersiveMotionController` (and optional `isScrolledDown` state).
    func reportImmersiveScroll(isScrolledDown: Binding<Bool>? = nil, threshold: CGFloat = 18) -> some View {
        modifier(ImmersiveScrollReporterModifier(isScrolledDown: isScrolledDown, threshold: threshold))
    }
}
#endif
