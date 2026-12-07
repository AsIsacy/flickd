import Foundation

public enum SystemIntegrationTests {
    public static func register(in runner: TestRunner) {
        runner.register("SystemIntegrationTests.loginItemUnbundledGuardReturnsNotFound") {
            try testLoginItemUnbundledGuard()
        }
        runner.register("SystemIntegrationTests.loginItemMockedBundleTransitionsAndRequiresApproval") {
            try testLoginItemMockedBundleLifecycle()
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

        // Second lock on same path must fail
        try assertFalse(lock2.acquire(), "Second InstanceLock acquire() on same lockPath must fail")
        try assertFalse(lock2.isLocked)

        // Release first lock -> second lock now succeeds
        lock1.release()
        try assertFalse(lock1.isLocked)
        try assertTrue(lock2.acquire(), "Second InstanceLock acquire() must succeed after first release()")
        try assertTrue(lock2.isLocked)

        lock2.release()
        try assertFalse(lock2.isLocked)
    }
}
