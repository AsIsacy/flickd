import CoreGraphics
import Foundation

// MARK: - Shared Constants

public let flickdBypassTag: Int64 = 0x464C4B44 // 'FLKD'

// MARK: - Touch Primitives & Swipe Recognizer (Zero-Allocation Hot Path)

public struct FingerAnchor: Equatable {
    public var fingerID: Int32
    public var x: Float
    public var y: Float

    public init(fingerID: Int32 = 0, x: Float = 0, y: Float = 0) {
        self.fingerID = fingerID
        self.x = x
        self.y = y
    }
}

public struct ActiveTouchBuffer: Equatable {
    public var count: Int = 0
    public var f0 = FingerAnchor()
    public var f1 = FingerAnchor()
    public var f2 = FingerAnchor()
    public var f3 = FingerAnchor()
    public var f4 = FingerAnchor()

    public init() {}

    @inline(__always)
    public mutating func append(_ anchor: FingerAnchor) {
        if count < 5 {
            switch count {
            case 0: f0 = anchor
            case 1: f1 = anchor
            case 2: f2 = anchor
            case 3: f3 = anchor
            default: f4 = anchor
            }
        }
        count += 1
    }

    @inline(__always)
    public subscript(index: Int) -> FingerAnchor {
        switch index {
        case 0: return f0
        case 1: return f1
        case 2: return f2
        case 3: return f3
        default: return f4
        }
    }
}

public struct SwipeDetection: Equatable {
    public let direction: SwipeDirection
    public let avgDx: Float
    public let avgDy: Float

    public init(direction: SwipeDirection, avgDx: Float, avgDy: Float) {
        self.direction = direction
        self.avgDx = avgDx
        self.avgDy = avgDy
    }
}

public struct SwipeRecognizerState: Equatable {
    public private(set) var tracking: Bool = false
    public private(set) var triggered: Bool = false
    public private(set) var lockedOut: Bool = false
    public private(set) var startTime: Double = 0
    public private(set) var anchorCount: Int = 0
    private var a0 = FingerAnchor()
    private var a1 = FingerAnchor()
    private var a2 = FingerAnchor()
    private var a3 = FingerAnchor()
    private var a4 = FingerAnchor()

    public init() {}

    @inline(__always)
    public mutating func reset() {
        tracking = false
        triggered = false
        lockedOut = false
        startTime = 0
        anchorCount = 0
    }

    @inline(__always)
    private func getAnchor(_ idx: Int) -> FingerAnchor {
        switch idx {
        case 0: return a0
        case 1: return a1
        case 2: return a2
        case 3: return a3
        default: return a4
        }
    }

    @inline(__always)
    private mutating func setAnchor(_ idx: Int, _ val: FingerAnchor) {
        switch idx {
        case 0: a0 = val
        case 1: a1 = val
        case 2: a2 = val
        case 3: a3 = val
        default: a4 = val
        }
    }

    public mutating func processFrame(
        active: ActiveTouchBuffer,
        timestamp: Double,
        targetFingers: Int,
        threshold: Float,
        dominance: Float,
        maxDuration: Double
    ) -> SwipeDetection? {
        let activeCount = active.count

        // All fingers lifted -> reset everything
        if activeCount == 0 {
            reset()
            return nil
        }

        // More fingers than target (e.g. 4-finger Spaces/Mission Control) -> lock out until full lift
        if activeCount > targetFingers {
            lockedOut = true
            tracking = false
            return nil
        }

        if lockedOut || triggered {
            return nil
        }

        // Fewer than target fingers -> pause tracking (don't clear triggered/lockedOut)
        if activeCount < targetFingers {
            tracking = false
            return nil
        }

        // Exact targetFingers active!
        if !tracking {
            tracking = true
            startTime = timestamp
            anchorCount = targetFingers
            for i in 0..<targetFingers {
                setAnchor(i, active[i])
            }
            return nil
        }

        // Check duration window so resting fingers & drifting slowly doesn't trigger
        let elapsed = timestamp - startTime
        if elapsed > maxDuration {
            lockedOut = true
            tracking = false
            return nil
        }

        // Match each active finger to its anchor by fingerID and compute coherent displacement
        var sumDx: Float = 0
        var sumDy: Float = 0
        var matched = 0
        var minDx: Float = .greatestFiniteMagnitude
        var maxDx: Float = -.greatestFiniteMagnitude
        var minDy: Float = .greatestFiniteMagnitude
        var maxDy: Float = -.greatestFiniteMagnitude

        for i in 0..<targetFingers {
            let cur = active[i]
            for j in 0..<anchorCount {
                let anc = getAnchor(j)
                if anc.fingerID == cur.fingerID {
                    let dx = cur.x - anc.x
                    let dy = cur.y - anc.y
                    sumDx += dx
                    sumDy += dy
                    if dx < minDx { minDx = dx }
                    if dx > maxDx { maxDx = dx }
                    if dy < minDy { minDy = dy }
                    if dy > maxDy { maxDy = dy }
                    matched += 1
                    break
                }
            }
        }

        // If finger identities changed mid-gesture, re-anchor cleanly
        if matched != targetFingers {
            startTime = timestamp
            anchorCount = targetFingers
            for i in 0..<targetFingers {
                setAnchor(i, active[i])
            }
            return nil
        }

        let avgDx = sumDx / Float(targetFingers)
        let avgDy = sumDy / Float(targetFingers)
        let absDx = abs(avgDx)
        let absDy = abs(avgDy)
        let minCoherent = threshold * 0.35

        var detected: SwipeDirection? = nil
        if absDx >= threshold && absDx >= absDy * dominance {
            if avgDx > 0 && minDx >= minCoherent {
                detected = .right
            } else if avgDx < 0 && maxDx <= -minCoherent {
                detected = .left
            }
        } else if absDy >= threshold && absDy >= absDx * dominance {
            if avgDy > 0 && minDy >= minCoherent {
                detected = .up
            } else if avgDy < 0 && maxDy <= -minCoherent {
                detected = .down
            }
        }

        guard let dir = detected else {
            return nil
        }

        triggered = true
        return SwipeDetection(direction: dir, avgDx: avgDx, avgDy: avgDy)
    }
}

// MARK: - Coordinated Scroll Gesture Filter (R6)

public enum ScrollPhase: Int64, Equatable {
    case none = 0
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
    case mayBegin = 128

    public init(rawCGPhase: Int64) {
        switch rawCGPhase {
        case 1: self = .began
        case 2: self = .changed
        case 4: self = .ended
        case 8: self = .cancelled
        case 128: self = .mayBegin
        default: self = .none
        }
    }
}

public enum MomentumPhase: Int64, Equatable {
    case none = 0
    case begin = 1
    case `continue` = 2
    case end = 3

    public init(rawCGMomentum: Int64) {
        switch rawCGMomentum {
        case 1: self = .begin
        case 2: self = .continue
        case 3: self = .end
        default: self = .none
        }
    }
}

public struct ScrollEventInput: Equatable {
    public let isContinuous: Bool
    public let scrollPhase: ScrollPhase
    public let momentumPhase: MomentumPhase
    public let location: CGPoint
    public let userData: Int64
    public let timestamp: Double

    public init(
        isContinuous: Bool,
        scrollPhase: ScrollPhase,
        momentumPhase: MomentumPhase,
        location: CGPoint = .zero,
        userData: Int64 = 0,
        timestamp: Double
    ) {
        self.isContinuous = isContinuous
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.location = location
        self.userData = userData
        self.timestamp = timestamp
    }
}

public struct TouchFilterEffect: Equatable {
    public let discardHoldback: Bool
    public let emitCancelledAt: CGPoint?

    public init(discardHoldback: Bool = false, emitCancelledAt: CGPoint? = nil) {
        self.discardHoldback = discardHoldback
        self.emitCancelledAt = emitCancelledAt
    }
}

public enum ScrollFilterDecision: Equatable {
    case passThrough
    case drop
    case holdBack(cycleID: UInt64, deadline: Double, startedHoldback: Bool)
    case flushAndPassThrough
}

public struct ScrollGestureFilterState: Equatable {
    public static let maxMomentumSuppressDuration: Double = 0.5

    public private(set) var activeTouchCount: Int = 0
    public private(set) var sawMultiFingerInCurrentTouch: Bool = false
    public private(set) var isHoldingBack: Bool = false
    public private(set) var holdbackDeadline: Double = 0
    public private(set) var gestureCycleID: UInt64 = 0
    public private(set) var hasForwardedActiveScrollInCycle: Bool = false
    public private(set) var lastScrollLocation: CGPoint = .zero
    public private(set) var postLiftCooldownUntil: Double = 0
    public private(set) var suppressMomentumUntilEnd: Bool = false
    public private(set) var suppressMomentumDeadline: Double = 0

    public init() {}

    @discardableResult
    public mutating func reset() -> Bool {
        let wasHolding = isHoldingBack
        gestureCycleID &+= 1
        activeTouchCount = 0
        sawMultiFingerInCurrentTouch = false
        isHoldingBack = false
        holdbackDeadline = 0
        hasForwardedActiveScrollInCycle = false
        postLiftCooldownUntil = 0
        suppressMomentumUntilEnd = false
        suppressMomentumDeadline = 0
        return wasHolding
    }

    public mutating func updateTouchCount(
        _ activeCount: Int,
        timestamp: Double,
        filterEnabled: Bool,
        targetFingers: Int,
        postSwipeCooldown: Double
    ) -> TouchFilterEffect {
        guard filterEnabled else {
            if isHoldingBack || sawMultiFingerInCurrentTouch || hasForwardedActiveScrollInCycle || suppressMomentumUntilEnd || postLiftCooldownUntil > 0 {
                let discard = reset()
                activeTouchCount = activeCount
                return TouchFilterEffect(discardHoldback: discard, emitCancelledAt: nil)
            }
            activeTouchCount = activeCount
            return TouchFilterEffect()
        }

        activeTouchCount = activeCount

        if activeCount == 0 {
            var shouldDiscard = false
            if sawMultiFingerInCurrentTouch {
                gestureCycleID &+= 1
                postLiftCooldownUntil = timestamp + max(0.0, postSwipeCooldown)
                suppressMomentumUntilEnd = true
                suppressMomentumDeadline = timestamp + Self.maxMomentumSuppressDuration
                if isHoldingBack {
                    isHoldingBack = false
                    holdbackDeadline = 0
                    shouldDiscard = true
                }
            }
            sawMultiFingerInCurrentTouch = false
            hasForwardedActiveScrollInCycle = false
            return TouchFilterEffect(discardHoldback: shouldDiscard, emitCancelledAt: nil)
        }

        if activeCount >= targetFingers {
            if !sawMultiFingerInCurrentTouch {
                sawMultiFingerInCurrentTouch = true
                gestureCycleID &+= 1
                let wasHolding = isHoldingBack
                isHoldingBack = false
                holdbackDeadline = 0

                var cancelLocation: CGPoint? = nil
                if hasForwardedActiveScrollInCycle {
                    cancelLocation = lastScrollLocation
                    hasForwardedActiveScrollInCycle = false
                }
                return TouchFilterEffect(discardHoldback: wasHolding, emitCancelledAt: cancelLocation)
            }
            return TouchFilterEffect()
        }

        // 1 <= activeCount < targetFingers: preserve sawMultiFingerInCurrentTouch during lifting skew.
        return TouchFilterEffect()
    }

    public mutating func processScrollEvent(
        _ input: ScrollEventInput,
        filterEnabled: Bool,
        landingSkewWindow: Double
    ) -> ScrollFilterDecision {
        // Discrete mouse wheel events and Flickd-injected events always bypass immediately.
        if !input.isContinuous || input.userData == flickdBypassTag {
            return .passThrough
        }

        if !filterEnabled {
            if isHoldingBack {
                _ = reset()
                return .flushAndPassThrough
            }
            return .passThrough
        }

        // Enforce 0.5s safety cap on momentum suppression.
        if suppressMomentumUntilEnd && input.timestamp >= suppressMomentumDeadline {
            suppressMomentumUntilEnd = false
        }

        // Active multi-finger touch (or uneven lift before all fingers leave trackpad): drop all continuous scroll.
        if sawMultiFingerInCurrentTouch {
            if input.scrollPhase == .ended || input.scrollPhase == .cancelled {
                hasForwardedActiveScrollInCycle = false
            }
            isHoldingBack = false
            holdbackDeadline = 0
            return .drop
        }

        // Inertial momentum events.
        if input.momentumPhase != .none {
            if isHoldingBack {
                return .holdBack(cycleID: gestureCycleID, deadline: holdbackDeadline, startedHoldback: false)
            }
            if suppressMomentumUntilEnd {
                if input.momentumPhase == .end {
                    suppressMomentumUntilEnd = false
                }
                return .drop
            }
            if input.timestamp < postLiftCooldownUntil {
                return .drop
            }
            return .passThrough
        }

        // Already inside landing-skew holdback window: never extend original deadline.
        if isHoldingBack {
            lastScrollLocation = input.location
            if input.scrollPhase == .ended || input.scrollPhase == .cancelled {
                isHoldingBack = false
                holdbackDeadline = 0
                hasForwardedActiveScrollInCycle = false
                return .flushAndPassThrough
            }
            return .holdBack(cycleID: gestureCycleID, deadline: holdbackDeadline, startedHoldback: false)
        }

        // Inside post-lift cooldown after a multi-finger gesture:
        // drop trailing lift-skew events, but allow an intentional fresh 2-finger MayBegin/Began to enter holdback.
        if input.timestamp < postLiftCooldownUntil {
            if input.scrollPhase == .mayBegin || input.scrollPhase == .began {
                postLiftCooldownUntil = 0
                suppressMomentumUntilEnd = false
            } else {
                return .drop
            }
        }

        let isFreshStart = (input.scrollPhase == .mayBegin)
            || ((input.scrollPhase == .began || input.scrollPhase == .changed) && !hasForwardedActiveScrollInCycle)

        if landingSkewWindow > 0 && isFreshStart {
            hasForwardedActiveScrollInCycle = false
            gestureCycleID &+= 1
            isHoldingBack = true
            holdbackDeadline = input.timestamp + landingSkewWindow
            lastScrollLocation = input.location
            return .holdBack(cycleID: gestureCycleID, deadline: holdbackDeadline, startedHoldback: true)
        }

        if input.scrollPhase == .ended || input.scrollPhase == .cancelled {
            hasForwardedActiveScrollInCycle = false
        } else if input.scrollPhase == .began || input.scrollPhase == .changed || input.scrollPhase == .mayBegin {
            hasForwardedActiveScrollInCycle = true
        }
        lastScrollLocation = input.location
        return .passThrough
    }

    public mutating func completeHoldbackFlush(expectedCycleID: UInt64, lastLocation: CGPoint? = nil) -> Bool {
        guard isHoldingBack,
              gestureCycleID == expectedCycleID,
              !sawMultiFingerInCurrentTouch else {
            return false
        }
        isHoldingBack = false
        holdbackDeadline = 0
        hasForwardedActiveScrollInCycle = true
        if let loc = lastLocation {
            lastScrollLocation = loc
        }
        return true
    }
}
