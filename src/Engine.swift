import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

public final class FlickdEngine: FlickdEngineControlling {
    public static let shared = FlickdEngine()

    private var lock = os_unfair_lock()
    private var configStore: ConfigStore
    private let logger: Logger
    private var loginItem: LoginItemControlling?
    private var accessibility: AccessibilityControlling?

    private var currentConfig: Config = .defaultConfig
    private var runtimeConfig: RuntimeConfig = compileConfig(.defaultConfig)
    private var frontmostBundleID: String = ""
    private var activeAppGestures: CompiledAppGestures? = nil

    // Single source of truth in GestureFilter.swift (zero heap allocations in touch callback)
    private var swipeState = SwipeRecognizerState()
    private var scrollFilter = ScrollGestureFilterState()

    // Main-thread-only holdback queue & timers
    private var holdbackBuffer: [CGEvent] = []
    private var holdbackWorkItem: DispatchWorkItem?

    private var scrollTap: CFMachPort?
    private var scrollTapSource: CFRunLoopSource?
    private var mtBridge: MultitouchBridge?
    private var tapActive = false
    private var loggedMissingAX = false
    private var isRunning = false
    private var healthTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var signalSources: [DispatchSourceSignal] = []

    private var _currentStatus: EngineStatusSnapshot = EngineStatusSnapshot(
        isRunning: false,
        accessibilityTrusted: false,
        connectedTrackpadCount: 0,
        gesturesEnabled: Config.defaultConfig.gesturesEnabled,
        reverseMouseScroll: Config.defaultConfig.reverseMouseScroll,
        loginItemStatus: .notFound
    )
    private var statusNotificationGeneration: UInt64 = 0

    public var currentStatus: EngineStatusSnapshot {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return _currentStatus
    }

    public var onStatusChanged: ((EngineStatusSnapshot) -> Void)?

    public var configFilePath: String {
        configStore.filePath
    }

    public var logFilePath: String {
        logger.logFilePath
    }

    public init(
        configStore: ConfigStore = ConfigStore(filePath: configPath),
        logger: Logger = .shared,
        loginItem: LoginItemControlling? = nil,
        accessibility: AccessibilityControlling? = nil
    ) {
        self.configStore = configStore
        self.logger = logger
        self.loginItem = loginItem
        self.accessibility = accessibility
    }

    @inline(__always)
    private func monotonicSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000.0
    }

    // MARK: - Configuration & Controls

    public func loadConfig() {
        let cfg = configStore.load()
        let compiled = compileConfig(cfg)

        os_unfair_lock_lock(&lock)
        currentConfig = cfg
        runtimeConfig = compiled
        activeAppGestures = compiled.apps[frontmostBundleID]
        swipeState.reset()
        let shouldDiscard = scrollFilter.reset()
        os_unfair_lock_unlock(&lock)

        if shouldDiscard {
            scheduleDiscardHoldbackOnMain()
        }

        logger.info("Loaded config: gesturesEnabled=\(compiled.gesturesEnabled), reverseMouseScroll=\(compiled.reverseMouseScroll), apps=\(Array(compiled.apps.keys).sorted().joined(separator: ",")), threshold=\(compiled.swipeThreshold)")
        refreshStatus()
    }

    public func reloadConfig() {
        loadConfig()
    }

    public func setGesturesEnabled(_ enabled: Bool) {
        os_unfair_lock_lock(&lock)
        currentConfig.gesturesEnabled = enabled
        runtimeConfig = compileConfig(currentConfig)
        activeAppGestures = runtimeConfig.apps[frontmostBundleID]
        var shouldDiscard = false
        if !runtimeConfig.gesturesEnabled {
            swipeState.reset()
            shouldDiscard = scrollFilter.reset()
        }
        let cfgToSave = currentConfig
        os_unfair_lock_unlock(&lock)

        if shouldDiscard {
            scheduleDiscardHoldbackOnMain()
        }
        _ = configStore.save(cfgToSave)
        logger.info("Set gesturesEnabled=\(enabled)")
        refreshStatus()
    }

    public func setReverseMouseScroll(_ enabled: Bool) {
        os_unfair_lock_lock(&lock)
        currentConfig.reverseMouseScroll = enabled
        runtimeConfig = compileConfig(currentConfig)
        let cfgToSave = currentConfig
        os_unfair_lock_unlock(&lock)

        _ = configStore.save(cfgToSave)
        logger.info("Set reverseMouseScroll=\(enabled)")
        refreshStatus()
    }

    public func refreshStatus() {
        let trusted = accessibility?.isTrusted() ?? AXIsProcessTrusted()
        let trackpadCount = mtBridge?.connectedDeviceCount ?? 0
        let loginStatus = loginItem?.status ?? .notFound

        os_unfair_lock_lock(&lock)
        let snapshot = EngineStatusSnapshot(
            isRunning: isRunning,
            accessibilityTrusted: trusted,
            connectedTrackpadCount: trackpadCount,
            gesturesEnabled: currentConfig.gesturesEnabled,
            reverseMouseScroll: currentConfig.reverseMouseScroll,
            loginItemStatus: loginStatus
        )
        let changed = (snapshot != _currentStatus)
        var generation: UInt64 = statusNotificationGeneration
        if changed {
            _currentStatus = snapshot
            statusNotificationGeneration &+= 1
            generation = statusNotificationGeneration
        }
        os_unfair_lock_unlock(&lock)

        if changed {
            if Thread.isMainThread {
                onStatusChanged?(snapshot)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    os_unfair_lock_lock(&self.lock)
                    let isLatest = (generation == self.statusNotificationGeneration)
                    let latestSnapshot = self._currentStatus
                    os_unfair_lock_unlock(&self.lock)
                    guard isLatest else { return }
                    self.onStatusChanged?(latestSnapshot)
                }
            }
        }
    }

    // MARK: - App Tracking & State Reset

    public func updateFrontmostApp(_ bundleID: String?) {
        let bid = bundleID ?? ""
        os_unfair_lock_lock(&lock)
        frontmostBundleID = bid
        activeAppGestures = runtimeConfig.apps[bid]
        swipeState.reset()
        let shouldDiscard = scrollFilter.reset()
        let isActive = (activeAppGestures != nil)
        os_unfair_lock_unlock(&lock)

        if shouldDiscard {
            scheduleDiscardHoldbackOnMain()
        }
        logger.debug("Frontmost app: \(bid) (active=\(isActive))")
    }

    public func syncFrontmostAppIfNeeded() {
        let current = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        os_unfair_lock_lock(&lock)
        let drifted = (frontmostBundleID != current)
        var shouldDiscard = false
        if drifted {
            frontmostBundleID = current
            activeAppGestures = runtimeConfig.apps[current]
            swipeState.reset()
            shouldDiscard = scrollFilter.reset()
        }
        let isActive = (activeAppGestures != nil)
        os_unfair_lock_unlock(&lock)

        if shouldDiscard {
            scheduleDiscardHoldbackOnMain()
        }
        if drifted {
            logger.debug("Synced drifted frontmost app: \(current) (active=\(isActive))")
        }
    }

    public func resetSwipeState() {
        os_unfair_lock_lock(&lock)
        swipeState.reset()
        let shouldDiscard = scrollFilter.reset()
        os_unfair_lock_unlock(&lock)

        if shouldDiscard {
            scheduleDiscardHoldbackOnMain()
        }
    }

    // MARK: - Multitouch Hot Path (Zero Heap Allocation)

    func handleTouchFrame(touches: UnsafeMutablePointer<MTTouch>?, count: Int32, timestamp: Double) {
        var active = ActiveTouchBuffer()
        if let ptr = touches, count > 0 {
            let makeTouch = Int32(MTTouchStateMakeTouch.rawValue)
            let touching = Int32(MTTouchStateTouching.rawValue)
            for i in 0..<Int(count) {
                let t = ptr[i]
                if t.state == makeTouch || t.state == touching {
                    active.append(FingerAnchor(
                        fingerID: t.fingerID,
                        x: t.normalizedVector.position.x,
                        y: t.normalizedVector.position.y
                    ))
                }
            }
        }

        let now = monotonicSeconds()

        os_unfair_lock_lock(&lock)
        let cfg = runtimeConfig
        let appGestures = activeAppGestures
        let filterEnabled = cfg.gesturesEnabled
            && cfg.suppressScrollDuringSwipe
            && cfg.swipeFingers >= 3
            && appGestures != nil

        let filterEffect = scrollFilter.updateTouchCount(
            active.count,
            timestamp: now,
            filterEnabled: filterEnabled,
            targetFingers: cfg.swipeFingers,
            postSwipeCooldown: cfg.postSwipeCooldown
        )

        var detection: SwipeDetection? = nil
        if cfg.gesturesEnabled, appGestures != nil {
            detection = swipeState.processFrame(
                active: active,
                timestamp: timestamp,
                targetFingers: cfg.swipeFingers,
                threshold: cfg.swipeThreshold,
                dominance: cfg.axisDominance,
                maxDuration: cfg.maxSwipeDuration
            )
        } else if swipeState.tracking || swipeState.triggered || swipeState.lockedOut {
            swipeState.reset()
        }

        let shortcut = detection.flatMap { appGestures?.shortcut(for: $0.direction) }
        let appBid = frontmostBundleID
        os_unfair_lock_unlock(&lock)

        if filterEffect.discardHoldback || filterEffect.emitCancelledAt != nil {
            let shouldDiscard = filterEffect.discardHoldback
            let cancelLoc = filterEffect.emitCancelledAt
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if shouldDiscard {
                    self.discardHoldbackIfInactiveOnMain()
                }
                if let loc = cancelLoc {
                    self.postCancelledScrollEvent(at: loc)
                }
            }
        }

        if let det = detection, let sc = shortcut {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.postShortcut(sc)
                self.logger.debug("Swipe \(det.direction.rawValue) in \(appBid) -> \(sc.label) (dx=\(String(format: "%.3f", det.avgDx)), dy=\(String(format: "%.3f", det.avgDy)))")
            }
        }
    }

    // MARK: - Synthetic Event Emission & Holdback Buffer (Main Thread Only)

    private func postShortcut(_ sc: CompiledShortcut) {
        let src = CGEventSource(stateID: .hidSystemState)
        guard
            let down = CGEvent(keyboardEventSource: src, virtualKey: sc.keyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: src, virtualKey: sc.keyCode, keyDown: false)
        else { return }
        down.flags = sc.flags
        up.flags = sc.flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func postCancelledScrollEvent(at location: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let ev = CGEvent(
            scrollWheelEvent2Source: src,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: 0,
            wheel3: 0
        ) else { return }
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
        ev.setIntegerValueField(.eventSourceUserData, value: flickdBypassTag)
        ev.post(tap: .cgSessionEventTap)
        logger.debug("Emitted synthetic kCGScrollPhaseCancelled at (\(Int(location.x)), \(Int(location.y)))")
    }

    private func scheduleDiscardHoldbackOnMain() {
        if Thread.isMainThread {
            discardHoldbackIfInactiveOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.discardHoldbackIfInactiveOnMain()
            }
        }
    }

    private func discardHoldbackIfInactiveOnMain() {
        os_unfair_lock_lock(&lock)
        let stillHolding = scrollFilter.isHoldingBack
        os_unfair_lock_unlock(&lock)

        guard !stillHolding else { return }
        holdbackWorkItem?.cancel()
        holdbackWorkItem = nil
        if !holdbackBuffer.isEmpty {
            logger.debug("Discarded \(holdbackBuffer.count) held-back scroll event(s)")
            holdbackBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func flushHoldback(expectedCycleID: UInt64) {
        let lastLocation = holdbackBuffer.last?.location

        os_unfair_lock_lock(&lock)
        let shouldFlush = scrollFilter.completeHoldbackFlush(
            expectedCycleID: expectedCycleID,
            lastLocation: lastLocation
        )
        os_unfair_lock_unlock(&lock)

        guard shouldFlush else { return }

        holdbackWorkItem = nil
        let events = holdbackBuffer
        holdbackBuffer.removeAll(keepingCapacity: true)
        for ev in events {
            ev.setIntegerValueField(.eventSourceUserData, value: flickdBypassTag)
            ev.post(tap: .cgSessionEventTap)
        }
    }

    private func flushHoldbackImmediatelyOnMain() {
        holdbackWorkItem?.cancel()
        holdbackWorkItem = nil
        let events = holdbackBuffer
        holdbackBuffer.removeAll(keepingCapacity: true)
        for ev in events {
            ev.setIntegerValueField(.eventSourceUserData, value: flickdBypassTag)
            ev.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - CGEventTap Scroll Handler (Main RunLoop)

    func handleScrollEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = scrollTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                logger.info("Re-enabled scroll CGEventTap after \(type == .tapDisabledByTimeout ? "timeout" : "user input")")
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        let userData = event.getIntegerValueField(.eventSourceUserData)
        if userData == flickdBypassTag {
            return Unmanaged.passUnretained(event)
        }

        // Continuous trackpad / Magic Mouse events -> coordinated R6 gesture filter
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
            let input = ScrollEventInput(
                isContinuous: true,
                scrollPhase: ScrollPhase(rawCGPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                momentumPhase: MomentumPhase(rawCGMomentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase)),
                location: event.location,
                userData: userData,
                timestamp: monotonicSeconds()
            )

            os_unfair_lock_lock(&lock)
            let cfg = runtimeConfig
            let filterEnabled = cfg.gesturesEnabled
                && cfg.suppressScrollDuringSwipe
                && cfg.swipeFingers >= 3
                && activeAppGestures != nil
            let skewWindow = cfg.landingSkewWindow
            let decision = scrollFilter.processScrollEvent(
                input,
                filterEnabled: filterEnabled,
                landingSkewWindow: skewWindow
            )
            os_unfair_lock_unlock(&lock)

            switch decision {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .drop:
                return nil
            case .holdBack(let cycleID, _, let startedHoldback):
                if startedHoldback {
                    holdbackWorkItem?.cancel()
                    holdbackWorkItem = nil
                    holdbackBuffer.removeAll(keepingCapacity: true)
                }
                if let copy = event.copy() {
                    holdbackBuffer.append(copy)
                }
                if startedHoldback {
                    let work = DispatchWorkItem { [weak self] in
                        self?.flushHoldback(expectedCycleID: cycleID)
                    }
                    holdbackWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + skewWindow, execute: work)
                }
                return nil
            case .flushAndPassThrough:
                flushHoldbackImmediatelyOnMain()
                return Unmanaged.passUnretained(event)
            }
        }

        // Discrete scroll wheels (isContinuous == 0 -> external mouse)
        os_unfair_lock_lock(&lock)
        let revV = runtimeConfig.reverseMouseScroll
        let revH = runtimeConfig.reverseMouseHorizontalScroll
        os_unfair_lock_unlock(&lock)

        if revV {
            // Read all 3 fields BEFORE writing (setting DeltaAxis1 mutates fixed/point fields internally)
            let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let f1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            if d1 != 0 || f1 != 0 || p1 != 0 {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -d1)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -f1)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -p1)
                logger.debug("Reversed mouse vertical scroll: d1=\(d1)->\(-d1)")
            }
        }

        if revH {
            let d2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            let f2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let p2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
            if d2 != 0 || f2 != 0 || p2 != 0 {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -d2)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -f2)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -p2)
            }
        }

        return Unmanaged.passUnretained(event)
    }

    // MARK: - Event Tap Lifecycle

    public func ensureScrollTap() {
        if let tap = scrollTap {
            if !CFMachPortIsValid(tap) {
                logger.info("Scroll CGEventTap mach port invalidated; recreating...")
                if let src = scrollTapSource {
                    CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
                }
                scrollTap = nil
                scrollTapSource = nil
                tapActive = false
            } else {
                if !CGEvent.tapIsEnabled(tap: tap) {
                    CGEvent.tapEnable(tap: tap, enable: true)
                    logger.info("Re-enabled disabled scroll CGEventTap")
                }
                return
            }
        }

        let trusted = accessibility?.isTrusted() ?? AXIsProcessTrusted()
        guard trusted else {
            if !loggedMissingAX {
                loggedMissingAX = true
                logger.info("Waiting for Accessibility permission (System Settings -> Privacy & Security -> Accessibility -> Flickd)...")
            }
            return
        }

        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: engineScrollTapCallback,
            userInfo: nil
        ) else {
            logger.error("Failed to create CGEventTap even though AXIsProcessTrusted() == true")
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.scrollTap = tap
        self.scrollTapSource = source
        self.tapActive = true
        self.loggedMissingAX = false
        logger.info("Accessibility granted! Scroll CGEventTap enabled & active.")
        refreshStatus()
    }

    // MARK: - Engine Start & Shutdown

    public func start(
        promptAccessibility: Bool = false,
        configPath overrideConfigPath: String? = nil,
        loginItem: LoginItemControlling? = nil,
        accessibility: AccessibilityControlling? = nil
    ) {
        if let overrideConfigPath = overrideConfigPath {
            if overrideConfigPath != configStore.filePath {
                configStore = ConfigStore(filePath: overrideConfigPath)
            }
        } else if self === FlickdEngine.shared && configPath != configStore.filePath {
            configStore = ConfigStore(filePath: configPath)
        }
        if let loginItem = loginItem {
            self.loginItem = loginItem
        }
        if let accessibility = accessibility {
            self.accessibility = accessibility
        }

        if promptAccessibility {
            if let ax = self.accessibility {
                _ = ax.promptIfUntrusted()
            } else {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
            }
        }

        os_unfair_lock_lock(&lock)
        isRunning = true
        os_unfair_lock_unlock(&lock)

        loadConfig()
        updateFrontmostApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)

        let wsNC = NSWorkspace.shared.notificationCenter

        // Track frontmost app with zero polling
        workspaceObservers.append(
            wsNC.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.updateFrontmostApp(app?.bundleIdentifier)
            }
        )

        // Refresh frontmost app and clear mid-gesture state on Space switch
        workspaceObservers.append(
            wsNC.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.resetSwipeState()
                self?.syncFrontmostAppIfNeeded()
            }
        )

        // Re-attach trackpads & re-verify event tap after system sleep/wake
        workspaceObservers.append(
            wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.logger.info("System woke from sleep; re-attaching trackpad & verifying scroll tap")
                self.resetSwipeState()
                self.syncFrontmostAppIfNeeded()
                self.mtBridge?.attachAll(callback: engineTouchFrameCallback, reason: "system wake")
                self.ensureScrollTap()
                self.refreshStatus()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.mtBridge?.checkHealth(callback: engineTouchFrameCallback, reasonPrefix: "post-wake")
                    self?.refreshStatus()
                }
            }
        )

        // Verify trackpad & frontmost app after display sleep/wake (SPI trackpad can re-enumerate without full system sleep)
        workspaceObservers.append(
            wsNC.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.logger.debug("Screens woke; verifying trackpad, frontmost app & scroll tap")
                self.resetSwipeState()
                self.syncFrontmostAppIfNeeded()
                self.mtBridge?.checkHealth(callback: engineTouchFrameCallback, reasonPrefix: "screen wake")
                self.ensureScrollTap()
                self.refreshStatus()
            }
        )

        // Re-attach trackpads after lock screen / Fast User Switch back to this session
        workspaceObservers.append(
            wsNC.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.logger.info("GUI session became active; re-attaching trackpad & verifying scroll tap")
                self.resetSwipeState()
                self.syncFrontmostAppIfNeeded()
                self.mtBridge?.attachAll(callback: engineTouchFrameCallback, reason: "session became active")
                self.ensureScrollTap()
                self.refreshStatus()
            }
        )

        // Attach multitouch trackpad bridge & monitor IOKit device hotplug/re-enumeration
        let bridge = MultitouchBridge()
        bridge?.onBeforeReattach = { [weak self] in
            self?.resetSwipeState()
        }
        bridge?.onDevicesChanged = { [weak self] _ in
            self?.refreshStatus()
        }
        mtBridge = bridge
        mtBridge?.startDeviceMonitoring(callback: engineTouchFrameCallback)
        mtBridge?.attachAll(callback: engineTouchFrameCallback, reason: "startup")

        // Start scroll wheel CGEventTap and run lightweight periodic health check (tap + trackpad + frontmost app)
        ensureScrollTap()
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.ensureScrollTap()
            self.syncFrontmostAppIfNeeded()
            self.mtBridge?.checkHealth(callback: engineTouchFrameCallback)
            self.refreshStatus()
        }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer

        // SIGHUP reloads config without restart
        signal(SIGHUP, SIG_IGN)
        let hupSource = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
        hupSource.setEventHandler { [weak self] in
            self?.logger.info("Received SIGHUP; reloading config")
            self?.reloadConfig()
        }
        hupSource.resume()
        signalSources.append(hupSource)

        refreshStatus()
        logger.info("flickd started (PID \(ProcessInfo.processInfo.processIdentifier))")
    }

    public func shutdown() {
        healthTimer?.invalidate()
        healthTimer = nil

        let wsNC = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsNC.removeObserver(obs)
        }
        workspaceObservers.removeAll()

        for src in signalSources {
            src.cancel()
        }
        signalSources.removeAll()

        holdbackWorkItem?.cancel()
        holdbackWorkItem = nil
        holdbackBuffer.removeAll()

        mtBridge?.stopDeviceMonitoring()
        mtBridge?.detachAll(callback: engineTouchFrameCallback)
        mtBridge = nil

        if let tap = scrollTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let src = scrollTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        scrollTap = nil
        scrollTapSource = nil
        tapActive = false

        os_unfair_lock_lock(&lock)
        isRunning = false
        swipeState.reset()
        _ = scrollFilter.reset()
        os_unfair_lock_unlock(&lock)

        refreshStatus()
        logger.info("flickd shut down cleanly")
    }
}

// MARK: - C Callbacks

let engineTouchFrameCallback: MTContactCallbackFunction = { _, touches, count, timestamp, _ in
    FlickdEngine.shared.handleTouchFrame(touches: touches, count: count, timestamp: timestamp)
    return 0
}

let engineScrollTapCallback: CGEventTapCallBack = { proxy, type, event, _ in
    return FlickdEngine.shared.handleScrollEvent(proxy: proxy, type: type, event: event)
}
