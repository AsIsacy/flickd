import CoreGraphics
import Darwin
import Foundation
import os

// MARK: - Black-Box Coordinated Gesture Simulation Harness

/// Models FlickdEngine's observable coordination of SwipeRecognizerState,
/// ScrollGestureFilterState, the main-thread holdback queue, and synthetic
/// kCGScrollPhaseCancelled CGEvent emission.
private final class GestureSimulationHarness {
    enum EmittedAction: Equatable {
        case swipeShortcut(SwipeDirection)
        case scrollEvent(phase: ScrollPhase, momentum: MomentumPhase, location: CGPoint, userData: Int64)
        case cancelledScrollEvent(CGEvent)

        static func == (lhs: EmittedAction, rhs: EmittedAction) -> Bool {
            switch (lhs, rhs) {
            case let (.swipeShortcut(a), .swipeShortcut(b)):
                return a == b
            case let (.scrollEvent(p1, m1, l1, u1), .scrollEvent(p2, m2, l2, u2)):
                return p1 == p2 && m1 == m2 && l1 == l2 && u1 == u2
            case let (.cancelledScrollEvent(e1), .cancelledScrollEvent(e2)):
                return e1.location == e2.location
                    && e1.getIntegerValueField(.scrollWheelEventScrollPhase) == e2.getIntegerValueField(.scrollWheelEventScrollPhase)
            default:
                return false
            }
        }
    }

    var filterEnabled = true
    var gesturesEnabled = true
    var targetFingers = 3
    var threshold: Float = 0.05
    var dominance: Float = 1.6
    var maxDuration: Double = 0.75
    var landingSkewWindow: Double = 0.045
    var postSwipeCooldown: Double = 0.20

    var swipeState = SwipeRecognizerState()
    var scrollFilter = ScrollGestureFilterState()

    struct BufferedScroll {
        let input: ScrollEventInput
    }
    var holdbackBuffer: [BufferedScroll] = []
    var scheduledFlush: (cycleID: UInt64, deadline: Double)? = nil

    var forwardedScrollEvents: [ScrollEventInput] = []
    var emittedCancelledEvents: [CGEvent] = []
    var firedSwipes: [SwipeDirection] = []
    var actions: [EmittedAction] = []

    func sendTouches(_ fingers: [FingerAnchor], timestamp: Double) {
        var buf = ActiveTouchBuffer()
        for f in fingers {
            buf.append(f)
        }

        let effect = scrollFilter.updateTouchCount(
            buf.count,
            timestamp: timestamp,
            filterEnabled: filterEnabled,
            targetFingers: targetFingers,
            postSwipeCooldown: postSwipeCooldown
        )

        if effect.discardHoldback {
            holdbackBuffer.removeAll()
            scheduledFlush = nil
        }

        if let cancelLoc = effect.emitCancelledAt {
            let cancelEvent = Self.makeCancelledScrollEvent(at: cancelLoc)
            emittedCancelledEvents.append(cancelEvent)
            actions.append(.cancelledScrollEvent(cancelEvent))
        }

        if gesturesEnabled {
            if let det = swipeState.processFrame(
                active: buf,
                timestamp: timestamp,
                targetFingers: targetFingers,
                threshold: threshold,
                dominance: dominance,
                maxDuration: maxDuration
            ) {
                firedSwipes.append(det.direction)
                actions.append(.swipeShortcut(det.direction))
            }
        }
    }

    @discardableResult
    func sendScroll(_ input: ScrollEventInput) -> ScrollFilterDecision {
        let decision = scrollFilter.processScrollEvent(
            input,
            filterEnabled: filterEnabled,
            landingSkewWindow: landingSkewWindow
        )
        switch decision {
        case .passThrough:
            forwardedScrollEvents.append(input)
            actions.append(.scrollEvent(
                phase: input.scrollPhase,
                momentum: input.momentumPhase,
                location: input.location,
                userData: input.userData
            ))
        case .drop:
            break
        case let .holdBack(cycleID, deadline, startedHoldback):
            holdbackBuffer.append(BufferedScroll(input: input))
            if startedHoldback {
                scheduledFlush = (cycleID, deadline)
            }
        case .flushAndPassThrough:
            scheduledFlush = nil
            let queued = holdbackBuffer
            holdbackBuffer.removeAll()
            for item in queued {
                let tagged = ScrollEventInput(
                    isContinuous: item.input.isContinuous,
                    scrollPhase: item.input.scrollPhase,
                    momentumPhase: item.input.momentumPhase,
                    location: item.input.location,
                    userData: flickdBypassTag,
                    timestamp: item.input.timestamp
                )
                forwardedScrollEvents.append(tagged)
                actions.append(.scrollEvent(
                    phase: tagged.scrollPhase,
                    momentum: tagged.momentumPhase,
                    location: tagged.location,
                    userData: tagged.userData
                ))
            }
            forwardedScrollEvents.append(input)
            actions.append(.scrollEvent(
                phase: input.scrollPhase,
                momentum: input.momentumPhase,
                location: input.location,
                userData: input.userData
            ))
        }
        return decision
    }

    @discardableResult
    func triggerScheduledFlush(expectedCycleID: UInt64) -> Bool {
        let lastLocation = holdbackBuffer.last?.input.location
        guard scrollFilter.completeHoldbackFlush(
            expectedCycleID: expectedCycleID,
            lastLocation: lastLocation
        ) else {
            return false
        }
        scheduledFlush = nil
        let queued = holdbackBuffer
        holdbackBuffer.removeAll()
        for item in queued {
            let tagged = ScrollEventInput(
                isContinuous: item.input.isContinuous,
                scrollPhase: item.input.scrollPhase,
                momentumPhase: item.input.momentumPhase,
                location: item.input.location,
                userData: flickdBypassTag,
                timestamp: item.input.timestamp
            )
            forwardedScrollEvents.append(tagged)
            actions.append(.scrollEvent(
                phase: tagged.scrollPhase,
                momentum: tagged.momentumPhase,
                location: tagged.location,
                userData: tagged.userData
            ))
        }
        return true
    }

    static func makeCancelledScrollEvent(at location: CGPoint) -> CGEvent {
        let src = CGEventSource(stateID: .hidSystemState)
        let ev = CGEvent(
            scrollWheelEvent2Source: src,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: 0,
            wheel3: 0
        )!
        ev.location = location
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: ScrollPhase.cancelled.rawValue)
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: MomentumPhase.none.rawValue)
        ev.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        ev.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
        ev.setIntegerValueField(.scrollWheelEventDeltaAxis3, value: 0)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis3, value: 0)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis3, value: 0)
        if let tagSrc = CGEventSource(stateID: .hidSystemState) {
            tagSrc.userData = flickdBypassTag
            ev.setSource(tagSrc)
        }
        ev.setIntegerValueField(.eventSourceUserData, value: flickdBypassTag)
        return ev
    }
}

// MARK: - GestureFilterTests

public enum GestureFilterTests {
    public static func register(in runner: TestRunner) {
        runner.register("GestureFilterTests.normalTwoFingerSwipeFlushesInOrderAndPassesThrough") {
            try testNormalTwoFingerSwipe()
        }
        runner.register("GestureFilterTests.restedTwoFingersMayBeginFlushThenBeganPassesThroughAndLateThirdFingerCancels") {
            try testMayBeginFlushThenBeganPassesThroughAndCancels()
        }
        runner.register("GestureFilterTests.fastTwoFingerFlickFlushesImmediatelyOnEnded") {
            try testFastTwoFingerFlickUnder45ms()
        }
        runner.register("GestureFilterTests.threeFingerSwipeWithLandingSkewDropsAllScrollAndFiresShortcut") {
            try testThreeFingerSwipeWithLandingSkew()
        }
        runner.register("GestureFilterTests.slowThirdFingerAfter45msEmitsSyntheticCancelledAndSuppressesRest") {
            try testSlowThirdFingerAfterHoldbackFlushed()
        }
        runner.register("GestureFilterTests.threeFingerSwipeWithLiftingSkewSuppressesTrailingScrollAndMomentum") {
            try testThreeFingerSwipeWithLiftingSkewAndMomentum()
        }
        runner.register("GestureFilterTests.abaRacePreventedByGestureCycleID") {
            try testABARacePreventedByCycleID()
        }
        runner.register("GestureFilterTests.subsequentIntentionalTwoFingerSwipeWorksAfterThreeFingerSwipe") {
            try testSubsequentIntentionalTwoFingerSwipe()
        }
        runner.register("GestureFilterTests.discreteMouseWheelAndBypassTagAlwaysPassThrough") {
            try testDiscreteMouseWheelAndBypassTag()
        }
        runner.register("GestureFilterTests.filterDisabledAndZeroSkewWindowBehavior") {
            try testFilterDisabledAndZeroSkewWindow()
        }
        runner.register("GestureFilterTests.fourFingerLockoutSuppressesSwipeButBlocksScroll") {
            try testFourFingerLockout()
        }
        runner.register("GestureFilterTests.rapidAlternatingTwoThreeTwoAround45msAnd200msBoundaries") {
            try testRapidAlternatingAround45msAnd200msBoundaries()
        }
        runner.register("GestureFilterTests.chromeHistorySwiperMultiStepScenarios") {
            try testChromeHistorySwiperScenarios()
        }
        runner.register("GestureFilterTests.boundaryZeroNegativeParamsAndIdleLiftoff") {
            try testZeroNegativeParamsAndIdleLiftoff()
        }
        runner.register("GestureFilterTests.concurrentStressWithSwipeRecognizerLoggerAndInstanceLock") {
            try testConcurrentStress()
        }
    }

    // 1. Normal 2-finger horizontal/vertical swipe
    private static func testNormalTwoFingerSwipe() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 320, y: 240)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.50, y: 0.50),
        ], timestamp: 1.000)

        let d1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 1.002))
        let d2 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 1.008))
        let d3 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 1.025))

        guard case let .holdBack(cycleID, deadline, true) = d1 else {
            try failTest("Expected mayBegin to start holdback, got \(d1)")
        }
        try assertApproxEqual(deadline, 1.047)
        guard case let .holdBack(cycle2, deadline2, false) = d2 else {
            try failTest("Expected began to append to holdback without starting new holdback, got \(d2)")
        }
        try assertEqual(cycle2, cycleID)
        try assertApproxEqual(deadline2, deadline, accuracy: 1e-9, "Holdback deadline must not extend")
        guard case let .holdBack(_, deadline3, false) = d3 else {
            try failTest("Expected changed to append to holdback, got \(d3)")
        }
        try assertApproxEqual(deadline3, deadline, accuracy: 1e-9)

        // Nothing forwarded before 45 ms expires
        try assertEqual(h.forwardedScrollEvents.count, 0)
        try assertEqual(h.holdbackBuffer.count, 3)

        // 45 ms window elapses without a 3rd finger
        let flushed = h.triggerScheduledFlush(expectedCycleID: cycleID)
        try assertTrue(flushed)
        try assertEqual(h.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin, .began, .changed])
        try assertEqual(h.forwardedScrollEvents.map(\.timestamp), [1.002, 1.008, 1.025])
        try assertTrue(h.forwardedScrollEvents.allSatisfy { $0.userData == flickdBypassTag })

        // Subsequent events pass through immediately with zero suppression
        let d4 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 1.060))
        let d5 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .ended, momentumPhase: .none, location: loc, timestamp: 1.090))
        let d6 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .begin, location: loc, timestamp: 1.095))
        let d7 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .end, location: loc, timestamp: 1.150))

        try assertEqual(d4, .passThrough)
        try assertEqual(d5, .passThrough)
        try assertEqual(d6, .passThrough)
        try assertEqual(d7, .passThrough)
        try assertEqual(h.forwardedScrollEvents.count, 7)
        try assertEqual(h.firedSwipes.count, 0)
        try assertEqual(h.emittedCancelledEvents.count, 0)

        h.sendTouches([], timestamp: 1.100)
    }

    // 1b. Resting 2 fingers >45ms (MayBegin flushes) then sliding (Began) must NOT double-holdback or lose cancel state
    private static func testMayBeginFlushThenBeganPassesThroughAndCancels() throws {
        let h = GestureSimulationHarness()
        let loc1 = CGPoint(x: 320, y: 240)
        let loc2 = CGPoint(x: 345, y: 255)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.50, y: 0.50),
        ], timestamp: 1.500)

        let dMayBegin = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc1, timestamp: 1.502))
        guard case let .holdBack(cycleID, _, true) = dMayBegin else {
            try failTest("Expected mayBegin to start holdback, got \(dMayBegin)")
        }

        // User pauses >45ms with 2 fingers resting -> MayBegin flushes to browser
        try assertTrue(h.triggerScheduledFlush(expectedCycleID: cycleID))
        try assertTrue(h.scrollFilter.hasForwardedActiveScrollInCycle)
        try assertEqual(h.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin])

        // At +60ms, user starts moving -> Began arrives and MUST pass through directly (no second 45ms stall)
        let dBegan = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc2, timestamp: 1.562))
        try assertEqual(dBegan, .passThrough, "Began after already-flushed MayBegin must pass through immediately without double holdback")
        try assertFalse(h.scrollFilter.isHoldingBack)
        try assertTrue(h.scrollFilter.hasForwardedActiveScrollInCycle)

        // If a 3rd finger then lands at +75ms, synthetic kCGScrollPhaseCancelled MUST still be emitted
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.42, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.52, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.62, y: 0.50),
        ], timestamp: 1.577)
        try assertEqual(h.emittedCancelledEvents.count, 1, "Late 3rd finger after flushed MayBegin + Began must emit kCGScrollPhaseCancelled")
        try assertEqual(h.emittedCancelledEvents[0].location, loc2)
    }

    // 2. Fast <45 ms 2-finger flick
    private static func testFastTwoFingerFlickUnder45ms() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 200, y: 180)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.45, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.55, y: 0.50),
        ], timestamp: 2.000)

        let d1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 2.002))
        guard case let .holdBack(cycleID, _, true) = d1 else {
            try failTest("Expected holdback start")
        }
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 2.006))
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 2.014))

        // Ended arrives at +22 ms (well under 45 ms)
        let dEnd = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .ended, momentumPhase: .none, location: loc, timestamp: 2.024))
        try assertEqual(dEnd, .flushAndPassThrough, "Ended inside holdback must flush immediately without waiting 45 ms")
        try assertFalse(h.scrollFilter.isHoldingBack)
        try assertEqual(h.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin, .began, .changed, .ended])

        // Stale timer callback should now no-op
        try assertFalse(h.triggerScheduledFlush(expectedCycleID: cycleID))

        // Trailing momentum passes straight through
        let dMom = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .begin, location: loc, timestamp: 2.028))
        try assertEqual(dMom, .passThrough)
        try assertEqual(h.forwardedScrollEvents.count, 5)
    }

    // 3. 3-finger horizontal swipe with realistic finger landing skew (15-40 ms)
    private static func testThreeFingerSwipeWithLandingSkew() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 500, y: 400)

        // Two fingers land first and begin sliding left (0-28 ms skew)
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.60, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.65, y: 0.50),
        ], timestamp: 3.000)

        let d1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 3.004))
        guard case let .holdBack(cycleID, _, true) = d1 else {
            try failTest("Expected holdback start")
        }
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 3.012))
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 3.022))

        // 3rd finger lands at +28 ms (within 45 ms landingSkewWindow)
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.57, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.62, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.67, y: 0.50),
        ], timestamp: 3.028)

        try assertTrue(h.scrollFilter.sawMultiFingerInCurrentTouch)
        try assertFalse(h.scrollFilter.isHoldingBack)
        try assertEqual(h.holdbackBuffer.count, 0, "Holdback buffer must be discarded when 3rd finger lands")
        try assertEqual(h.forwardedScrollEvents.count, 0, "ZERO scroll events may be forwarded to browser")
        try assertEqual(h.emittedCancelledEvents.count, 0, "No synthetic cancel needed since nothing was forwarded")
        try assertFalse(h.triggerScheduledFlush(expectedCycleID: cycleID), "Scheduled flush must be invalidated")

        // Further scroll events during 3-finger swipe are dropped
        let dLater = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 3.040))
        try assertEqual(dLater, .drop)

        // All 3 fingers move left past swipeThreshold (0.05)
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.50, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.55, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.60, y: 0.50),
        ], timestamp: 3.060)

        try assertEqual(h.firedSwipes, [.left], "3-finger left swipe should fire configured shortcut")
        try assertEqual(h.forwardedScrollEvents.count, 0, "Browser must receive 0 scroll events")
    }

    // 4. Slow 3rd-finger arrival after 45 ms holdback already flushed
    private static func testSlowThirdFingerAfterHoldbackFlushed() throws {
        let h = GestureSimulationHarness()
        let loc1 = CGPoint(x: 410, y: 300)
        let loc2 = CGPoint(x: 425, y: 312)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.50, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.55, y: 0.50),
        ], timestamp: 4.000)

        let d1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc1, timestamp: 4.002))
        guard case let .holdBack(cycleID, _, true) = d1 else {
            try failTest("Expected holdback start")
        }
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc1, timestamp: 4.010))
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc1, timestamp: 4.030))

        // 45 ms expires -> holdback flushes
        try assertTrue(h.triggerScheduledFlush(expectedCycleID: cycleID))
        try assertTrue(h.scrollFilter.hasForwardedActiveScrollInCycle)

        // Another live changed event at loc2 passes through before 3rd finger lands
        let dLive = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc2, timestamp: 4.055))
        try assertEqual(dLive, .passThrough)
        try assertEqual(h.scrollFilter.lastScrollLocation, loc2)

        // Slow 3rd finger arrives at +65 ms
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.48, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.53, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.58, y: 0.50),
        ], timestamp: 4.065)

        try assertEqual(h.emittedCancelledEvents.count, 1, "Must emit exactly one synthetic kCGScrollPhaseCancelled")
        let cancelEv = h.emittedCancelledEvents[0]
        try assertEqual(cancelEv.location, loc2, "Cancel event location must match lastScrollLocation")
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventScrollPhase), 8) // kCGScrollPhaseCancelled
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventMomentumPhase), 0) // .none
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), 0)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventDeltaAxis2), 0)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventDeltaAxis3), 0)
        try assertApproxEqual(cancelEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), 0.0)
        try assertApproxEqual(cancelEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2), 0.0)
        try assertApproxEqual(cancelEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis3), 0.0)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 0)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis3), 0)
        try assertEqual(cancelEv.getIntegerValueField(.eventSourceUserData), flickdBypassTag)

        // Remaining scroll events until full liftoff are dropped
        let dSuppressed1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc2, timestamp: 4.080))
        let dSuppressed2 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .ended, momentumPhase: .none, location: loc2, timestamp: 4.100))
        try assertEqual(dSuppressed1, .drop)
        try assertEqual(dSuppressed2, .drop)

        // Complete 3-finger right swipe
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.56, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.61, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.66, y: 0.50),
        ], timestamp: 4.110)
        try assertEqual(h.firedSwipes, [.right])
    }

    // 5. 3-finger horizontal swipe with finger lifting skew & trailing momentum
    private static func testThreeFingerSwipeWithLiftingSkewAndMomentum() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 600, y: 350)

        // 3 fingers land & swipe right
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.30, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.35, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.40, y: 0.50),
        ], timestamp: 5.000)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.38, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.43, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.48, y: 0.50),
        ], timestamp: 5.030)
        try assertEqual(h.firedSwipes, [.right])

        // 1 finger lifts early leaving 2 fingers sliding
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.45, y: 0.50),
        ], timestamp: 5.050)

        let dTrailing2F = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 5.055))
        let dTrailingEnd = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .ended, momentumPhase: .none, location: loc, timestamp: 5.070))
        try assertEqual(dTrailing2F, .drop, "2-finger lifting skew Changed must be dropped")
        try assertEqual(dTrailingEnd, .drop, "2-finger lifting skew Ended must be dropped")

        // All fingers lift at t = 5.080 -> starts 200 ms postSwipeCooldown (5.280) and suppressMomentumUntilEnd
        h.sendTouches([], timestamp: 5.080)
        try assertTrue(h.scrollFilter.suppressMomentumUntilEnd)
        try assertApproxEqual(h.scrollFilter.postLiftCooldownUntil, 5.280)

        // Trailing non-momentum changed inside 200 ms cooldown is dropped
        let dPostLiftChanged = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 5.120))
        try assertEqual(dPostLiftChanged, .drop)

        // Trailing inertial momentum Begin / Continue / End are all suppressed
        let dMomBegin = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .begin, location: loc, timestamp: 5.090))
        let dMomCont = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, location: loc, timestamp: 5.150))
        let dMomEnd = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .end, location: loc, timestamp: 5.220))
        try assertEqual(dMomBegin, .drop)
        try assertEqual(dMomCont, .drop)
        try assertEqual(dMomEnd, .drop)
        try assertFalse(h.scrollFilter.suppressMomentumUntilEnd, "suppressMomentumUntilEnd clears on MomentumPhase.end")
        try assertEqual(h.forwardedScrollEvents.count, 0)

        // Also test 0.5s maxMomentumSuppressDuration safety cap when .end never arrives
        let h2 = GestureSimulationHarness()
        h2.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.30, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.35, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.40, y: 0.50),
        ], timestamp: 10.000)
        h2.sendTouches([], timestamp: 10.050)
        try assertTrue(h2.scrollFilter.suppressMomentumUntilEnd)
        let dBeforeCap = h2.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, location: loc, timestamp: 10.400))
        try assertEqual(dBeforeCap, .drop)
        let dAfterCap = h2.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, location: loc, timestamp: 10.560))
        try assertEqual(dAfterCap, .passThrough, "Safety cap (0.5s) must release stuck momentum suppression")
        try assertFalse(h2.scrollFilter.suppressMomentumUntilEnd)
    }

    // 6. ABA race (gestureCycleID)
    private static func testABARacePreventedByCycleID() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 100, y: 100)

        // Cycle A: 2 fingers start holdback
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.50, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.55, y: 0.50),
        ], timestamp: 6.000)
        let d1 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 6.002))
        guard case let .holdBack(cycleA, _, true) = d1 else {
            try failTest("Expected holdback start for cycle A")
        }

        // 3rd finger touches and lifts quickly inside <45 ms
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.50, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.55, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.60, y: 0.50),
        ], timestamp: 6.015)
        h.sendTouches([], timestamp: 6.025)

        // Cycle B: New 2-finger gesture enters holdback inside the original 45 ms window
        h.sendTouches([
            FingerAnchor(fingerID: 4, x: 0.50, y: 0.50),
            FingerAnchor(fingerID: 5, x: 0.55, y: 0.50),
        ], timestamp: 6.035)
        let d2 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 6.036))
        guard case let .holdBack(cycleB, _, true) = d2 else {
            try failTest("Expected holdback start for cycle B")
        }
        try assertNotEqual(cycleA, cycleB)

        // Stale timer for Cycle A fires at 6.047 -> MUST be rejected even though isHoldingBack == true!
        try assertFalse(h.triggerScheduledFlush(expectedCycleID: cycleA), "Stale cycleA timer must not flush cycleB's holdback")
        try assertTrue(h.scrollFilter.isHoldingBack)
        try assertEqual(h.forwardedScrollEvents.count, 0)

        // Cycle B's own timer succeeds at 6.081
        try assertTrue(h.triggerScheduledFlush(expectedCycleID: cycleB))
        try assertEqual(h.forwardedScrollEvents.count, 1)
    }

    // 7. Subsequent intentional 2-finger swipe after 3-finger swipe
    private static func testSubsequentIntentionalTwoFingerSwipe() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 300, y: 300)

        // First: 3-finger left swipe and full liftoff
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.60, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.65, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.70, y: 0.50),
        ], timestamp: 7.000)
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.52, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.57, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.62, y: 0.50),
        ], timestamp: 7.030)
        try assertEqual(h.firedSwipes, [.left])
        h.sendTouches([], timestamp: 7.060)

        // User intentionally starts a fresh 2-finger swipe soon after (e.g. +90 ms, inside 200 ms cooldown)
        h.sendTouches([
            FingerAnchor(fingerID: 4, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 5, x: 0.45, y: 0.50),
        ], timestamp: 7.150)

        let dStart = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 7.152))
        guard case let .holdBack(cycleID, _, true) = dStart else {
            try failTest("Fresh intentional 2-finger mayBegin must enter normal holdback, got \(dStart)")
        }
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 7.160))
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 7.180))

        try assertTrue(h.triggerScheduledFlush(expectedCycleID: cycleID))
        let dNext = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 7.210))
        try assertEqual(dNext, .passThrough)
        try assertEqual(h.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin, .began, .changed, .changed])
    }

    // 8. Discrete mouse wheel events & flickdBypassTag events always bypass untouched
    private static func testDiscreteMouseWheelAndBypassTag() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 250, y: 250)

        // Put filter into active 3-finger suppression AND cooldown
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 2, x: 0.45, y: 0.50),
            FingerAnchor(fingerID: 3, x: 0.50, y: 0.50),
        ], timestamp: 8.000)

        let discreteDuring3F = h.sendScroll(ScrollEventInput(isContinuous: false, scrollPhase: .none, momentumPhase: .none, location: loc, timestamp: 8.010))
        let bypassDuring3F = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, userData: flickdBypassTag, timestamp: 8.012))
        try assertEqual(discreteDuring3F, .passThrough)
        try assertEqual(bypassDuring3F, .passThrough)

        // Lift fingers -> active cooldown + momentum suppression
        h.sendTouches([], timestamp: 8.020)
        let discreteDuringCooldown = h.sendScroll(ScrollEventInput(isContinuous: false, scrollPhase: .none, momentumPhase: .none, location: loc, timestamp: 8.050))
        let bypassMomentumDuringCooldown = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, location: loc, userData: flickdBypassTag, timestamp: 8.055))
        try assertEqual(discreteDuringCooldown, .passThrough)
        try assertEqual(bypassMomentumDuringCooldown, .passThrough)
        try assertTrue(h.scrollFilter.suppressMomentumUntilEnd, "Bypass events must not alter suppression state")

        // Also during active 2-finger holdback
        h.sendTouches([
            FingerAnchor(fingerID: 4, x: 0.40, y: 0.50),
            FingerAnchor(fingerID: 5, x: 0.45, y: 0.50),
        ], timestamp: 8.300)
        let dHold = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 8.302))
        guard case .holdBack = dHold else { try failTest("Expected holdback") }

        let discreteDuringHold = h.sendScroll(ScrollEventInput(isContinuous: false, scrollPhase: .none, momentumPhase: .none, location: loc, timestamp: 8.310))
        let bypassDuringHold = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, userData: flickdBypassTag, timestamp: 8.312))
        try assertEqual(discreteDuringHold, .passThrough)
        try assertEqual(bypassDuringHold, .passThrough)
        try assertTrue(h.scrollFilter.isHoldingBack, "Discrete/bypass events must not disturb active holdback")
    }

    // 9. Filter disabled and zero landingSkewWindow
    private static func testFilterDisabledAndZeroSkewWindow() throws {
        // When filterEnabled == false, continuous scroll passes through immediately and active holdback is discarded on disable
        let h = GestureSimulationHarness()
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
        ], timestamp: 9.000)
        _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, timestamp: 9.002))
        try assertTrue(h.scrollFilter.isHoldingBack)

        h.filterEnabled = false
        h.sendTouches([], timestamp: 9.010)
        try assertFalse(h.scrollFilter.isHoldingBack)
        try assertEqual(h.holdbackBuffer.count, 0)

        let dPass = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, timestamp: 9.020))
        try assertEqual(dPass, .passThrough)

        // If filterEnabled flips false mid-holdback WITHOUT an intervening touch frame,
        // processScrollEvent must flush buffered + current events in FIFO order and invalidate the stale timer.
        let hFlip = GestureSimulationHarness()
        let dFlipHold = hFlip.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, timestamp: 9.030))
        guard case .holdBack(let oldCycle, _, true) = dFlipHold else {
            try failTest("Expected holdback start before mid-holdback disable")
        }
        try assertTrue(hFlip.scrollFilter.isHoldingBack)
        hFlip.filterEnabled = false
        let dFlipFlush = hFlip.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, timestamp: 9.040))
        try assertEqual(dFlipFlush, .flushAndPassThrough, "Disabling filter mid-holdback must flush buffered + current scroll in FIFO order")
        try assertFalse(hFlip.scrollFilter.isHoldingBack)
        try assertEqual(hFlip.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin, .began])
        try assertFalse(hFlip.scrollFilter.completeHoldbackFlush(expectedCycleID: oldCycle), "Old holdback cycle timer must be invalidated")

        // When landingSkewWindow == 0, holdback is bypassed, but late 3rd finger still emits cancel & drops remaining scroll
        let hZero = GestureSimulationHarness()
        hZero.landingSkewWindow = 0.0
        let loc = CGPoint(x: 150, y: 220)
        hZero.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
        ], timestamp: 9.100)
        let dBegan = hZero.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 9.102))
        try assertEqual(dBegan, .passThrough)

        hZero.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
            FingerAnchor(fingerID: 3, x: 0.6, y: 0.5),
        ], timestamp: 9.115)
        try assertEqual(hZero.emittedCancelledEvents.count, 1)
        try assertEqual(hZero.emittedCancelledEvents[0].location, loc)
        let dDropped = hZero.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 9.120))
        try assertEqual(dDropped, .drop)
    }

    // 10. 4-finger Spaces/Mission Control locks out 3-finger swipe while suppressing scroll
    private static func testFourFingerLockout() throws {
        let h = GestureSimulationHarness()
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.2, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.3, y: 0.5),
            FingerAnchor(fingerID: 3, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 4, x: 0.5, y: 0.5),
        ], timestamp: 11.000)
        try assertTrue(h.swipeState.lockedOut)
        try assertTrue(h.scrollFilter.sawMultiFingerInCurrentTouch)

        let dScroll = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, timestamp: 11.010))
        try assertEqual(dScroll, .drop)

        // Even if 1 finger lifts leaving 3 fingers moving, lockout holds until full liftoff
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
            FingerAnchor(fingerID: 3, x: 0.6, y: 0.5),
        ], timestamp: 11.030)
        try assertEqual(h.firedSwipes.count, 0)

        h.sendTouches([], timestamp: 11.060)
        try assertFalse(h.swipeState.lockedOut)
    }

    // 11. Rapid alternating 2F -> 3F -> 2F sequences around 45 ms & 200 ms boundaries
    private static func testRapidAlternatingAround45msAnd200msBoundaries() throws {
        let h = GestureSimulationHarness()
        let loc = CGPoint(x: 220, y: 310)

        // 2 fingers start holdback at t=12.001 (deadline = 12.046)
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
        ], timestamp: 12.000)
        let dStart = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 12.001))
        guard case let .holdBack(cycle1, deadline1, true) = dStart else {
            try failTest("Expected holdback start")
        }
        try assertApproxEqual(deadline1, 12.046, accuracy: 1e-9)

        // 3rd finger arrives at +44 ms (12.045 < 12.046) -> holdback discarded, 0 forwarded
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.4, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.5, y: 0.5),
            FingerAnchor(fingerID: 3, x: 0.6, y: 0.5),
        ], timestamp: 12.045)
        try assertEqual(h.forwardedScrollEvents.count, 0)
        try assertFalse(h.triggerScheduledFlush(expectedCycleID: cycle1))

        // Drop back to 2 fingers and back to 3 fingers WITHOUT full liftoff -> all scroll still dropped
        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.42, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.52, y: 0.5),
        ], timestamp: 12.060)
        try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 12.065)), .drop)

        h.sendTouches([
            FingerAnchor(fingerID: 1, x: 0.44, y: 0.5),
            FingerAnchor(fingerID: 2, x: 0.54, y: 0.5),
            FingerAnchor(fingerID: 3, x: 0.64, y: 0.5),
        ], timestamp: 12.075)
        try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 12.080)), .drop)

        // Full lift at t=12.100 -> 200 ms cooldown until 12.300
        h.sendTouches([], timestamp: 12.100)
        try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 12.299)), .drop)

        // At exact 200 ms (12.300), cooldown expires and fresh changed enters holdback
        let d200 = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 12.300))
        guard case let .holdBack(cycle2, _, true) = d200 else {
            try failTest("Expected holdback at exact 200ms cooldown boundary, got \(d200)")
        }
        try assertTrue(h.triggerScheduledFlush(expectedCycleID: cycle2))
        try assertEqual(h.forwardedScrollEvents.count, 1)
    }

    // 12. Multi-step Chrome HistorySwiper simulation (30ms skew vs 60ms cancel vs early-lift momentum + recovery)
    private static func testChromeHistorySwiperScenarios() throws {
        // Branch A: MayBegin -> Began -> Changed -> 3rd finger at 30ms -> 0 forwarded
        do {
            let h = GestureSimulationHarness()
            let loc = CGPoint(x: 500, y: 360)
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.60, y: 0.5), FingerAnchor(fingerID: 2, x: 0.65, y: 0.5)], timestamp: 20.000)
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 20.002))
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 20.010))
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 20.020))
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.56, y: 0.5), FingerAnchor(fingerID: 2, x: 0.61, y: 0.5), FingerAnchor(fingerID: 3, x: 0.66, y: 0.5)], timestamp: 20.030)
            try assertEqual(h.forwardedScrollEvents.count, 0)
            try assertEqual(h.emittedCancelledEvents.count, 0)
        }

        // Branch B: MayBegin -> Began -> Changed -> flush -> Changed -> 3rd finger at 60ms -> Cancelled at exact lastScrollLocation
        do {
            let h = GestureSimulationHarness()
            let locA = CGPoint(x: 500, y: 360)
            let locB = CGPoint(x: 518, y: 364)
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.40, y: 0.5), FingerAnchor(fingerID: 2, x: 0.45, y: 0.5)], timestamp: 21.000)
            guard case let .holdBack(cid, _, true) = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: locA, timestamp: 21.002)) else {
                try failTest("Expected holdback")
            }
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: locA, timestamp: 21.010))
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: locA, timestamp: 21.025))
            try assertTrue(h.triggerScheduledFlush(expectedCycleID: cid))
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: locB, timestamp: 21.052)), .passThrough)

            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.46, y: 0.5), FingerAnchor(fingerID: 2, x: 0.51, y: 0.5), FingerAnchor(fingerID: 3, x: 0.56, y: 0.5)], timestamp: 21.060)
            try assertEqual(h.emittedCancelledEvents.count, 1)
            let cancel = h.emittedCancelledEvents[0]
            try assertEqual(cancel.location, locB)
            try assertEqual(cancel.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
            try assertEqual(cancel.getIntegerValueField(.scrollWheelEventScrollPhase), 8)
            try assertEqual(cancel.getIntegerValueField(.scrollWheelEventMomentumPhase), 0)
            try assertEqual(cancel.getIntegerValueField(.eventSourceUserData), flickdBypassTag)
        }

        // Branch C: Early 1-finger lift after 3-finger swipe + Changed + MomentumBegin/Continue/End suppressed, then 2-finger swipe succeeds
        do {
            let h = GestureSimulationHarness()
            let loc = CGPoint(x: 400, y: 300)
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.30, y: 0.5), FingerAnchor(fingerID: 2, x: 0.35, y: 0.5), FingerAnchor(fingerID: 3, x: 0.40, y: 0.5)], timestamp: 22.000)
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.38, y: 0.5), FingerAnchor(fingerID: 2, x: 0.43, y: 0.5), FingerAnchor(fingerID: 3, x: 0.48, y: 0.5)], timestamp: 22.025)
            try assertEqual(h.firedSwipes, [.right])

            // Early 1-finger lift leaving 2 fingers
            h.sendTouches([FingerAnchor(fingerID: 1, x: 0.40, y: 0.5), FingerAnchor(fingerID: 2, x: 0.45, y: 0.5)], timestamp: 22.040)
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 22.045)), .drop)
            h.sendTouches([], timestamp: 22.060)
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .begin, location: loc, timestamp: 22.065)), .drop)
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, location: loc, timestamp: 22.090)), .drop)
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .end, location: loc, timestamp: 22.130)), .drop)
            try assertEqual(h.forwardedScrollEvents.count, 0)

            // Subsequent intentional 2-finger swipe succeeds
            h.sendTouches([FingerAnchor(fingerID: 4, x: 0.50, y: 0.5), FingerAnchor(fingerID: 5, x: 0.55, y: 0.5)], timestamp: 22.200)
            guard case let .holdBack(cid2, _, true) = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .mayBegin, momentumPhase: .none, location: loc, timestamp: 22.202)) else {
                try failTest("Expected holdback for subsequent 2-finger swipe")
            }
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 22.210))
            _ = h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .changed, momentumPhase: .none, location: loc, timestamp: 22.230))
            try assertTrue(h.triggerScheduledFlush(expectedCycleID: cid2))
            try assertEqual(h.sendScroll(ScrollEventInput(isContinuous: true, scrollPhase: .ended, momentumPhase: .none, location: loc, timestamp: 22.260)), .passThrough)
            try assertEqual(h.forwardedScrollEvents.map(\.scrollPhase), [.mayBegin, .began, .changed, .ended])
        }
    }

    // 13. Zero/negative params, idle activeCount == 0, and exact 0.5s momentum cap
    private static func testZeroNegativeParamsAndIdleLiftoff() throws {
        var filter = ScrollGestureFilterState()
        let idle = filter.updateTouchCount(0, timestamp: 30.0, filterEnabled: true, targetFingers: 3, postSwipeCooldown: -2.0)
        try assertFalse(idle.discardHoldback)
        try assertNil(idle.emitCancelledAt)
        try assertFalse(filter.suppressMomentumUntilEnd)

        // Negative landingSkewWindow & negative postSwipeCooldown
        _ = filter.updateTouchCount(2, timestamp: 31.0, filterEnabled: true, targetFingers: 3, postSwipeCooldown: -1.0)
        let loc = CGPoint(x: 15, y: 25)
        try assertEqual(filter.processScrollEvent(ScrollEventInput(isContinuous: true, scrollPhase: .began, momentumPhase: .none, location: loc, timestamp: 31.005), filterEnabled: true, landingSkewWindow: -0.05), .passThrough)
        let eff3 = filter.updateTouchCount(3, timestamp: 31.015, filterEnabled: true, targetFingers: 3, postSwipeCooldown: -1.0)
        try assertEqual(eff3.emitCancelledAt, loc)

        _ = filter.updateTouchCount(0, timestamp: 31.050, filterEnabled: true, targetFingers: 3, postSwipeCooldown: -1.0)
        try assertApproxEqual(filter.postLiftCooldownUntil, 31.050)
        try assertTrue(filter.suppressMomentumUntilEnd)

        // Exact 0.5s boundary when MomentumEnd never arrives
        try assertEqual(filter.processScrollEvent(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, timestamp: 31.549), filterEnabled: true, landingSkewWindow: 0.045), .drop)
        try assertEqual(filter.processScrollEvent(ScrollEventInput(isContinuous: true, scrollPhase: .none, momentumPhase: .continue, timestamp: 31.550), filterEnabled: true, landingSkewWindow: 0.045), .passThrough)
        try assertFalse(filter.suppressMomentumUntilEnd)
    }

    // 14. Thread contention / stress test on ScrollGestureFilterState + SwipeRecognizerState + Logger + InstanceLock
    private static func testConcurrentStress() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flickd-stress-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let group = DispatchGroup()
        var stateLock = os_unfair_lock()
        var swipe = SwipeRecognizerState()
        var filter = ScrollGestureFilterState()

        for t in 0..<8 {
            group.enter()
            DispatchQueue.global().async {
                for i in 0..<1000 {
                    let ts = Double(i) * 0.002 + Double(t) * 0.0001
                    var buf = ActiveTouchBuffer()
                    for f in 0..<(i % 4) {
                        buf.append(FingerAnchor(fingerID: Int32(f + 1), x: Float(0.25 + Double(f) * 0.1 + Double(i % 10) * 0.01), y: 0.5))
                    }
                    os_unfair_lock_lock(&stateLock)
                    _ = filter.updateTouchCount(buf.count, timestamp: ts, filterEnabled: true, targetFingers: 3, postSwipeCooldown: 0.20)
                    _ = swipe.processFrame(active: buf, timestamp: ts, targetFingers: 3, threshold: 0.05, dominance: 1.6, maxDuration: 0.75)
                    let phase: ScrollPhase = [.mayBegin, .began, .changed, .ended, .none][i % 5]
                    let mom: MomentumPhase = (phase == .none) ? .continue : .none
                    let dec = filter.processScrollEvent(ScrollEventInput(isContinuous: true, scrollPhase: phase, momentumPhase: mom, location: CGPoint(x: i, y: t), timestamp: ts + 0.001), filterEnabled: true, landingSkewWindow: 0.045)
                    if case let .holdBack(cid, _, true) = dec {
                        _ = filter.completeHoldbackFlush(expectedCycleID: cid, lastLocation: CGPoint(x: i, y: t))
                    }
                    os_unfair_lock_unlock(&stateLock)
                }
                group.leave()
            }
        }
        group.wait()

        // Concurrent Logger rotation stress (with stderr muted to /dev/null during burst)
        let logURL = tempDir.appendingPathComponent("stress.log")
        let logger = Logger(logFilePath: logURL.path, maxBytes: 1024)
        let savedStderr = Darwin.dup(STDERR_FILENO)
        try assertTrue(savedStderr >= 0)
        let devNull = Darwin.open("/dev/null", O_WRONLY)
        try assertTrue(devNull >= 0)
        _ = Darwin.dup2(devNull, STDERR_FILENO)
        _ = Darwin.close(devNull)

        for t in 0..<6 {
            group.enter()
            DispatchQueue.global().async {
                for i in 0..<200 {
                    logger.debugMode = (i % 2 == 0)
                    logger.info("t=\(t) i=\(i) \(String(repeating: "Z", count: 40))")
                    logger.debug("t=\(t) d=\(i)")
                }
                group.leave()
            }
        }
        group.wait()
        _ = Darwin.dup2(savedStderr, STDERR_FILENO)
        _ = Darwin.close(savedStderr)

        try assertTrue(FileManager.default.fileExists(atPath: logURL.path))
        try assertTrue(FileManager.default.fileExists(atPath: logURL.path + ".1"))

        // Concurrent InstanceLock contention on isolated path
        let lockPath = tempDir.appendingPathComponent("stress.lock").path
        var holderLock = os_unfair_lock()
        var activeHolders = 0
        var maxObservedHolders = 0
        var acquisitions = 0

        for _ in 0..<8 {
            group.enter()
            DispatchQueue.global().async {
                for _ in 0..<100 {
                    let lock = InstanceLock(lockPath: lockPath)
                    if lock.acquire() {
                        os_unfair_lock_lock(&holderLock)
                        activeHolders += 1
                        acquisitions += 1
                        if activeHolders > maxObservedHolders {
                            maxObservedHolders = activeHolders
                        }
                        os_unfair_lock_unlock(&holderLock)
                        usleep(30)
                        os_unfair_lock_lock(&holderLock)
                        activeHolders -= 1
                        os_unfair_lock_unlock(&holderLock)
                        lock.release()
                    }
                }
                group.leave()
            }
        }
        group.wait()
        try assertEqual(maxObservedHolders, 1, "At most one InstanceLock holder may hold the lock at a time")
        try assertTrue(acquisitions > 0)
    }
}
