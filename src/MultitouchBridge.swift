import Foundation
import IOKit
import os

final class MultitouchBridge {
    typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    typealias RegisterCbFn = @convention(c) (MTDeviceRef, MTContactCallbackFunction) -> Void
    typealias UnregisterCbFn = @convention(c) (MTDeviceRef, MTContactCallbackFunction) -> Void
    typealias StartFn = @convention(c) (MTDeviceRef, Int32) -> Void
    typealias StopFn = @convention(c) (MTDeviceRef) -> Void
    typealias IsBuiltInFn = @convention(c) (MTDeviceRef) -> Bool
    typealias IsRunningFn = @convention(c) (MTDeviceRef) -> Bool
    typealias GetServiceFn = @convention(c) (MTDeviceRef) -> io_service_t
    typealias GetSensorDimsFn = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private struct AttachedDevice {
        let device: MTDeviceRef
        let serviceID: UInt64
        let callback: MTContactCallbackFunction
    }

    private let logger: Logger
    private let handle: UnsafeMutableRawPointer
    private let createList: CreateListFn
    private let registerCb: RegisterCbFn
    private let unregisterCb: UnregisterCbFn?
    private let startDev: StartFn
    private let stopDev: StopFn
    private let isBuiltIn: IsBuiltInFn?
    private let isRunning: IsRunningFn?
    private let getService: GetServiceFn?
    private let getSensorDims: GetSensorDimsFn?

    private var activeDevices: [AttachedDevice] = []
    private var knownIOKitServiceIDs: Set<UInt64> = []
    private var pendingDiscoveryRetries = 0
    private var registeredCallback: MTContactCallbackFunction?

    private var countLock = os_unfair_lock()
    private var _connectedDeviceCount: Int = 0

    var connectedDeviceCount: Int {
        os_unfair_lock_lock(&countLock)
        defer { os_unfair_lock_unlock(&countLock) }
        return _connectedDeviceCount
    }

    var onBeforeReattach: (() -> Void)?
    var onDevicesChanged: ((Int) -> Void)?

    // IOKit hotplug / re-enumeration monitoring (event-driven, zero polling)
    private var notifyPort: IONotificationPortRef?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private var pendingReattachWork: DispatchWorkItem?

    init?(logger: Logger = .shared) {
        precondition(MemoryLayout<MTTouch>.stride == 96, "MTTouch stride mismatch: expected 96, got \(MemoryLayout<MTTouch>.stride)")
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let h = dlopen(path, RTLD_LAZY) else {
            logger.error("Failed to dlopen MultitouchSupport.framework")
            return nil
        }
        guard
            let pCreate = dlsym(h, "MTDeviceCreateList"),
            let pReg = dlsym(h, "MTRegisterContactFrameCallback"),
            let pStart = dlsym(h, "MTDeviceStart"),
            let pStop = dlsym(h, "MTDeviceStop")
        else {
            dlclose(h)
            logger.error("Missing required MultitouchSupport symbols")
            return nil
        }
        self.logger = logger
        self.handle = h
        self.createList = unsafeBitCast(pCreate, to: CreateListFn.self)
        self.registerCb = unsafeBitCast(pReg, to: RegisterCbFn.self)
        self.unregisterCb = dlsym(h, "MTUnregisterContactFrameCallback").map { unsafeBitCast($0, to: UnregisterCbFn.self) }
        self.startDev = unsafeBitCast(pStart, to: StartFn.self)
        self.stopDev = unsafeBitCast(pStop, to: StopFn.self)
        self.isBuiltIn = dlsym(h, "MTDeviceIsBuiltIn").map { unsafeBitCast($0, to: IsBuiltInFn.self) }
        self.isRunning = dlsym(h, "MTDeviceIsRunning").map { unsafeBitCast($0, to: IsRunningFn.self) }
        self.getService = dlsym(h, "MTDeviceGetService").map { unsafeBitCast($0, to: GetServiceFn.self) }
        self.getSensorDims = dlsym(h, "MTDeviceGetSensorSurfaceDimensions").map { unsafeBitCast($0, to: GetSensorDimsFn.self) }
    }

    deinit {
        onBeforeReattach = nil
        onDevicesChanged = nil
        stopDeviceMonitoring()
        detachDevices(notifyCount: false)
        dlclose(handle)
    }

    private func updateConnectedCount(_ count: Int) {
        os_unfair_lock_lock(&countLock)
        let changed = (_connectedDeviceCount != count)
        _connectedDeviceCount = count
        os_unfair_lock_unlock(&countLock)
        if changed {
            onDevicesChanged?(count)
        }
    }

    private func isTrackpad(_ dev: MTDeviceRef) -> Bool {
        if let builtInFn = isBuiltIn, builtInFn(dev) {
            return true
        }
        // Distinguish external Magic Trackpad (~160mm wide) from Magic Mouse (~51mm wide)
        if let dimsFn = getSensorDims {
            var w: Int32 = 0
            var h: Int32 = 0
            if dimsFn(dev, &w, &h) == 0 && w > 0 {
                // Dimensions are in hundredths of mm (e.g., ~16000 for trackpad, ~5100 for Magic Mouse)
                let widthMM = w > 1000 ? w / 100 : w
                logger.debug("External multitouch device dims: \(w)x\(h) (widthMM≈\(widthMM))")
                return widthMM >= 80
            }
        }
        return true
    }

    private func getDeviceServiceID(_ dev: MTDeviceRef) -> UInt64 {
        guard let getSvc = getService else { return 0 }
        let svc = getSvc(dev)
        guard svc != 0 else { return 0 }
        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(svc, &entryID) == KERN_SUCCESS else { return 0 }
        return entryID
    }

    private func queryIOKitServiceIDs() -> Set<UInt64> {
        var ids: Set<UInt64> = []
        var iter: io_iterator_t = 0
        guard let matching = IOServiceMatching("AppleMultitouchDevice") else { return ids }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else {
            return ids
        }
        defer { IOObjectRelease(iter) }
        while true {
            let obj = IOIteratorNext(iter)
            if obj == 0 { break }
            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(obj, &entryID) == KERN_SUCCESS {
                ids.insert(entryID)
            }
            IOObjectRelease(obj)
        }
        return ids
    }

    private func formatServiceIDs(_ ids: some Collection<UInt64>) -> String {
        if ids.isEmpty { return "none" }
        return ids.sorted().map { "0x" + String($0, radix: 16) }.joined(separator: ",")
    }

    func startDeviceMonitoring(callback: MTContactCallbackFunction) {
        registeredCallback = callback
        guard notifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            logger.error("Failed to create IOKit notification port for AppleMultitouchDevice")
            return
        }
        let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.notifyPort = port

        let refCon = Unmanaged.passUnretained(self).toOpaque()

        if let matchDict = IOServiceMatching("AppleMultitouchDevice") {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOMatchedNotification,
                matchDict,
                mtDeviceMatchedCallback,
                refCon,
                &matchedIterator
            )
            if kr == KERN_SUCCESS {
                _ = drainIterator(matchedIterator)
            } else {
                logger.error("IOServiceAddMatchingNotification(matched) failed: \(kr)")
            }
        }

        if let termDict = IOServiceMatching("AppleMultitouchDevice") {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                termDict,
                mtDeviceTerminatedCallback,
                refCon,
                &terminatedIterator
            )
            if kr == KERN_SUCCESS {
                _ = drainIterator(terminatedIterator)
            } else {
                logger.error("IOServiceAddMatchingNotification(terminated) failed: \(kr)")
            }
        }
    }

    func stopDeviceMonitoring() {
        pendingReattachWork?.cancel()
        pendingReattachWork = nil
        if matchedIterator != 0 {
            IOObjectRelease(matchedIterator)
            matchedIterator = 0
        }
        if terminatedIterator != 0 {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = 0
        }
        if let port = notifyPort {
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
    }

    @discardableResult
    private func drainIterator(_ iter: io_iterator_t) -> Int {
        var count = 0
        while true {
            let obj = IOIteratorNext(iter)
            if obj == 0 { break }
            IOObjectRelease(obj)
            count += 1
        }
        return count
    }

    fileprivate func handleIOKitNotification(iterator: io_iterator_t, event: String) {
        let count = drainIterator(iterator)
        guard count > 0 else { return }
        logger.info("IOKit AppleMultitouchDevice \(event) (\(count)); scheduling re-attach")
        scheduleReattach(delay: 0.35, reason: "IOKit \(event)")
    }

    func scheduleReattach(delay: Double, reason: String) {
        pendingReattachWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let cb = self.registeredCallback else { return }
            self.onBeforeReattach?()
            self.attachAll(callback: cb, reason: reason)
        }
        pendingReattachWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func attachAll(callback: MTContactCallbackFunction, reason: String = "startup") {
        pendingReattachWork?.cancel()
        pendingReattachWork = nil
        if reason != "device initialization retry" {
            pendingDiscoveryRetries = 0
        }

        let liveIOKitIDs = queryIOKitServiceIDs()
        detachDevices(notifyCount: false)
        registeredCallback = callback

        var seenFromMTList: Set<UInt64> = []
        if let cfArr = createList()?.takeRetainedValue() {
            let count = CFArrayGetCount(cfArr)
            for i in 0..<count {
                guard let rawPtr = CFArrayGetValueAtIndex(cfArr, i) else { continue }
                let dev = UnsafeMutableRawPointer(mutating: rawPtr)
                let sid = getDeviceServiceID(dev)
                if sid != 0 {
                    seenFromMTList.insert(sid)
                }
                guard isTrackpad(dev) else {
                    logger.debug("Skipping non-trackpad multitouch device \(dev) (id=0x\(String(sid, radix: 16)))")
                    continue
                }
                _ = Unmanaged<AnyObject>.fromOpaque(dev).retain()
                registerCb(dev, callback)
                startDev(dev, 0)
                activeDevices.append(AttachedDevice(device: dev, serviceID: sid, callback: callback))
            }
        } else {
            logger.error("MTDeviceCreateList returned nil")
        }

        if liveIOKitIDs.isSubset(of: seenFromMTList) || pendingDiscoveryRetries >= 3 {
            knownIOKitServiceIDs = liveIOKitIDs
            pendingDiscoveryRetries = 0
        } else {
            // Device just registered in IOKit but isn't visible in MTDeviceCreateList yet; retry shortly
            pendingDiscoveryRetries += 1
            knownIOKitServiceIDs = seenFromMTList
            logger.debug("IOKit multitouch service(s) pending readiness (\(formatServiceIDs(liveIOKitIDs.subtracting(seenFromMTList)))); retry \(pendingDiscoveryRetries)/3")
            scheduleReattach(delay: 1.0, reason: "device initialization retry")
        }

        updateConnectedCount(activeDevices.count)
        let attachedIDs = activeDevices.map(\.serviceID).filter { $0 != 0 }
        logger.info("Attached to \(activeDevices.count) trackpad device(s) [\(formatServiceIDs(attachedIDs))] (reason: \(reason))")
    }

    func checkHealth(callback: MTContactCallbackFunction, reasonPrefix: String = "health check") {
        for entry in activeDevices {
            if let getSvc = getService {
                let svc = getSvc(entry.device)
                if svc == 0 || IORegistryEntryInPlane(svc, kIOServicePlane) == 0 {
                    logger.info("Attached trackpad 0x\(String(entry.serviceID, radix: 16)) is no longer in IOService plane; re-attaching")
                    onBeforeReattach?()
                    attachAll(callback: callback, reason: "\(reasonPrefix): device terminated")
                    return
                }
            }
            if let runningFn = isRunning, !runningFn(entry.device) {
                logger.info("Attached trackpad 0x\(String(entry.serviceID, radix: 16)) stopped running; re-attaching")
                onBeforeReattach?()
                attachAll(callback: callback, reason: "\(reasonPrefix): device stopped")
                return
            }
        }

        let liveIDs = queryIOKitServiceIDs()
        if liveIDs != knownIOKitServiceIDs && pendingReattachWork == nil {
            logger.info("IOKit AppleMultitouchDevice set changed (\(formatServiceIDs(knownIOKitServiceIDs)) -> \(formatServiceIDs(liveIDs))); re-attaching")
            onBeforeReattach?()
            attachAll(callback: callback, reason: "\(reasonPrefix): device set changed")
        }
    }

    func detachAll(callback: MTContactCallbackFunction) {
        detachDevices(notifyCount: true)
    }

    private func detachDevices(notifyCount: Bool) {
        for entry in activeDevices {
            unregisterCb?(entry.device, entry.callback)
            stopDev(entry.device)
            Unmanaged<AnyObject>.fromOpaque(entry.device).release()
        }
        activeDevices.removeAll()
        if notifyCount {
            updateConnectedCount(0)
        }
    }
}

private let mtDeviceMatchedCallback: IOServiceMatchingCallback = { refCon, iterator in
    guard let refCon = refCon else { return }
    let bridge = Unmanaged<MultitouchBridge>.fromOpaque(refCon).takeUnretainedValue()
    bridge.handleIOKitNotification(iterator: iterator, event: "matched")
}

private let mtDeviceTerminatedCallback: IOServiceMatchingCallback = { refCon, iterator in
    guard let refCon = refCon else { return }
    let bridge = Unmanaged<MultitouchBridge>.fromOpaque(refCon).takeUnretainedValue()
    bridge.handleIOKitNotification(iterator: iterator, event: "terminated")
}
