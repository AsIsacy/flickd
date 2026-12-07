import Foundation
import ServiceManagement

public enum SystemIntegrationTests {
    public static func register(in runner: TestRunner) {
        runner.register("SystemIntegrationTests.loginItemUnbundledGuardReturnsNotFound") {
            try testLoginItemUnbundledGuard()
        }
        runner.register("SystemIntegrationTests.loginItemMapsSMAppServiceNotFoundToNotRegisteredForBundledApp") {
            try testLoginItemMapStatusNotFoundTreatedAsNotRegistered()
        }
        runner.register("SystemIntegrationTests.loginItemMockedBundleTransitionsAndRequiresApproval") {
            try testLoginItemMockedBundleLifecycle()
        }
        runner.register("SystemIntegrationTests.loginItemIdempotentErrorsAndUnexpectedErrorRethrow") {
            try testLoginItemIdempotentErrorsAndRethrow()
        }
        runner.register("SystemIntegrationTests.realUnbundledCLILoginItemControllerReturnsNotFound") {
            try testRealUnbundledCLILoginItemController()
        }
        runner.register("SystemIntegrationTests.loginItemOpenSettingsAndFallbackURL") {
            try testLoginItemOpenSettingsFallback()
        }
        runner.register("SystemIntegrationTests.accessibilityControllerPromptAndSettingsURL") {
            try testAccessibilityController()
        }
        runner.register("SystemIntegrationTests.instanceLockPreventsSecondInstanceAndReleases") {
            try testInstanceLock()
        }
        runner.register("SystemIntegrationTests.reopenNotifierDeliversDarwinNotificationAndStops") {
            try testReopenNotifierDeliversAndStops()
        }
    }

    private final class MockWorkspace: WorkspaceOpening {
        var openedURLs: [URL] = []
        var openedFiles: [String] = []
        var returnValue: Bool = true

        func openURL(_ url: URL) -> Bool {
            openedURLs.append(url)
            return returnValue
        }

        func openFile(atPath path: String) -> Bool {
            openedFiles.append(path)
            return returnValue
        }
    }

    private enum DummyError: Error {
        case approvalNeeded
        case unexpectedFailure
    }

    private static func testLoginItemUnbundledGuard() throws {
        var statusProviderCalled = false
        var registerCalled = false
        var unregisterCalled = false
        let workspace = MockWorkspace()

        let controller = SMAppServiceLoginItemController(
            isAppBundle: { false },
            statusProvider: {
                statusProviderCalled = true
                return .enabled
            },
            register: {
                registerCalled = true
            },
            unregister: {
                unregisterCalled = true
            },
            workspace: workspace
        )

        try assertEqual(controller.status, .notFound)
        let enableUnbundled = try controller.setEnabled(true)
        let disableUnbundled = try controller.setEnabled(false)
        try assertEqual(enableUnbundled, .notFound)
        try assertEqual(disableUnbundled, .notFound)
        try assertFalse(statusProviderCalled, "Unbundled guard must short-circuit before reading statusProvider")
        try assertFalse(registerCalled, "Unbundled guard must short-circuit before register")
        try assertFalse(unregisterCalled, "Unbundled guard must short-circuit before unregister")

        // Also test convenience initializer with a non-.app URL
        let cliController = SMAppServiceLoginItemController(
            bundleURL: URL(fileURLWithPath: "/usr/local/bin/flickd"),
            workspace: workspace
        )
        try assertEqual(cliController.status, .notFound)
        let cliEnable = try cliController.setEnabled(true)
        try assertEqual(cliEnable, .notFound)
    }

    private static func testLoginItemMapStatusNotFoundTreatedAsNotRegistered() throws {
        // Freshly installed `.app` bundles receive `SMAppService.Status.notFound` from
        // backgroundtaskmanagementd until `register()` is called once; mapping it to
        // `.notRegistered` keeps the menu item clickable while unbundled CLI runs still
        // return `.notFound` via `isAppBundleProvider()`.
        try assertEqual(SMAppServiceLoginItemController.mapStatus(.notFound), .notRegistered)
        try assertEqual(SMAppServiceLoginItemController.mapStatus(.notRegistered), .notRegistered)
        try assertEqual(SMAppServiceLoginItemController.mapStatus(.enabled), .enabled)
        try assertEqual(SMAppServiceLoginItemController.mapStatus(.requiresApproval), .requiresApproval)

        var rawStatus: SMAppService.Status = .notFound
        let controller = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { SMAppServiceLoginItemController.mapStatus(rawStatus) },
            register: { rawStatus = .enabled },
            unregister: { rawStatus = .notRegistered },
            workspace: MockWorkspace()
        )
        try assertEqual(controller.status, .notRegistered)
        let afterEnable = try controller.setEnabled(true)
        try assertEqual(afterEnable, .enabled)
        let afterDisable = try controller.setEnabled(false)
        try assertEqual(afterDisable, .notRegistered)
    }

    private static func testLoginItemMockedBundleLifecycle() throws {
        var currentStatus: LoginItemStatus = .notRegistered
        let workspace = MockWorkspace()

        let controller = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { currentStatus },
            register: { currentStatus = .enabled },
            unregister: { currentStatus = .notRegistered },
            workspace: workspace
        )

        try assertEqual(controller.status, .notRegistered)
        let afterEnable = try controller.setEnabled(true)
        try assertEqual(afterEnable, .enabled)
        try assertEqual(controller.status, .enabled)

        let afterDisable = try controller.setEnabled(false)
        try assertEqual(afterDisable, .notRegistered)
        try assertEqual(controller.status, .notRegistered)

        // RequiresApproval when register transitions to .requiresApproval
        var approvalStatus: LoginItemStatus = .notRegistered
        let approvalController = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { approvalStatus },
            register: { approvalStatus = .requiresApproval },
            unregister: { approvalStatus = .notRegistered },
            workspace: workspace
        )
        let approvalResult = try approvalController.setEnabled(true)
        try assertEqual(approvalResult, .requiresApproval)
        try assertEqual(approvalController.status, .requiresApproval)

        // RequiresApproval when register throws while status reports .requiresApproval
        var throwingApprovalStatus: LoginItemStatus = .requiresApproval
        let throwingApprovalController = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { throwingApprovalStatus },
            register: {
                throwingApprovalStatus = .requiresApproval
                throw DummyError.approvalNeeded
            },
            unregister: { throwingApprovalStatus = .notRegistered },
            workspace: workspace
        )
        let throwingApprovalResult = try throwingApprovalController.setEnabled(true)
        try assertEqual(throwingApprovalResult, .requiresApproval)
    }

    private static func testLoginItemIdempotentErrorsAndRethrow() throws {
        let workspace = MockWorkspace()

        // Already enabled: register throws, status is already .enabled -> succeeds idempotently
        let alreadyEnabled = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .enabled },
            register: { throw DummyError.unexpectedFailure },
            unregister: {},
            workspace: workspace
        )
        let alreadyEnabledResult = try alreadyEnabled.setEnabled(true)
        try assertEqual(alreadyEnabledResult, .enabled)

        // Already unregistered: unregister throws, status is already .notRegistered -> succeeds idempotently
        let alreadyUnregistered = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .notRegistered },
            register: {},
            unregister: { throw DummyError.unexpectedFailure },
            workspace: workspace
        )
        let alreadyUnregisteredResult = try alreadyUnregistered.setEnabled(false)
        try assertEqual(alreadyUnregisteredResult, .notRegistered)

        // Genuine failure: register throws while status stays .notRegistered -> MUST rethrow
        let realRegisterFailure = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .notRegistered },
            register: { throw DummyError.unexpectedFailure },
            unregister: {},
            workspace: workspace
        )
        var registerThrew = false
        do {
            _ = try realRegisterFailure.setEnabled(true)
        } catch DummyError.unexpectedFailure {
            registerThrew = true
        }
        try assertTrue(registerThrew, "setEnabled(true) must rethrow when register fails and status remains .notRegistered")

        // Genuine failure: unregister throws while status stays .enabled -> MUST rethrow
        let realUnregisterFailure = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .enabled },
            register: {},
            unregister: { throw DummyError.unexpectedFailure },
            workspace: workspace
        )
        var unregisterThrew = false
        do {
            _ = try realUnregisterFailure.setEnabled(false)
        } catch DummyError.unexpectedFailure {
            unregisterThrew = true
        }
        try assertTrue(unregisterThrew, "setEnabled(false) must rethrow when unregister fails and status remains .enabled")

        // Case-insensitive .APP path extension detection
        let upperBundle = SMAppServiceLoginItemController(
            bundleURL: URL(fileURLWithPath: "/Applications/Flickd.APP"),
            workspace: workspace
        )
        try assertNotEqual(upperBundle.status, .notFound, ".APP bundle extension should be treated case-insensitively")
    }

    private static func testRealUnbundledCLILoginItemController() throws {
        // When running from the bare CLI test binary (not inside a `.app` bundle),
        // default SMAppServiceLoginItemController() with zero mocks must report `.notFound`.
        try assertNotEqual(
            Bundle.main.bundleURL.pathExtension.lowercased(),
            "app",
            "CLI test binary must not be inside a .app bundle"
        )
        let realController = SMAppServiceLoginItemController()
        try assertEqual(realController.status, .notFound)
        let enableResult = try realController.setEnabled(true)
        let disableResult = try realController.setEnabled(false)
        try assertEqual(enableResult, .notFound)
        try assertEqual(disableResult, .notFound)
    }

    private static func testLoginItemOpenSettingsFallback() throws {
        let workspace = MockWorkspace()
        var customHandlerCalled = false

        let customHandledController = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .requiresApproval },
            register: {},
            unregister: {},
            openSystemSettings: {
                customHandlerCalled = true
                return true
            },
            workspace: workspace
        )
        customHandledController.openLoginItemsSettings()
        try assertTrue(customHandlerCalled)
        try assertEqual(workspace.openedURLs.count, 0, "Fallback URL should not be opened when system handler succeeds")

        var fallbackTriggered = false
        let fallbackController = SMAppServiceLoginItemController(
            isAppBundle: { true },
            statusProvider: { .requiresApproval },
            register: {},
            unregister: {},
            openSystemSettings: {
                fallbackTriggered = true
                return false
            },
            workspace: workspace
        )
        fallbackController.openLoginItemsSettings()
        try assertTrue(fallbackTriggered)
        try assertEqual(
            workspace.openedURLs,
            [URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!]
        )
    }

    private static func testAccessibilityController() throws {
        let workspace = MockWorkspace()
        var trusted = false
        var promptCallCount = 0

        let ax = SystemAccessibilityController(
            workspace: workspace,
            isTrustedCheck: { trusted },
            promptRequest: {
                promptCallCount += 1
                return trusted
            }
        )

        try assertFalse(ax.isTrusted())
        try assertFalse(ax.promptIfUntrusted())
        try assertEqual(promptCallCount, 1, "Untrusted state must invoke promptRequest")

        trusted = true
        try assertTrue(ax.isTrusted())
        try assertTrue(ax.promptIfUntrusted())
        try assertEqual(promptCallCount, 1, "Trusted state must skip promptRequest")

        ax.openAccessibilitySettings()
        try assertEqual(
            workspace.openedURLs,
            [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!]
        )
    }

    private static func testInstanceLock() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flickd-lock-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lockPath = tempDir.appendingPathComponent("nested/instance.lock").path

        let lock1 = InstanceLock(lockPath: lockPath)
        let lock2 = InstanceLock(lockPath: lockPath)

        try assertFalse(lock1.isLocked)
        try assertTrue(lock1.acquire(), "First InstanceLock acquire() must succeed")
        try assertTrue(lock1.isLocked)
        try assertTrue(FileManager.default.fileExists(atPath: lockPath))

        // Idempotent re-acquire on same lock instance returns true
        try assertTrue(lock1.acquire())

        // Second lock on same path must fail with .alreadyRunning
        try assertEqual(lock2.acquireWithResult(), .alreadyRunning, "Second InstanceLock acquireWithResult() on same lockPath must return .alreadyRunning")
        try assertFalse(lock2.acquire(), "Second InstanceLock acquire() on same lockPath must fail")
        try assertFalse(lock2.isLocked)

        // Release first lock -> second lock now succeeds
        lock1.release()
        try assertFalse(lock1.isLocked)
        try assertEqual(lock2.acquireWithResult(), .acquired, "Second InstanceLock acquireWithResult() must succeed after first release()")
        try assertTrue(lock2.isLocked)

        lock2.release()
        try assertFalse(lock2.isLocked)

        // Child process spawned while InstanceLock is held must NOT inherit the flock fd (O_CLOEXEC)
        try assertEqual(lock1.acquireWithResult(), .acquired)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["2"]
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        try assertTrue(child.isRunning, "Child sleep process must be running while testing O_CLOEXEC")
        lock1.release()
        try assertEqual(
            lock2.acquireWithResult(),
            .acquired,
            "Releasing parent InstanceLock must free the flock even while a child process is still running (O_CLOEXEC)"
        )
        lock2.release()

        // Unwritable/invalid parent path (regular file used as directory) must return .failed, NOT .alreadyRunning
        let blockingFile = tempDir.appendingPathComponent("not-a-dir")
        try "blocker".write(to: blockingFile, atomically: true, encoding: .utf8)
        let badLock = InstanceLock(
            lockPath: blockingFile.appendingPathComponent("instance.lock").path,
            logger: Logger(logFilePath: tempDir.appendingPathComponent("lock-err.log").path)
        )
        let badResult = badLock.acquireWithResult()
        if case .failed = badResult {
            // expected
        } else {
            try failTest("Invalid lock path must return .failed, got \(badResult)")
        }
        try assertFalse(badLock.isLocked)
    }

    private static func testReopenNotifierDeliversAndStops() throws {
        let uniqueName = "com.asisacy.flickd.test.reopen.\(UUID().uuidString)"
        let receiver = ReopenNotifier(notificationName: uniqueName)
        let sender = ReopenNotifier(notificationName: uniqueName)

        var receivedCount = 0
        var receivedOnMainThread = false
        receiver.observeReopenNotifications {
            receivedCount += 1
            receivedOnMainThread = Thread.isMainThread
        }
        defer { receiver.stopObserving() }

        sender.postReopenNotification()
        let deadline = Date().addingTimeInterval(2.0)
        while receivedCount == 0 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        try assertEqual(receivedCount, 1, "ReopenNotifier must receive posted Darwin notification")
        try assertTrue(receivedOnMainThread, "ReopenNotifier handler must execute on main thread")

        // After stopObserving(), further posts must not invoke the handler
        receiver.stopObserving()
        sender.postReopenNotification()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        try assertEqual(receivedCount, 1, "Stopped ReopenNotifier must not fire on subsequent posts")
    }
}
