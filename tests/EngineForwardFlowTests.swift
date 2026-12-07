import AppKit
import CoreGraphics
import Foundation

public enum EngineForwardFlowTests {
    public static func register(in runner: TestRunner) {
        runner.register("EngineForwardFlowTests.statusBarAndEngineConfigTogglePersistAndReload") {
            try testStatusBarAndEngineConfigTogglePersistAndReload()
        }
        runner.register("EngineForwardFlowTests.discreteMouseScrollReversalVerticalHorizontalAndContinuousUntouched") {
            try testDiscreteMouseScrollReversal()
        }
        runner.register("EngineForwardFlowTests.threeFingerSwipeMTTouchToShortcutAndAppScoping") {
            try testThreeFingerSwipeMTTouchToShortcutAndAppScoping()
        }
        runner.register("EngineForwardFlowTests.chromeScrollConflictFastTwoFingerFlickStrictFIFOOrder") {
            try testFastTwoFingerFlickStrictFIFOOrder()
        }
        runner.register("EngineForwardFlowTests.chromeScrollConflictTimerFlushAndThreeFingerLandingSkewDiscard") {
            try testTimerFlushAndThreeFingerLandingSkewDiscard()
        }
        runner.register("EngineForwardFlowTests.chromeScrollConflictSlowThirdFingerEmitsRealCancelledCGEvent") {
            try testSlowThirdFingerEmitsRealCancelledCGEvent()
        }
        runner.register("EngineForwardFlowTests.engineStartShutdownIdempotencyAndLoginItemRefreshCadence") {
            try testEngineStartShutdownAndLoginItemRefreshCadence()
        }
        runner.register("EngineForwardFlowTests.multitouchBridgeLoadsFrameworkAndAvoidsZeroFlickerOnReattach") {
            try testMultitouchBridgeLoadsFrameworkAndReattach()
        }
        runner.register("EngineForwardFlowTests.externalConfigEditsPreservedAndCorruptWIPProtectedOnMenuToggle") {
            try testExternalConfigEditsPreservedAndCorruptWIPProtected()
        }
        runner.register("EngineForwardFlowTests.restedTwoFingersMayBeginFlushThenBeganPassesThroughAndLateThirdFingerCancels") {
            try testRestedTwoFingersMayBeginFlushThenBeganPassesThroughAndCancels()
        }
        runner.register("EngineForwardFlowTests.dualTrackpadIsolationPreventsIdleDeviceFromClobberingActiveSwipe") {
            try testDualTrackpadIsolation()
        }
        runner.register("EngineForwardFlowTests.liftingSkewPostLiftCooldownMomentumSuppressionAndRecovery") {
            try testLiftingSkewCooldownMomentumSuppressionAndRecovery()
        }
        runner.register("EngineForwardFlowTests.swipeRejectionCasesZeroTrackpadMagicMouseBypassAndScrollTapTrampoline") {
            try testSwipeRejectionsZeroTrackpadBypassAndTapCallback()
        }
        runner.register("EngineForwardFlowTests.launchAtLoginErrorCallbackAndRequiresApprovalRedirect") {
            try testLaunchAtLoginErrorCallbackAndRequiresApproval()
        }
        runner.register("EngineForwardFlowTests.liveEngineWithNilMultitouchBridgeBypassesScrollHoldback") {
            try testLiveEngineWithNilMultitouchBridgeBypassesHoldback()
        }
    }

    // MARK: - Helpers

    private final class StubWorkspace: WorkspaceOpening {
        var openedURLs: [URL] = []
        var openedFiles: [String] = []
        func openURL(_ url: URL) -> Bool {
            openedURLs.append(url)
            return true
        }
        func openFile(atPath path: String) -> Bool {
            openedFiles.append(path)
            return true
        }
    }

    private final class CountingLoginItem: LoginItemControlling {
        var current: LoginItemStatus
        var statusReadCount = 0
        var setEnabledCalls: [Bool] = []
        var openSettingsCount = 0

        init(status: LoginItemStatus = .notRegistered) {
            self.current = status
        }

        var status: LoginItemStatus {
            statusReadCount += 1
            return current
        }

        @discardableResult
        func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
            setEnabledCalls.append(enabled)
            current = enabled ? .enabled : .notRegistered
            return current
        }

        func openLoginItemsSettings() {
            openSettingsCount += 1
        }
    }

    private final class StubAccessibility: AccessibilityControlling {
        var trusted: Bool
        var promptCount = 0
        var openSettingsCount = 0

        init(trusted: Bool) {
            self.trusted = trusted
        }

        func isTrusted() -> Bool { trusted }
        @discardableResult func promptIfUntrusted() -> Bool {
            promptCount += 1
            return trusted
        }
        func openAccessibilitySettings() {
            openSettingsCount += 1
        }
    }

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func ensureHeadlessApp() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
    }

    private static func menuItem(_ tag: StatusBarMenuItemTag, in menu: NSMenu) throws -> (index: Int, item: NSMenuItem) {
        for (idx, item) in menu.items.enumerated() where item.tag == tag.rawValue {
            return (idx, item)
        }
        try failTest("Missing menu item for tag \(tag)")
    }

    private static func performMenuItem(_ tag: StatusBarMenuItemTag, on controller: StatusBarController) throws {
        let found = try menuItem(tag, in: controller.menu)
        try assertTrue(found.item.isEnabled, "Expected menu item \(tag) to be enabled")
        controller.menu.performActionForItem(at: found.index)
    }

    private static func makeMTTouch(
        fingerID: Int32,
        x: Float,
        y: Float,
        state: Int32 = Int32(MTTouchStateTouching.rawValue),
        timestamp: Double = 0
    ) -> MTTouch {
        var t = MTTouch()
        t.state = state
        t.fingerID = fingerID
        t.timestamp = timestamp
        t.normalizedVector.position.x = x
        t.normalizedVector.position.y = y
        return t
    }

    private static func sendTouches(
        to engine: FlickdEngine,
        _ touches: [MTTouch],
        timestamp: Double,
        device: MTDeviceRef? = nil
    ) {
        var mutable = touches
        if mutable.isEmpty {
            engine.handleTouchFrame(device: device, touches: nil, count: 0, timestamp: timestamp)
        } else {
            mutable.withUnsafeMutableBufferPointer { buf in
                engine.handleTouchFrame(device: device, touches: buf.baseAddress, count: Int32(buf.count), timestamp: timestamp)
            }
        }
    }

    private static func makeScrollCGEvent(
        continuous: Bool,
        phase: ScrollPhase = .none,
        momentum: MomentumPhase = .none,
        location: CGPoint = CGPoint(x: 320, y: 240),
        delta1: Int64 = 0,
        fixed1: Double = 0,
        point1: Int64 = 0,
        delta2: Int64 = 0,
        fixed2: Double = 0,
        point2: Int64 = 0,
        userData: Int64 = 0
    ) throws -> CGEvent {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let ev = CGEvent(
            scrollWheelEvent2Source: src,
            units: continuous ? .pixel : .line,
            wheelCount: 2,
            wheel1: Int32(delta1),
            wheel2: Int32(delta2),
            wheel3: 0
        ) else {
            try failTest("Failed to construct CGEvent scrollWheelEvent2")
        }
        ev.location = location
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        ev.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: delta1)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixed1)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: point1)
        ev.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: delta2)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed2)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: point2)
        ev.setIntegerValueField(.eventSourceUserData, value: userData)
        return ev
    }

    private static func drainMainRunLoop(seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - 1. Real StatusBarController + FlickdEngine + ConfigStore Forward Flow

    private static func testStatusBarAndEngineConfigTogglePersistAndReload() throws {
        ensureHeadlessApp()
        let dir = try makeTempDir("flickd-engine-flow")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config/config.json")
        let logURL = dir.appendingPathComponent("logs/flickd.log")
        let logger = Logger(logFilePath: logURL.path)
        let store = ConfigStore(filePath: cfgURL.path, logger: logger)
        let loginItem = CountingLoginItem(status: .notRegistered)
        let ax = StubAccessibility(trusted: true)
        let workspace = StubWorkspace()

        var emittedShortcuts: [CompiledShortcut] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: loginItem,
            accessibility: ax,
            shortcutPoster: { emittedShortcuts.append($0) },
            scrollEventPoster: { _ in }
        )

        let controller = StatusBarController(
            engine: engine,
            loginItem: loginItem,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            logger: logger,
            showImmediately: false,
            onQuit: {}
        )

        // Initial load creates default config on disk and syncs real StatusBarController menu
        engine.loadConfig()
        try assertTrue(FileManager.default.fileExists(atPath: cfgURL.path))

        let gesturesItem = try menuItem(.gesturesToggle, in: controller.menu).item
        let scrollItem = try menuItem(.reverseScrollToggle, in: controller.menu).item
        try assertEqual(gesturesItem.state, .on)
        try assertEqual(scrollItem.state, .on)

        // Toggle Gestures off from real StatusBarController -> persists to disk via real FlickdEngine & ConfigStore
        try performMenuItem(.gesturesToggle, on: controller)
        try assertFalse(engine.currentStatus.gesturesEnabled)
        try assertEqual(gesturesItem.state, .off)
        var onDisk = try JSONDecoder().decode(Config.self, from: Data(contentsOf: cfgURL))
        try assertFalse(onDisk.gesturesEnabled, "Disabling gestures via menu must persist gesturesEnabled=false to disk")

        // Toggle Reverse Mouse Scroll off from real StatusBarController -> persists to disk
        try performMenuItem(.reverseScrollToggle, on: controller)
        try assertFalse(engine.currentStatus.reverseMouseScroll)
        try assertEqual(scrollItem.state, .off)
        onDisk = try JSONDecoder().decode(Config.self, from: Data(contentsOf: cfgURL))
        try assertFalse(onDisk.reverseMouseScroll, "Disabling reverse scroll via menu must persist reverseMouseScroll=false to disk")

        // External edit of config.json + menu "Reload Config" updates real engine + menu + active app gestures
        let editedJSON = """
        {
          "gesturesEnabled": true,
          "reverseMouseScroll": true,
          "apps": {
            "com.example.CustomBrowser": {
              "left": { "key": "tab", "modifiers": ["ctrl"] }
            }
          }
        }
        """
        try editedJSON.write(to: cfgURL, atomically: true, encoding: .utf8)
        try performMenuItem(.reloadConfig, on: controller)

        try assertTrue(engine.currentStatus.gesturesEnabled)
        try assertTrue(engine.currentStatus.reverseMouseScroll)
        try assertEqual(gesturesItem.state, .on)
        try assertEqual(scrollItem.state, .on)

        // Verify the reloaded custom app mapping actually fires on a real 3-finger left swipe
        engine.updateFrontmostApp("com.example.CustomBrowser")
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.60, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 2, x: 0.65, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 3, x: 0.70, y: 0.50, timestamp: 1.00),
        ], timestamp: 1.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 1.04),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 1.04),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 1.04),
        ], timestamp: 1.04)
        drainMainRunLoop(seconds: 0.05)
        try assertEqual(emittedShortcuts.count, 1)
        try assertEqual(emittedShortcuts[0].keyCode, 48) // Tab
        try assertTrue(emittedShortcuts[0].flags.contains(.maskControl))

        // Malformed user edit on disk: Reload falls back safely, and menu toggle refuses to clobber user's broken file
        let broken = "{ not valid json"
        try broken.write(to: cfgURL, atomically: true, encoding: .utf8)
        try performMenuItem(.reloadConfig, on: controller)
        try performMenuItem(.gesturesToggle, on: controller)
        try assertFalse(engine.currentStatus.gesturesEnabled)
        let preserved = try String(contentsOf: cfgURL, encoding: .utf8)
        try assertEqual(preserved, broken, "Menu toggle must not overwrite malformed config.json on disk")

        // Open Config & View Logs actions open the real engine paths
        try performMenuItem(.openConfig, on: controller)
        try performMenuItem(.viewLogs, on: controller)
        try assertTrue(workspace.openedFiles.contains(cfgURL.path))
        try assertTrue(workspace.openedFiles.contains(logURL.path))
        try assertTrue(FileManager.default.fileExists(atPath: logURL.path))
    }

    // MARK: - 2. Real Discrete Mouse Scroll Reversal via FlickdEngine.handleScrollEvent

    private static func testDiscreteMouseScrollReversal() throws {
        let dir = try makeTempDir("flickd-scroll-rev")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config.json")
        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: cfgURL.path, logger: logger)
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { _ in },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()

        // Discrete vertical scroll reverses all 3 fields without clobbering each other; horizontal stays untouched by default
        let mouseEv = try makeScrollCGEvent(
            continuous: false,
            delta1: 3, fixed1: 3.5, point1: 30,
            delta2: 2, fixed2: 2.0, point2: 20
        )
        let res = engine.handleScrollEvent(type: .scrollWheel, event: mouseEv)
        try assertNotNil(res, "Discrete mouse scroll must pass through")
        try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), -3)
        try assertApproxEqual(mouseEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), -3.5)
        try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -30)
        try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventDeltaAxis2), 2)
        try assertApproxEqual(mouseEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2), 2.0)
        try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 20)

        // Enabling reverseMouseHorizontalScroll in config reverses horizontal axis too
        var updatedCfg = store.load()
        updatedCfg.reverseMouseHorizontalScroll = true
        try assertTrue(store.save(updatedCfg))
        engine.reloadConfig()

        let mouseEvBoth = try makeScrollCGEvent(
            continuous: false,
            delta1: -4, fixed1: -4.25, point1: -40,
            delta2: 5, fixed2: 5.5, point2: 50
        )
        _ = engine.handleScrollEvent(type: .scrollWheel, event: mouseEvBoth)
        try assertEqual(mouseEvBoth.getIntegerValueField(.scrollWheelEventDeltaAxis1), 4)
        try assertApproxEqual(mouseEvBoth.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), 4.25)
        try assertEqual(mouseEvBoth.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 40)
        try assertEqual(mouseEvBoth.getIntegerValueField(.scrollWheelEventDeltaAxis2), -5)
        try assertApproxEqual(mouseEvBoth.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2), -5.5)
        try assertEqual(mouseEvBoth.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -50)

        // Turning off reverseMouseScroll leaves vertical axis untouched
        engine.setReverseMouseScroll(false)
        let untouchedEv = try makeScrollCGEvent(
            continuous: false,
            delta1: 3, fixed1: 3.0, point1: 30
        )
        _ = engine.handleScrollEvent(type: .scrollWheel, event: untouchedEv)
        try assertEqual(untouchedEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), 3)
        try assertApproxEqual(untouchedEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), 3.0)
        try assertEqual(untouchedEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 30)

        // Continuous trackpad scroll is NEVER reversed even when reverseMouseScroll == true
        engine.setReverseMouseScroll(true)
        engine.updateFrontmostApp("com.apple.TextEdit")
        let trackpadEv = try makeScrollCGEvent(
            continuous: true,
            phase: .changed,
            delta1: 6, fixed1: 6.0, point1: 60
        )
        let tpRes = engine.handleScrollEvent(type: .scrollWheel, event: trackpadEv)
        try assertNotNil(tpRes)
        try assertEqual(trackpadEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), 6)
        try assertApproxEqual(trackpadEv.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), 6.0)
        try assertEqual(trackpadEv.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 60)
    }

    // MARK: - 3. Real 3-Finger MTTouch Swipe -> Shortcuts & Per-App Scoping

    private static func testThreeFingerSwipeMTTouchToShortcutAndAppScoping() throws {
        let dir = try makeTempDir("flickd-mt-swipe")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var fired: [CompiledShortcut] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { fired.append($0) },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        func performSwipe(dx: Float, dy: Float, baseTime: Double) {
            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.40, y: 0.50, state: Int32(MTTouchStateMakeTouch.rawValue), timestamp: baseTime),
                makeMTTouch(fingerID: 2, x: 0.50, y: 0.50, state: Int32(MTTouchStateMakeTouch.rawValue), timestamp: baseTime),
                makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, state: Int32(MTTouchStateMakeTouch.rawValue), timestamp: baseTime),
            ], timestamp: baseTime)
            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.40 + dx, y: 0.50 + dy, timestamp: baseTime + 0.03),
                makeMTTouch(fingerID: 2, x: 0.50 + dx, y: 0.50 + dy, timestamp: baseTime + 0.03),
                makeMTTouch(fingerID: 3, x: 0.60 + dx, y: 0.50 + dy, timestamp: baseTime + 0.03),
            ], timestamp: baseTime + 0.03)
            sendTouches(to: engine, [], timestamp: baseTime + 0.06)
            drainMainRunLoop(seconds: 0.04)
        }

        // Left -> ⇧⌘] (30), Right -> ⇧⌘[ (33), Up -> ⌘T (17), Down -> ⌘W (13)
        performSwipe(dx: -0.09, dy: 0.0, baseTime: 10.0)
        performSwipe(dx: 0.09, dy: 0.0, baseTime: 11.0)
        performSwipe(dx: 0.0, dy: 0.09, baseTime: 12.0)
        performSwipe(dx: 0.0, dy: -0.09, baseTime: 13.0)

        try assertEqual(fired.map(\.keyCode), [30, 33, 17, 13], "Chrome 3-finger swipes must map to ], [, t, w")
        try assertEqual(fired.map(\.flags), [
            [.maskCommand, .maskShift],
            [.maskCommand, .maskShift],
            [.maskCommand],
            [.maskCommand],
        ])

        // Unconfigured app must not fire any shortcut
        fired.removeAll()
        engine.updateFrontmostApp("com.apple.TextEdit")
        performSwipe(dx: -0.09, dy: 0.0, baseTime: 14.0)
        try assertEqual(fired.count, 0, "Unconfigured app must not trigger swipe shortcuts")

        // Disabling gestures in Chrome must suppress all swipes
        engine.updateFrontmostApp("com.google.Chrome")
        engine.setGesturesEnabled(false)
        performSwipe(dx: -0.09, dy: 0.0, baseTime: 15.0)
        try assertEqual(fired.count, 0, "Disabled gestures must not trigger swipe shortcuts")
    }

    // MARK: - 4. Real FlickdEngine Fast 2-Finger Flick Strict FIFO Order

    private static func testFastTwoFingerFlickStrictFIFOOrder() throws {
        let dir = try makeTempDir("flickd-fifo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var postedScrollEvents: [CGEvent] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { _ in },
            scrollEventPoster: { postedScrollEvents.append($0) }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.45, y: 0.50, timestamp: 1.0),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 1.0),
        ], timestamp: 1.0)

        let e1 = try makeScrollCGEvent(continuous: true, phase: .mayBegin, delta2: 0, userData: 0x11223344)
        let e2 = try makeScrollCGEvent(continuous: true, phase: .began, delta2: 2, userData: 0x11223344)
        let e3 = try makeScrollCGEvent(continuous: true, phase: .changed, delta2: 4, userData: 0x11223344)
        let e4 = try makeScrollCGEvent(continuous: true, phase: .ended, delta2: 0, userData: 0x11223344)
        // Stamp non-zero source userData on the incoming events to verify tagBypassEvent
        // replaces the CGEventSource before setting flickdBypassTag on copied events.
        if let customSrc = CGEventSource(stateID: .hidSystemState) {
            customSrc.userData = 0x11223344
            for ev in [e1, e2, e3, e4] {
                ev.setSource(customSrc)
            }
        }

        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: e1), "mayBegin must be held back")
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: e2), "began must be held back")
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: e3), "changed must be held back")
        try assertEqual(postedScrollEvents.count, 0)

        // Ended within <45ms must post ALL 4 events in strict FIFO order and return nil so Ended cannot overtake them
        let endReturn = engine.handleScrollEvent(type: .scrollWheel, event: e4)
        try assertNil(endReturn, "Ended must be emitted after buffered events in FIFO order, not returned ahead of them")

        let phases = postedScrollEvents.map {
            ScrollPhase(rawCGPhase: $0.getIntegerValueField(.scrollWheelEventScrollPhase))
        }
        try assertEqual(phases, [.mayBegin, .began, .changed, .ended], "Fast 2-finger flick must emit strict FIFO phase sequence")
        try assertTrue(
            postedScrollEvents.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == flickdBypassTag },
            "All flushed fast-flick events must carry flickdBypassTag"
        )
        // Re-feeding every flushed event back into handleScrollEvent (as cgSessionEventTap does)
        // must pass through immediately with zero re-holdback loop!
        for flushedEv in postedScrollEvents {
            try assertNotNil(
                engine.handleScrollEvent(type: .scrollWheel, event: flushedEv),
                "Flushed fast-flick event must bypass Flickd's CGEventTap without re-entering holdback"
            )
        }
    }

    // MARK: - 5. Real FlickdEngine Timer Flush vs 3-Finger Landing Skew Discard

    private static func testTimerFlushAndThreeFingerLandingSkewDiscard() throws {
        let dir = try makeTempDir("flickd-timer-skew")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)

        // Branch A: Normal 2-finger scroll flushes after real 45ms timer
        do {
            var posted: [CGEvent] = []
            let engine = FlickdEngine(
                configStore: store,
                logger: logger,
                shortcutPoster: { _ in },
                scrollEventPoster: { posted.append($0) }
            )
            engine.loadConfig()
            engine.updateFrontmostApp("com.google.Chrome")

            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.45, y: 0.50, timestamp: 2.0),
                makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 2.0),
            ], timestamp: 2.0)

            let evMayBegin = try makeScrollCGEvent(continuous: true, phase: .mayBegin)
            let evBegan = try makeScrollCGEvent(continuous: true, phase: .began)
            let evChanged = try makeScrollCGEvent(continuous: true, phase: .changed)
            try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: evMayBegin))
            try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: evBegan))
            try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: evChanged))
            try assertEqual(posted.count, 0, "Events must stay buffered before 45ms timer expires")

            drainMainRunLoop(seconds: 0.08)
            try assertEqual(
                posted.map { ScrollPhase(rawCGPhase: $0.getIntegerValueField(.scrollWheelEventScrollPhase)) },
                [.mayBegin, .began, .changed],
                "Real 45ms RunLoop timer must flush held-back 2-finger scroll events in order"
            )
            try assertTrue(posted.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == flickdBypassTag })
            for flushedEv in posted {
                try assertNotNil(
                    engine.handleScrollEvent(type: .scrollWheel, event: flushedEv),
                    "Timer-flushed event must bypass Flickd's CGEventTap without re-entering holdback"
                )
            }

            // Subsequent live events pass straight through
            let liveChanged = try makeScrollCGEvent(continuous: true, phase: .changed)
            let liveEnded = try makeScrollCGEvent(continuous: true, phase: .ended)
            try assertNotNil(engine.handleScrollEvent(type: .scrollWheel, event: liveChanged))
            try assertNotNil(engine.handleScrollEvent(type: .scrollWheel, event: liveEnded))
        }

        // Branch B: 3rd finger arrives inside 45ms window -> holdback discarded, 0 scroll emitted, shortcut fires
        do {
            var posted: [CGEvent] = []
            var shortcuts: [CompiledShortcut] = []
            let engine = FlickdEngine(
                configStore: store,
                logger: logger,
                shortcutPoster: { shortcuts.append($0) },
                scrollEventPoster: { posted.append($0) }
            )
            engine.loadConfig()
            engine.updateFrontmostApp("com.google.Chrome")

            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.60, y: 0.50, timestamp: 3.00),
                makeMTTouch(fingerID: 2, x: 0.65, y: 0.50, timestamp: 3.00),
            ], timestamp: 3.00)

            let evMayBegin = try makeScrollCGEvent(continuous: true, phase: .mayBegin)
            let evBegan = try makeScrollCGEvent(continuous: true, phase: .began)
            try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: evMayBegin))
            try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: evBegan))

            // 3rd finger lands well within 45ms
            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.58, y: 0.50, timestamp: 3.015),
                makeMTTouch(fingerID: 2, x: 0.63, y: 0.50, timestamp: 3.015),
                makeMTTouch(fingerID: 3, x: 0.68, y: 0.50, timestamp: 3.015),
            ], timestamp: 3.015)

            // Complete 3-finger left swipe
            sendTouches(to: engine, [
                makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 3.035),
                makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 3.035),
                makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 3.035),
            ], timestamp: 3.035)

            // Wait well past 45ms timer to confirm stale flush never fires
            drainMainRunLoop(seconds: 0.08)
            try assertEqual(posted.count, 0, "3-finger landing skew must discard holdback and emit ZERO scroll/cancel events")
            try assertEqual(shortcuts.map(\.keyCode), [30], "3-finger left swipe in Chrome must fire ⇧⌘]")

            // Discrete external mouse scroll still works even during active 3-finger suppression
            let mouseEv = try makeScrollCGEvent(continuous: false, delta1: 2, fixed1: 2.0, point1: 20)
            try assertNotNil(engine.handleScrollEvent(type: .scrollWheel, event: mouseEv))
            try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), -2)
        }
    }

    // MARK: - 6. Real FlickdEngine Slow 3rd Finger -> Real Synthetic kCGScrollPhaseCancelled CGEvent

    private static func testSlowThirdFingerEmitsRealCancelledCGEvent() throws {
        let dir = try makeTempDir("flickd-cancel-cg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var posted: [CGEvent] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { _ in },
            scrollEventPoster: { posted.append($0) }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        let loc1 = CGPoint(x: 410, y: 300)
        let loc2 = CGPoint(x: 440, y: 320)

        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 4.00),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 4.00),
        ], timestamp: 4.00)

        _ = engine.handleScrollEvent(type: .scrollWheel, event: try makeScrollCGEvent(continuous: true, phase: .mayBegin, location: loc1))
        _ = engine.handleScrollEvent(type: .scrollWheel, event: try makeScrollCGEvent(continuous: true, phase: .began, location: loc1))

        // Let the real 45ms holdback flush
        drainMainRunLoop(seconds: 0.08)
        try assertEqual(posted.count, 2)
        posted.removeAll()

        // Forward a live Changed event at loc2
        let liveEv = try makeScrollCGEvent(continuous: true, phase: .changed, location: loc2)
        try assertNotNil(engine.handleScrollEvent(type: .scrollWheel, event: liveEv))

        // Slow 3rd finger arrives after holdback already flushed
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.48, y: 0.50, timestamp: 4.08),
            makeMTTouch(fingerID: 2, x: 0.53, y: 0.50, timestamp: 4.08),
            makeMTTouch(fingerID: 3, x: 0.58, y: 0.50, timestamp: 4.08),
        ], timestamp: 4.08)
        drainMainRunLoop(seconds: 0.05)

        try assertEqual(posted.count, 1, "Slow 3rd finger must emit exactly one synthetic kCGScrollPhaseCancelled CGEvent")
        let cancelEv = posted[0]
        try assertEqual(cancelEv.location, loc2)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventScrollPhase), ScrollPhase.cancelled.rawValue)
        try assertEqual(cancelEv.getIntegerValueField(.scrollWheelEventMomentumPhase), MomentumPhase.none.rawValue)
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

        // Subsequent scroll events while fingers remain down are dropped
        let droppedEv = try makeScrollCGEvent(continuous: true, phase: .changed, location: loc2)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: droppedEv))
    }

    // MARK: - 7. Real FlickdEngine start() / shutdown() Idempotency & Login Item Refresh

    private static func testEngineStartShutdownAndLoginItemRefreshCadence() throws {
        ensureHeadlessApp()
        let dir = try makeTempDir("flickd-lifecycle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config.json")
        let logURL = dir.appendingPathComponent("flickd.log")
        let logger = Logger(logFilePath: logURL.path)
        let store = ConfigStore(filePath: cfgURL.path, logger: logger)
        let loginItem = CountingLoginItem(status: .notRegistered)
        let ax = StubAccessibility(trusted: false)

        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: loginItem,
            accessibility: ax,
            shortcutPoster: { _ in },
            scrollEventPoster: { _ in }
        )

        var observedStatuses: [EngineStatusSnapshot] = []
        engine.onStatusChanged = { observedStatuses.append($0) }

        engine.start(promptAccessibility: false, loginItem: loginItem, accessibility: ax)
        defer { engine.shutdown() }

        try assertTrue(engine.currentStatus.isRunning)
        try assertEqual(engine.currentStatus.loginItemStatus, .notRegistered)
        try assertEqual(ax.promptCount, 0, "promptAccessibility=false must not prompt")
        let readsAfterStart = loginItem.statusReadCount
        try assertTrue(readsAfterStart >= 1, "start() must query loginItem.status")

        // Calling start() a second time while already running must be an idempotent no-op
        engine.start(promptAccessibility: true, loginItem: loginItem, accessibility: ax)
        try assertEqual(ax.promptCount, 0, "Idempotent second start() must not re-run startup side effects")
        try assertEqual(loginItem.statusReadCount, readsAfterStart, "Idempotent second start() must not re-query loginItem")

        // Explicit refreshStatus() (as invoked by menuWillOpen) picks up external loginItem changes
        loginItem.current = .enabled
        engine.refreshStatus()
        try assertEqual(engine.currentStatus.loginItemStatus, .enabled)
        try assertEqual(loginItem.statusReadCount, readsAfterStart + 1)

        observedStatuses.removeAll()
        engine.shutdown()
        try assertFalse(engine.currentStatus.isRunning)
        try assertEqual(observedStatuses.count, 1, "shutdown() must transition status once cleanly without intermediate trackpad=0 flicker (observed: \(observedStatuses))")
        try assertFalse(observedStatuses[0].isRunning)
        try assertEqual(observedStatuses[0].connectedTrackpadCount, 0)
        let logContents = try String(contentsOf: logURL, encoding: .utf8)
        try assertTrue(logContents.contains("flickd started"))
        try assertTrue(logContents.contains("flickd shut down cleanly"))
    }

    // MARK: - 8. Real MultitouchBridge Framework Loading & Zero-Flicker Reattach

    private static func testMultitouchBridgeLoadsFrameworkAndReattach() throws {
        try assertEqual(MemoryLayout<MTTouch>.stride, 96, "MTTouch C struct stride must be 96 bytes")

        let dir = try makeTempDir("flickd-mtbridge")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = Logger(logFilePath: dir.appendingPathComponent("mt.log").path)

        let noopCallback: MTContactCallbackFunction = { _, _, _, _, _ in 0 }
        do {
            let bridge = try assertNotNil(
                MultitouchBridge(logger: logger),
                "MultitouchSupport.framework must dlopen and resolve required symbols on macOS"
            )

            var observedCounts: [Int] = []
            bridge.onDevicesChanged = { observedCounts.append($0) }

            bridge.attachAll(callback: noopCallback, reason: "test-initial")
            let initialCount = bridge.connectedDeviceCount
            try assertTrue(initialCount >= 0)

            // Re-attaching when devices haven't changed must NOT flicker through 0
            observedCounts.removeAll()
            bridge.attachAll(callback: noopCallback, reason: "test-reattach")
            try assertEqual(bridge.connectedDeviceCount, initialCount)
            if initialCount > 0 {
                try assertFalse(
                    observedCounts.contains(0),
                    "attachAll re-attach must not emit a spurious 0-trackpad flicker (observed: \(observedCounts))"
                )
            }

            bridge.detachAll(callback: noopCallback)
            try assertEqual(bridge.connectedDeviceCount, 0)
        }

        // Constructing a second bridge after the first deallocates verifies deinit dlclose(handle)
        // cleanly balances dlopen without breaking subsequent framework loads.
        // Intentionally skip explicit detachAll() on secondBridge to verify deinit detaches
        // active devices and calls dlclose(handle) silently without firing onDevicesChanged.
        var callbackFiredDuringDeinit = false
        do {
            let secondBridge = try assertNotNil(
                MultitouchBridge(logger: logger),
                "MultitouchBridge must re-initialize cleanly after previous instance deinit/dlclose"
            )
            secondBridge.attachAll(callback: noopCallback, reason: "test-second-instance")
            secondBridge.onDevicesChanged = { _ in
                callbackFiredDuringDeinit = true
            }
            // Drop secondBridge while devices remain attached
        }
        try assertFalse(
            callbackFiredDuringDeinit,
            "MultitouchBridge.deinit must not fire onDevicesChanged during deallocation"
        )

        // Third bridge after implicit-deinit cleanup must still load and attach cleanly
        let thirdBridge = try assertNotNil(
            MultitouchBridge(logger: logger),
            "MultitouchBridge must initialize cleanly after implicit-detach deinit"
        )
        thirdBridge.attachAll(callback: noopCallback, reason: "test-third-instance")
        thirdBridge.detachAll(callback: noopCallback)
        try assertEqual(thirdBridge.connectedDeviceCount, 0)
    }

    // MARK: - 9. External Config Edit Preservation & Mid-Edit Corrupt File Protection

    private static func testExternalConfigEditsPreservedAndCorruptWIPProtected() throws {
        ensureHeadlessApp()
        let dir = try makeTempDir("flickd-ext-edit")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config.json")
        let logURL = dir.appendingPathComponent("flickd.log")
        let logger = Logger(logFilePath: logURL.path)
        let store = ConfigStore(filePath: cfgURL.path, logger: logger)
        let loginItem = CountingLoginItem(status: .notRegistered)
        let ax = StubAccessibility(trusted: true)
        var fired: [CompiledShortcut] = []

        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: loginItem,
            accessibility: ax,
            shortcutPoster: { fired.append($0) },
            scrollEventPoster: { _ in }
        )
        let controller = StatusBarController(
            engine: engine,
            loginItem: loginItem,
            accessibility: ax,
            workspace: StubWorkspace(),
            localizer: Localizer(language: .en),
            logger: logger,
            showImmediately: false,
            onQuit: {}
        )

        engine.loadConfig()

        // User edits config.json in an external editor (adds Brave) WITHOUT clicking Reload yet
        let userEdited = """
        {
          "gesturesEnabled": true,
          "reverseMouseScroll": true,
          "apps": {
            "com.brave.Browser": {
              "up": { "key": "n", "modifiers": ["cmd"] }
            }
          }
        }
        """
        try userEdited.write(to: cfgURL, atomically: true, encoding: .utf8)

        // User toggles Reverse Mouse Scroll off from the menu bar -> must merge onto disk edits, NEVER wipe Brave
        try performMenuItem(.reverseScrollToggle, on: controller)
        try assertFalse(engine.currentStatus.reverseMouseScroll)

        let diskAfterToggle = try JSONDecoder().decode(Config.self, from: Data(contentsOf: cfgURL))
        try assertFalse(diskAfterToggle.reverseMouseScroll)
        try assertEqual(diskAfterToggle.apps["com.brave.Browser"]?.up?.key, "n", "Menu toggle must preserve externally added app mappings")

        // The externally added Brave shortcut must also be active immediately in engine
        engine.updateFrontmostApp("com.brave.Browser")
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.40, timestamp: 1.00),
            makeMTTouch(fingerID: 2, x: 0.50, y: 0.40, timestamp: 1.00),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.40, timestamp: 1.00),
        ], timestamp: 1.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.50, timestamp: 1.04),
            makeMTTouch(fingerID: 2, x: 0.50, y: 0.50, timestamp: 1.04),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 1.04),
        ], timestamp: 1.04)
        drainMainRunLoop(seconds: 0.04)
        try assertEqual(fired.map(\.keyCode), [45], "Merged external Brave mapping (Cmd+N) must work immediately")

        // User starts editing config.json and saves broken WIP JSON WITHOUT clicking Reload yet
        let brokenWIP = "{ \"gesturesEnabled\": true, \"apps\": {"
        try brokenWIP.write(to: cfgURL, atomically: true, encoding: .utf8)

        // Toggling gestures in menu must NOT overwrite the user's broken WIP file on disk
        try performMenuItem(.gesturesToggle, on: controller)
        try assertFalse(engine.currentStatus.gesturesEnabled)
        let preservedWIP = try String(contentsOf: cfgURL, encoding: .utf8)
        try assertEqual(preservedWIP, brokenWIP, "Menu toggle must never clobber unsaved/broken WIP config.json")

        // If the user deletes the broken config.json and toggles a menu item, config.json must be recreated
        try FileManager.default.removeItem(at: cfgURL)
        try performMenuItem(.gesturesToggle, on: controller)
        try assertTrue(engine.currentStatus.gesturesEnabled)
        try assertTrue(FileManager.default.fileExists(atPath: cfgURL.path), "Menu toggle after deleting corrupt config.json must recreate config.json")
        let recreatedCfg = try JSONDecoder().decode(Config.self, from: Data(contentsOf: cfgURL))
        try assertTrue(recreatedCfg.gesturesEnabled)
        try assertFalse(recreatedCfg.reverseMouseScroll)
    }

    // MARK: - 10. Real FlickdEngine: Rested 2 Fingers (>45ms MayBegin Flush -> Began -> Late 3rd Finger Cancel)

    private static func testRestedTwoFingersMayBeginFlushThenBeganPassesThroughAndCancels() throws {
        let dir = try makeTempDir("flickd-rested-2f")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var posted: [CGEvent] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { _ in },
            scrollEventPoster: { posted.append($0) }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        let loc1 = CGPoint(x: 300, y: 200)
        let loc2 = CGPoint(x: 330, y: 210)

        // 2 fingers rest on trackpad -> MayBegin held back
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.45, y: 0.50, timestamp: 5.00),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 5.00),
        ], timestamp: 5.00)
        let mayBeginEv = try makeScrollCGEvent(continuous: true, phase: .mayBegin, location: loc1)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: mayBeginEv))

        // >45ms passes while fingers rest -> real timer flushes MayBegin
        drainMainRunLoop(seconds: 0.08)
        try assertEqual(posted.count, 1)
        try assertEqual(ScrollPhase(rawCGPhase: posted[0].getIntegerValueField(.scrollWheelEventScrollPhase)), .mayBegin)
        posted.removeAll()

        // User begins sliding -> Began MUST pass through immediately (non-nil, no second 45ms holdback)
        let beganEv = try makeScrollCGEvent(continuous: true, phase: .began, location: loc2, delta2: 3)
        let beganRes = engine.handleScrollEvent(type: .scrollWheel, event: beganEv)
        try assertNotNil(beganRes, "Began after already-flushed MayBegin must pass through immediately without double holdback")

        // Late 3rd finger arrives -> MUST still emit synthetic kCGScrollPhaseCancelled at loc2
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.43, y: 0.50, timestamp: 5.09),
            makeMTTouch(fingerID: 2, x: 0.53, y: 0.50, timestamp: 5.09),
            makeMTTouch(fingerID: 3, x: 0.63, y: 0.50, timestamp: 5.09),
        ], timestamp: 5.09)
        drainMainRunLoop(seconds: 0.05)

        try assertEqual(posted.count, 1, "Late 3rd finger after flushed MayBegin + Began must emit kCGScrollPhaseCancelled")
        try assertEqual(ScrollPhase(rawCGPhase: posted[0].getIntegerValueField(.scrollWheelEventScrollPhase)), .cancelled)
        try assertEqual(posted[0].location, loc2)
        try assertEqual(posted[0].getIntegerValueField(.eventSourceUserData), flickdBypassTag)
    }

    // MARK: - 11. Real FlickdEngine Dual-Trackpad Isolation

    private static func testDualTrackpadIsolation() throws {
        let dir = try makeTempDir("flickd-dual-tp")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var fired: [CompiledShortcut] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { fired.append($0) },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        let deviceA = UnsafeMutableRawPointer(bitPattern: 0x1001)!
        let deviceB = UnsafeMutableRawPointer(bitPattern: 0x2002)!

        // Device B starts a 3-finger swipe
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.60, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 2, x: 0.65, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 3, x: 0.70, y: 0.50, timestamp: 1.00),
        ], timestamp: 1.00, device: deviceB)

        // Idle Device A emits 0-touch frames AND an accidental 1-finger graze -> MUST NOT reset Device B!
        sendTouches(to: engine, [], timestamp: 1.01, device: deviceA)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.20, y: 0.20, timestamp: 1.015),
        ], timestamp: 1.015, device: deviceA)
        sendTouches(to: engine, [], timestamp: 1.02, device: deviceA)

        // Continuous scroll in Chrome must still be suppressed because Device B still has 3 fingers down
        let leakEv = try makeScrollCGEvent(continuous: true, phase: .changed, delta2: 5)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: leakEv), "Idle second trackpad must not clear 3-finger scroll suppression")

        // Device B finishes 3-finger left swipe -> fires ⇧⌘]
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 1.03),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 1.03),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 1.03),
        ], timestamp: 1.03, device: deviceB)
        drainMainRunLoop(seconds: 0.04)
        try assertEqual(fired.map(\.keyCode), [30], "Device B 3-finger swipe must succeed despite Device A idle/graze frames")

        // Once Device B lifts all fingers, Device A can immediately perform its own 3-finger swipe
        sendTouches(to: engine, [], timestamp: 1.06, device: deviceB)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.50, timestamp: 1.10),
            makeMTTouch(fingerID: 2, x: 0.45, y: 0.50, timestamp: 1.10),
            makeMTTouch(fingerID: 3, x: 0.50, y: 0.50, timestamp: 1.10),
        ], timestamp: 1.10, device: deviceA)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 1.13),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 1.13),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 1.13),
        ], timestamp: 1.13, device: deviceA)
        drainMainRunLoop(seconds: 0.04)
        try assertEqual(fired.map(\.keyCode), [30, 33], "Device A must acquire gesture ownership cleanly after Device B lifts")
    }

    // MARK: - 12. Real FlickdEngine Lifting Skew, Post-Lift Cooldown, Momentum Suppression & 2F Recovery

    private static func testLiftingSkewCooldownMomentumSuppressionAndRecovery() throws {
        let dir = try makeTempDir("flickd-lift-skew")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var fired: [CompiledShortcut] = []
        var postedScroll: [CGEvent] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { fired.append($0) },
            scrollEventPoster: { postedScroll.append($0) }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        // 3-finger right swipe fires ⇧⌘[
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.30, y: 0.50, timestamp: 2.00),
            makeMTTouch(fingerID: 2, x: 0.35, y: 0.50, timestamp: 2.00),
            makeMTTouch(fingerID: 3, x: 0.40, y: 0.50, timestamp: 2.00),
        ], timestamp: 2.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.39, y: 0.50, timestamp: 2.03),
            makeMTTouch(fingerID: 2, x: 0.44, y: 0.50, timestamp: 2.03),
            makeMTTouch(fingerID: 3, x: 0.49, y: 0.50, timestamp: 2.03),
        ], timestamp: 2.03)
        drainMainRunLoop(seconds: 0.04)
        try assertEqual(fired.map(\.keyCode), [33])

        // Uneven lift: 1 finger lifts early leaving 2 fingers sliding -> trailing scroll MUST be dropped
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.41, y: 0.50, timestamp: 2.05),
            makeMTTouch(fingerID: 2, x: 0.46, y: 0.50, timestamp: 2.05),
        ], timestamp: 2.05)
        let trailingChanged = try makeScrollCGEvent(continuous: true, phase: .changed, delta2: 4)
        let trailingEnded = try makeScrollCGEvent(continuous: true, phase: .ended, delta2: 0)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: trailingChanged))
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: trailingEnded))

        // Full liftoff -> trailing inertial momentum MUST be dropped
        sendTouches(to: engine, [], timestamp: 2.07)
        let momBegin = try makeScrollCGEvent(continuous: true, phase: .none, momentum: .begin, delta2: 3)
        let momCont = try makeScrollCGEvent(continuous: true, phase: .none, momentum: .continue, delta2: 2)
        let momEnd = try makeScrollCGEvent(continuous: true, phase: .none, momentum: .end, delta2: 0)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: momBegin))
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: momCont))
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: momEnd))
        try assertEqual(postedScroll.count, 0)

        // Intentional fresh 2-finger scroll immediately afterwards enters holdback and flushes cleanly
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 10, x: 0.45, y: 0.50, timestamp: 2.12),
            makeMTTouch(fingerID: 11, x: 0.55, y: 0.50, timestamp: 2.12),
        ], timestamp: 2.12)
        let freshMayBegin = try makeScrollCGEvent(continuous: true, phase: .mayBegin)
        let freshBegan = try makeScrollCGEvent(continuous: true, phase: .began, delta2: -2)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: freshMayBegin))
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: freshBegan))
        drainMainRunLoop(seconds: 0.08)
        try assertEqual(
            postedScroll.map { ScrollPhase(rawCGPhase: $0.getIntegerValueField(.scrollWheelEventScrollPhase)) },
            [.mayBegin, .began],
            "Intentional 2-finger scroll after 3-finger swipe liftoff must recover cleanly"
        )
    }

    // MARK: - 13. Swipe Rejection Edge Cases, Zero-Trackpad Bypass & C Event Tap Trampoline

    private static func testSwipeRejectionsZeroTrackpadBypassAndTapCallback() throws {
        let dir = try makeTempDir("flickd-rejections")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        var fired: [CompiledShortcut] = []
        var postedScroll: [CGEvent] = []
        var trackpadPresent = true
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            shortcutPoster: { fired.append($0) },
            scrollEventPoster: { postedScroll.append($0) },
            hasTrackpadProvider: { trackpadPresent }
        )
        engine.loadConfig()
        engine.updateFrontmostApp("com.google.Chrome")

        // A. 4-finger Mission Control lockout blocks 3-finger swipe even if 1 finger lifts early
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.20, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 2, x: 0.30, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 3, x: 0.40, y: 0.50, timestamp: 1.00),
            makeMTTouch(fingerID: 4, x: 0.50, y: 0.50, timestamp: 1.00),
        ], timestamp: 1.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.35, y: 0.50, timestamp: 1.03),
            makeMTTouch(fingerID: 2, x: 0.45, y: 0.50, timestamp: 1.03),
            makeMTTouch(fingerID: 3, x: 0.55, y: 0.50, timestamp: 1.03),
        ], timestamp: 1.03)
        sendTouches(to: engine, [], timestamp: 1.06)

        // B. Diagonal 45-degree swipe rejected by axisDominance (1.6)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.40, timestamp: 2.00),
            makeMTTouch(fingerID: 2, x: 0.45, y: 0.40, timestamp: 2.00),
            makeMTTouch(fingerID: 3, x: 0.50, y: 0.40, timestamp: 2.00),
        ], timestamp: 2.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.48, y: 0.48, timestamp: 2.04),
            makeMTTouch(fingerID: 2, x: 0.53, y: 0.48, timestamp: 2.04),
            makeMTTouch(fingerID: 3, x: 0.58, y: 0.48, timestamp: 2.04),
        ], timestamp: 2.04)
        sendTouches(to: engine, [], timestamp: 2.06)

        // C. Incoherent pinch/spread (1 finger moves opposite direction) rejected
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.50, timestamp: 3.00),
            makeMTTouch(fingerID: 2, x: 0.50, y: 0.50, timestamp: 3.00),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 3.00),
        ], timestamp: 3.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.38, y: 0.50, timestamp: 3.04),
            makeMTTouch(fingerID: 2, x: 0.65, y: 0.50, timestamp: 3.04),
            makeMTTouch(fingerID: 3, x: 0.75, y: 0.50, timestamp: 3.04),
        ], timestamp: 3.04)
        sendTouches(to: engine, [], timestamp: 3.06)

        // D. Slow drift exceeding maxSwipeDuration (0.75s) rejected
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.40, y: 0.50, timestamp: 4.00),
            makeMTTouch(fingerID: 2, x: 0.45, y: 0.50, timestamp: 4.00),
            makeMTTouch(fingerID: 3, x: 0.50, y: 0.50, timestamp: 4.00),
        ], timestamp: 4.00)
        sendTouches(to: engine, [
            makeMTTouch(fingerID: 1, x: 0.50, y: 0.50, timestamp: 4.85),
            makeMTTouch(fingerID: 2, x: 0.55, y: 0.50, timestamp: 4.85),
            makeMTTouch(fingerID: 3, x: 0.60, y: 0.50, timestamp: 4.85),
        ], timestamp: 4.85)
        sendTouches(to: engine, [], timestamp: 4.90)

        drainMainRunLoop(seconds: 0.04)
        try assertEqual(fired.count, 0, "4F lockout, diagonal, pinch, and slow drift must emit zero shortcuts")

        // E. Zero connected trackpads (e.g. Mac Mini + Magic Mouse) bypasses 45ms holdback completely
        trackpadPresent = false
        let magicMouseBegan = try makeScrollCGEvent(continuous: true, phase: .began, delta1: 5)
        let mmRes = engine.handleScrollEvent(type: .scrollWheel, event: magicMouseBegan)
        try assertNotNil(mmRes, "Continuous scroll with zero connected trackpads must pass through with 0ms holdback")

        // E2. If trackpad disconnects mid-holdback (filterEnabled flips true -> false without a touch frame),
        //     buffered MayBegin + incoming Began must flush immediately in strict FIFO order with no stale timer flush.
        postedScroll.removeAll()
        trackpadPresent = true
        let midHoldMayBegin = try makeScrollCGEvent(continuous: true, phase: .mayBegin, delta1: 0)
        try assertNil(engine.handleScrollEvent(type: .scrollWheel, event: midHoldMayBegin), "MayBegin should enter holdback while trackpad is present")
        trackpadPresent = false
        let midHoldBegan = try makeScrollCGEvent(continuous: true, phase: .began, delta1: 3)
        let midHoldRes = engine.handleScrollEvent(type: .scrollWheel, event: midHoldBegan)
        try assertNil(midHoldRes, "Disabling filter mid-holdback must flush buffered + current events together in FIFO order")
        try assertEqual(
            postedScroll.map { ScrollPhase(rawCGPhase: $0.getIntegerValueField(.scrollWheelEventScrollPhase)) },
            [.mayBegin, .began],
            "Disabling filter mid-holdback must preserve strict FIFO MayBegin -> Began order"
        )
        drainMainRunLoop(seconds: 0.08)
        try assertEqual(postedScroll.count, 2, "Stale 45ms holdback timer must not emit duplicate events after mid-holdback disable")

        // F. Real C trampoline engineScrollTapCallback routes via Unmanaged userInfo to this non-shared engine
        let mouseEv = try makeScrollCGEvent(continuous: false, delta1: 2, fixed1: 2.0, point1: 20)
        let dummyProxy = OpaquePointer(bitPattern: 0x1)!
        let refCon = Unmanaged.passUnretained(engine).toOpaque()
        let tapRes = engineScrollTapCallback(dummyProxy, .scrollWheel, mouseEv, refCon)
        try assertNotNil(tapRes)
        try assertEqual(mouseEv.getIntegerValueField(.scrollWheelEventDeltaAxis1), -2, "engineScrollTapCallback must route to userInfo engine")

        let disabledRes = engineScrollTapCallback(dummyProxy, .tapDisabledByTimeout, mouseEv, refCon)
        try assertNotNil(disabledRes, "tapDisabledByTimeout must pass event through cleanly")
    }

    // MARK: - 14. Real StatusBarController + FlickdEngine Launch at Login Error & Approval UX

    private static func testLaunchAtLoginErrorCallbackAndRequiresApproval() throws {
        ensureHeadlessApp()
        let dir = try makeTempDir("flickd-login-err")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("flickd.log")
        let logger = Logger(logFilePath: logURL.path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)

        final class FailingLoginItem: LoginItemControlling {
            var status: LoginItemStatus = .notRegistered
            var errorToThrow: Error?
            var nextStatus: LoginItemStatus = .enabled
            var openSettingsCount = 0

            @discardableResult
            func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
                if let err = errorToThrow {
                    throw err
                }
                status = enabled ? nextStatus : .notRegistered
                return status
            }

            func openLoginItemsSettings() {
                openSettingsCount += 1
            }
        }

        let loginItem = FailingLoginItem()
        loginItem.errorToThrow = NSError(
            domain: "SMAppServiceErrorDomain",
            code: 22,
            userInfo: [NSLocalizedDescriptionKey: "Invalid code signature"]
        )
        let ax = StubAccessibility(trusted: true)
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: loginItem,
            accessibility: ax,
            shortcutPoster: { _ in },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()

        var reportedErrors: [(Bool, NSError)] = []
        let controller = StatusBarController(
            engine: engine,
            loginItem: loginItem,
            accessibility: ax,
            workspace: StubWorkspace(),
            localizer: Localizer(language: .en),
            logger: logger,
            showImmediately: false,
            onLoginItemError: { target, err in
                reportedErrors.append((target, err as NSError))
            },
            onQuit: {}
        )

        // Clicking Launch at Login when SMAppService throws -> logs NSError AND invokes error UI callback
        try performMenuItem(.launchAtLogin, on: controller)
        try assertEqual(reportedErrors.count, 1, "Unexpected SMAppService error must surface to UI error handler")
        try assertTrue(reportedErrors[0].0)
        try assertEqual(reportedErrors[0].1.domain, "SMAppServiceErrorDomain")
        try assertEqual(reportedErrors[0].1.code, 22)
        let logText = try String(contentsOf: logURL, encoding: .utf8)
        try assertTrue(logText.contains("SMAppServiceErrorDomain (22)"), "NSError domain and code must be logged")

        // When SMAppService transitions to .requiresApproval -> opens Login Items settings & updates menu title
        loginItem.errorToThrow = nil
        loginItem.nextStatus = .requiresApproval
        try performMenuItem(.launchAtLogin, on: controller)
        try assertEqual(loginItem.openSettingsCount, 1)
        let loginRow = try menuItem(.launchAtLogin, in: controller.menu).item
        try assertEqual(loginRow.title, Localizer.englishStrings["menu.launch_at_login.approval"])
    }

    // MARK: - 15. Live Engine with Failed/Nil MultitouchBridge Must Not Hold Back Continuous Scrolls

    private static func testLiveEngineWithNilMultitouchBridgeBypassesHoldback() throws {
        ensureHeadlessApp()
        let dir = try makeTempDir("flickd-nil-mtbridge")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config.json")
        let logURL = dir.appendingPathComponent("flickd.log")
        let logger = Logger(logFilePath: logURL.path)
        let store = ConfigStore(filePath: cfgURL.path, logger: logger)
        let loginItem = CountingLoginItem(status: .notRegistered)
        let ax = StubAccessibility(trusted: false)

        var postedScroll: [CGEvent] = []
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: loginItem,
            accessibility: ax,
            shortcutPoster: { _ in },
            scrollEventPoster: { postedScroll.append($0) }
        )
        // Simulate MultitouchBridge failing to initialize on a live engine (mtBridge == nil while isRunning == true).
        engine.multitouchBridgeFactory = { _ in nil }

        engine.start(promptAccessibility: false, loginItem: loginItem, accessibility: ax)
        defer { engine.shutdown() }

        try assertTrue(engine.currentStatus.isRunning)
        try assertEqual(engine.currentStatus.connectedTrackpadCount, 0)
        engine.updateFrontmostApp("com.google.Chrome")

        // Continuous scrolls must pass through immediately (0ms holdback) because there is no touch source.
        for phase in [ScrollPhase.mayBegin, .began, .changed, .ended] {
            let ev = try makeScrollCGEvent(continuous: true, phase: phase, delta1: 4)
            let result = engine.handleScrollEvent(type: .scrollWheel, event: ev)
            try assertNotNil(
                result,
                "Live engine with mtBridge == nil must pass continuous \(phase) scroll straight through without 45ms holdback"
            )
        }
        try assertEqual(postedScroll.count, 0, "No synthetic flush should occur when holdback is bypassed")

        // After shutdown (isRunning == false, mtBridge == nil), direct test-driven holdback still activates.
        engine.shutdown()
        try assertFalse(engine.currentStatus.isRunning)
        engine.updateFrontmostApp("com.google.Chrome")
        let preStartMayBegin = try makeScrollCGEvent(continuous: true, phase: .mayBegin, delta1: 2)
        try assertNil(
            engine.handleScrollEvent(type: .scrollWheel, event: preStartMayBegin),
            "Non-running engine with nil bridge should retain pre-start holdback fallback for direct test driving"
        )
        engine.resetSwipeState()
    }
}
