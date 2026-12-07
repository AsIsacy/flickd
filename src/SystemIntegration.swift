import AppKit
import ApplicationServices
import CoreFoundation
import Darwin
import Foundation
import os
import ServiceManagement

// MARK: - Workspace Opener

public final class SystemWorkspaceOpener: WorkspaceOpening {
    public init() {}

    @discardableResult
    public func openURL(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    @discardableResult
    public func openFile(atPath path: String) -> Bool {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

// MARK: - Login Item Controller (SMAppService)

public final class SMAppServiceLoginItemController: LoginItemControlling {
    public static let loginItemsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    )!

    private let workspace: WorkspaceOpening
    private let isAppBundleProvider: () -> Bool
    private let statusProvider: () -> LoginItemStatus
    private let registerHandler: () throws -> Void
    private let unregisterHandler: () throws -> Void
    private let openSystemSettingsHandler: (() -> Bool)?

    public static func mapStatus(_ status: SMAppService.Status) -> LoginItemStatus {
        switch status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            // macOS returns `.notFound` (BTMErrorDomain -95 "record not found") for a valid `.app`
            // bundle before `SMAppService.mainApp.register()` has ever been called. Treat it as
            // `.notRegistered` so users can register it; unbundled CLI runs are guarded separately
            // by `isAppBundleProvider()`.
            return .notRegistered
        @unknown default:
            return .notRegistered
        }
    }

    public convenience init(
        bundleURL: URL = Bundle.main.bundleURL,
        workspace: WorkspaceOpening = SystemWorkspaceOpener()
    ) {
        let isBundle = { bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame }
        self.init(
            isAppBundle: isBundle,
            statusProvider: { SMAppServiceLoginItemController.mapStatus(SMAppService.mainApp.status) },
            register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() },
            openSystemSettings: {
                guard isBundle() else { return false }
                SMAppService.openSystemSettingsLoginItems()
                return true
            },
            workspace: workspace
        )
    }

    public init(
        isAppBundle: @escaping () -> Bool,
        statusProvider: @escaping () -> LoginItemStatus,
        register: @escaping () throws -> Void,
        unregister: @escaping () throws -> Void,
        openSystemSettings: (() -> Bool)? = nil,
        workspace: WorkspaceOpening = SystemWorkspaceOpener()
    ) {
        self.isAppBundleProvider = isAppBundle
        self.statusProvider = statusProvider
        self.registerHandler = register
        self.unregisterHandler = unregister
        self.openSystemSettingsHandler = openSystemSettings
        self.workspace = workspace
    }

    public var status: LoginItemStatus {
        guard isAppBundleProvider() else {
            return .notFound
        }
        return statusProvider()
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        guard isAppBundleProvider() else {
            return .notFound
        }
        if enabled {
            do {
                try registerHandler()
            } catch {
                let current = status
                if current == .requiresApproval || current == .enabled {
                    return current
                }
                throw error
            }
        } else {
            do {
                try unregisterHandler()
            } catch {
                if status == .notRegistered {
                    return .notRegistered
                }
                throw error
            }
        }
        return status
    }

    public func openLoginItemsSettings() {
        if openSystemSettingsHandler?() == true {
            return
        }
        _ = workspace.openURL(Self.loginItemsSettingsURL)
    }
}

// MARK: - Accessibility Controller

public final class SystemAccessibilityController: AccessibilityControlling {
    public static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    private let workspace: WorkspaceOpening
    private let isTrustedCheck: () -> Bool
    private let promptRequest: () -> Bool

    public init(
        workspace: WorkspaceOpening = SystemWorkspaceOpener(),
        isTrustedCheck: @escaping () -> Bool = { AXIsProcessTrusted() },
        promptRequest: @escaping () -> Bool = {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
    ) {
        self.workspace = workspace
        self.isTrustedCheck = isTrustedCheck
        self.promptRequest = promptRequest
    }

    public func isTrusted() -> Bool {
        isTrustedCheck()
    }

    @discardableResult
    public func promptIfUntrusted() -> Bool {
        if isTrustedCheck() {
            return true
        }
        return promptRequest()
    }

    public func openAccessibilitySettings() {
        _ = workspace.openURL(Self.accessibilitySettingsURL)
    }
}

// MARK: - Single-Instance Lock

public final class InstanceLock {
    public static var defaultLockPath: String {
        if let override = ProcessInfo.processInfo.environment["FLICKD_LOCK_PATH"], !override.isEmpty {
            return override
        }
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return appSupport.appendingPathComponent("flickd/instance.lock").path
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".config/flickd/instance.lock")
    }

    public enum AcquireResult: Equatable {
        case acquired
        case alreadyRunning
        case failed(String)
    }

    public let lockPath: String
    private let logger: Logger
    private var fd: Int32 = -1
    private var lock = os_unfair_lock()

    public var isLocked: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return fd >= 0
    }

    public init(lockPath: String = InstanceLock.defaultLockPath, logger: Logger = .shared) {
        self.lockPath = lockPath
        self.logger = logger
    }

    @discardableResult
    public func acquire() -> Bool {
        acquireWithResult() == .acquired
    }

    @discardableResult
    public func acquireWithResult() -> AcquireResult {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        if fd >= 0 {
            return .acquired
        }

        let dir = (lockPath as NSString).deletingLastPathComponent
        if !dir.isEmpty && !FileManager.default.fileExists(atPath: dir) {
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            } catch {
                let msg = "Failed to create lock directory \(dir): \(error)"
                logger.error(msg)
                return .failed(msg)
            }
        }

        let opened = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard opened >= 0 else {
            let err = errno
            let msg = "Failed to open instance lock \(lockPath): errno=\(err)"
            logger.error(msg)
            return .failed(msg)
        }

        if flock(opened, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            Darwin.close(opened)
            if err == EWOULDBLOCK || err == EAGAIN {
                return .alreadyRunning
            }
            let msg = "Failed to lock \(lockPath): errno=\(err)"
            logger.error(msg)
            return .failed(msg)
        }

        _ = Darwin.ftruncate(opened, 0)
        let pidString = "\(ProcessInfo.processInfo.processIdentifier)\n"
        pidString.withCString { cStr in
            let len = strlen(cStr)
            var offset = 0
            while offset < len {
                let written = Darwin.write(opened, cStr + offset, len - offset)
                if written <= 0 { break }
                offset += written
            }
        }

        fd = opened
        return .acquired
    }

    public func release() {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        guard fd >= 0 else { return }
        _ = flock(fd, LOCK_UN)
        _ = Darwin.close(fd)
        fd = -1
    }

    deinit {
        release()
    }
}

// MARK: - Cross-Process Reopen Wakeup (Darwin Notification Center)

private let reopenDarwinNotificationCallback: CFNotificationCallback = { _, observer, _, _, _ in
    guard let observer = observer else { return }
    let notifier = Unmanaged<ReopenNotifier>.fromOpaque(observer).takeUnretainedValue()
    notifier.invokeHandler()
}

public final class ReopenNotifier {
    public static var defaultNotificationName: String {
        if let override = ProcessInfo.processInfo.environment["FLICKD_REOPEN_NOTIFICATION"], !override.isEmpty {
            return override
        }
        return "com.asisacy.flickd.reopen"
    }

    public let notificationName: String
    private var handler: (() -> Void)?
    private var observing = false

    public init(notificationName: String = ReopenNotifier.defaultNotificationName) {
        self.notificationName = notificationName
    }

    public func postReopenNotification() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(notificationName as CFString),
            nil,
            nil,
            true
        )
    }

    public func observeReopenNotifications(handler: @escaping () -> Void) {
        stopObserving()
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            reopenDarwinNotificationCallback,
            notificationName as CFString,
            nil,
            .deliverImmediately
        )
        observing = true
    }

    public func stopObserving() {
        guard observing else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            center,
            observer,
            CFNotificationName(notificationName as CFString),
            nil
        )
        observing = false
        handler = nil
    }

    fileprivate func invokeHandler() {
        guard let handler = handler else { return }
        if Thread.isMainThread {
            handler()
        } else {
            DispatchQueue.main.async {
                handler()
            }
        }
    }

    deinit {
        stopObserving()
    }
}
