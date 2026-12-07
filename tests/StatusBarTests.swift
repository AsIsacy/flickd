import AppKit
import Foundation

public enum StatusBarTests {
    public static func register(in runner: TestRunner) {
        runner.register("StatusBarTests.menuContainsAllSixCoreGroupsTagsAndTargetsAndMenuWillOpenRefreshes") {
            try testMenuStructureTargetsAndMenuWillOpen()
        }
        runner.register("StatusBarTests.untrustedAccessibilityHighlightsStatusAndOpensSettingsThenClearsOnGrant") {
            try testUntrustedAccessibilityHighlightAndRecovery()
        }
        runner.register("StatusBarTests.gesturesAndReverseScrollTogglesUpdateEngineAndMenuStates") {
            try testInputToggles()
        }
        runner.register("StatusBarTests.launchAtLoginHandlesNotFoundEnabledAndRequiresApproval") {
            try testLaunchAtLoginStatesAndActions()
        }
        runner.register("StatusBarTests.configReloadAndViewLogsCreateAndOpenPaths") {
            try testConfigReloadAndLogs()
        }
        runner.register("StatusBarTests.hideStatusItemAndIdempotentShowAndQuit") {
            try testHideShowAndQuit()
        }
        runner.register("StatusBarTests.localizedMenuTitlesMatchEnglishAndSimplifiedChinese") {
            try testEnglishAndSimplifiedChineseTitles()
        }
        runner.register("StatusBarTests.repeatedShowHideCyclesAndRapidStatusTransitions") {
            try testRepeatedShowHideCyclesAndRapidTransitions()
        }
        runner.register("StatusBarTests.offMainThreadApplyStatusDoesNotClobberNewerMainThreadUpdate") {
            try testOffMainThreadApplyStatusDoesNotClobberNewerMainThreadUpdate()
        }
        runner.register("StatusBarTests.offMainThreadVisibilityDoesNotClobberNewerMainThreadState") {
            try testOffMainThreadVisibilityDoesNotClobberNewerMainThreadState()
        }
    }

    // MARK: - Mocks

    private final class MockEngine: FlickdEngineControlling {
        var currentStatus: EngineStatusSnapshot
        var onStatusChanged: ((EngineStatusSnapshot) -> Void)?
        var configFilePath: String
        var logFilePath: String

        var setGesturesEnabledCalls: [Bool] = []
        var setReverseMouseScrollCalls: [Bool] = []
        var reloadConfigCount = 0
        var refreshStatusCount = 0
        var shutdownCount = 0

        var loginItemStatusProvider: () -> LoginItemStatus = { .notRegistered }

        init(
            status: EngineStatusSnapshot,
            configFilePath: String = "/tmp/flickd-mock-config.json",
            logFilePath: String = "/tmp/flickd-mock.log"
        ) {
            self.currentStatus = status
            self.configFilePath = configFilePath
            self.logFilePath = logFilePath
        }

        func setGesturesEnabled(_ enabled: Bool) {
            setGesturesEnabledCalls.append(enabled)
            updateStatus(
                gesturesEnabled: enabled
            )
        }

        func setReverseMouseScroll(_ enabled: Bool) {
            setReverseMouseScrollCalls.append(enabled)
            updateStatus(
                reverseMouseScroll: enabled
            )
        }

        func reloadConfig() {
            reloadConfigCount += 1
        }

        func refreshStatus() {
            refreshStatusCount += 1
            currentStatus = EngineStatusSnapshot(
                isRunning: currentStatus.isRunning,
                accessibilityTrusted: currentStatus.accessibilityTrusted,
                connectedTrackpadCount: currentStatus.connectedTrackpadCount,
                gesturesEnabled: currentStatus.gesturesEnabled,
                reverseMouseScroll: currentStatus.reverseMouseScroll,
                loginItemStatus: loginItemStatusProvider()
            )
        }

        func shutdown() {
            shutdownCount += 1
            updateStatus(isRunning: false)
        }

        func updateStatus(
            isRunning: Bool? = nil,
            accessibilityTrusted: Bool? = nil,
            connectedTrackpadCount: Int? = nil,
            gesturesEnabled: Bool? = nil,
            reverseMouseScroll: Bool? = nil,
            loginItemStatus: LoginItemStatus? = nil,
            notify: Bool = true
        ) {
            currentStatus = EngineStatusSnapshot(
                isRunning: isRunning ?? currentStatus.isRunning,
                accessibilityTrusted: accessibilityTrusted ?? currentStatus.accessibilityTrusted,
                connectedTrackpadCount: connectedTrackpadCount ?? currentStatus.connectedTrackpadCount,
                gesturesEnabled: gesturesEnabled ?? currentStatus.gesturesEnabled,
                reverseMouseScroll: reverseMouseScroll ?? currentStatus.reverseMouseScroll,
                loginItemStatus: loginItemStatus ?? currentStatus.loginItemStatus
            )
            if notify {
                onStatusChanged?(currentStatus)
            }
        }
    }

    private final class MockLoginItem: LoginItemControlling {
        var status: LoginItemStatus
        var nextStatusOnEnable: LoginItemStatus?
        var setEnabledCalls: [Bool] = []
        var openSettingsCount = 0

        init(status: LoginItemStatus = .notRegistered) {
            self.status = status
        }

        @discardableResult
        func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
            setEnabledCalls.append(enabled)
            if enabled {
                status = nextStatusOnEnable ?? .enabled
            } else {
                status = .notRegistered
            }
            return status
        }

        func openLoginItemsSettings() {
            openSettingsCount += 1
        }
    }

    private final class MockAccessibility: AccessibilityControlling {
        var trusted: Bool
        var promptCount = 0
        var openSettingsCount = 0
        private let workspace: WorkspaceOpening

        init(trusted: Bool, workspace: WorkspaceOpening) {
            self.trusted = trusted
            self.workspace = workspace
        }

        func isTrusted() -> Bool {
            trusted
        }

        @discardableResult
        func promptIfUntrusted() -> Bool {
            promptCount += 1
            return trusted
        }

        func openAccessibilitySettings() {
            openSettingsCount += 1
            _ = workspace.openURL(SystemAccessibilityController.accessibilitySettingsURL)
        }
    }

    private final class MockWorkspace: WorkspaceOpening {
        var openedURLs: [URL] = []
        var openedFilePaths: [String] = []

        func openURL(_ url: URL) -> Bool {
            openedURLs.append(url)
            return true
        }

        func openFile(atPath path: String) -> Bool {
            openedFilePaths.append(path)
            return true
        }
    }

    // MARK: - Helpers

    private static func ensureHeadlessAppInitialized() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
    }

    private static func item(withTag tag: StatusBarMenuItemTag, in menu: NSMenu) throws -> (index: Int, item: NSMenuItem) {
        for (idx, item) in menu.items.enumerated() where item.tag == tag.rawValue {
            return (idx, item)
        }
        try failTest("Missing menu item with tag \(tag.rawValue) (\(tag))")
    }

    private static func performItem(tag: StatusBarMenuItemTag, on controller: StatusBarController) throws {
        let found = try item(withTag: tag, in: controller.menu)
        try assertTrue(found.item.isEnabled, "Menu item \(tag) must be enabled before performing action")
        try assertNotNil(found.item.action, "Menu item \(tag) must have an action")
        controller.menu.performActionForItem(at: found.index)
    }

    // MARK: - Tests

    private static func testMenuStructureTargetsAndMenuWillOpen() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: true,
            connectedTrackpadCount: 1,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notRegistered
        ))
        let localizer = Localizer(language: .en)

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: localizer,
            showImmediately: true,
            onQuit: {}
        )
        defer { controller.hideStatusItem() }

        try assertTrue(controller.isStatusItemVisible)
        try assertTrue(controller.menu.delegate === controller)
        try assertFalse(controller.menu.autoenablesItems)

        // All 9 tags across the 6 core groups exist and target === controller
        for tag in StatusBarMenuItemTag.allCases {
            let found = try item(withTag: tag, in: controller.menu)
            try assertTrue(found.item.target === controller, "Menu item \(tag) target must be StatusBarController")
        }

        // menuWillOpen triggers engine.refreshStatus() and refreshes item states
        engine.updateStatus(connectedTrackpadCount: 2, notify: false)
        controller.menuWillOpen(controller.menu)
        try assertEqual(engine.refreshStatusCount, 1)

        let statusItem = try item(withTag: .status, in: controller.menu).item
        try assertEqual(statusItem.title, "Running — 2 trackpads connected")
    }

    private static func testUntrustedAccessibilityHighlightAndRecovery() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: false, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: false,
            connectedTrackpadCount: 0,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notRegistered
        ))
        let localizer = Localizer(language: .en)

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: localizer,
            showImmediately: true,
            onQuit: {}
        )
        defer { controller.hideStatusItem() }

        let statusRow = try item(withTag: .status, in: controller.menu).item
        try assertTrue(statusRow.isEnabled, "Untrusted AX status item must be clickable")
        try assertNotNil(statusRow.action)
        let attrTitle = try assertNotNil(statusRow.attributedTitle, "Untrusted AX status must use highlighted attributedTitle")
        try assertEqual(attrTitle.string, Localizer.englishStrings["status.ax_missing"])
        try assertNotNil(statusRow.image, "Untrusted AX status must display warning symbol")

        // Clicking status item opens Accessibility System Settings URL
        try performItem(tag: .status, on: controller)
        try assertEqual(ax.openSettingsCount, 1)
        try assertEqual(
            workspace.openedURLs,
            [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!]
        )

        // Granting permission clears warning highlight and shows trackpad count (0, 1, 2)
        ax.trusted = true
        engine.updateStatus(accessibilityTrusted: true, connectedTrackpadCount: 0)
        try assertFalse(statusRow.isEnabled)
        try assertNil(statusRow.action)
        try assertNil(statusRow.attributedTitle)
        try assertNil(statusRow.image)
        try assertEqual(statusRow.title, Localizer.englishStrings["status.running.zero"])

        engine.updateStatus(connectedTrackpadCount: 1)
        try assertEqual(statusRow.title, Localizer.englishStrings["status.running.one"])

        engine.updateStatus(connectedTrackpadCount: 3)
        try assertEqual(statusRow.title, "Running — 3 trackpads connected")
    }

    private static func testInputToggles() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: true,
            connectedTrackpadCount: 1,
            gesturesEnabled: true,
            reverseMouseScroll: false,
            loginItemStatus: .notRegistered
        ))

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: false,
            onQuit: {}
        )

        let gesturesItem = try item(withTag: .gesturesToggle, in: controller.menu).item
        let scrollItem = try item(withTag: .reverseScrollToggle, in: controller.menu).item

        try assertEqual(gesturesItem.state, .on)
        try assertEqual(scrollItem.state, .off)

        try performItem(tag: .gesturesToggle, on: controller)
        try assertEqual(engine.setGesturesEnabledCalls, [false])
        try assertEqual(gesturesItem.state, .off)

        try performItem(tag: .gesturesToggle, on: controller)
        try assertEqual(engine.setGesturesEnabledCalls, [false, true])
        try assertEqual(gesturesItem.state, .on)

        try performItem(tag: .reverseScrollToggle, on: controller)
        try assertEqual(engine.setReverseMouseScrollCalls, [true])
        try assertEqual(scrollItem.state, .on)
    }

    private static func testLaunchAtLoginStatesAndActions() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notFound)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: true,
            connectedTrackpadCount: 1,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notFound
        ))
        engine.loginItemStatusProvider = { login.status }

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: false,
            onQuit: {}
        )

        let loginMenuItem = try item(withTag: .launchAtLogin, in: controller.menu).item

        // .notFound -> disabled & unavailable title
        try assertFalse(loginMenuItem.isEnabled)
        try assertEqual(loginMenuItem.state, .off)
        try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login.unavailable"])

        // .notRegistered -> enabled, off; clicking enables
        login.status = .notRegistered
        engine.refreshStatus()
        controller.applyStatus(engine.currentStatus)
        try assertTrue(loginMenuItem.isEnabled)
        try assertEqual(loginMenuItem.state, .off)
        try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login"])

        try performItem(tag: .launchAtLogin, on: controller)
        try assertEqual(login.setEnabledCalls, [true])
        try assertEqual(login.status, .enabled)
        try assertEqual(loginMenuItem.state, .on)

        // Clicking when .enabled -> disables
        try performItem(tag: .launchAtLogin, on: controller)
        try assertEqual(login.setEnabledCalls, [true, false])
        try assertEqual(login.status, .notRegistered)
        try assertEqual(loginMenuItem.state, .off)

        // When enabling yields .requiresApproval -> opens Login Items settings
        login.nextStatusOnEnable = .requiresApproval
        try performItem(tag: .launchAtLogin, on: controller)
        try assertEqual(login.openSettingsCount, 1)
        try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login.approval"])
        try assertEqual(loginMenuItem.state, .off)
        try assertTrue(loginMenuItem.isEnabled)

        // Clicking while already .requiresApproval -> opens Login Items settings directly
        try performItem(tag: .launchAtLogin, on: controller)
        try assertEqual(login.openSettingsCount, 2)
    }

    private static func testConfigReloadAndLogs() throws {
        ensureHeadlessAppInitialized()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flickd-statusbar-files-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configPath = tempDir.appendingPathComponent("config/config.json").path
        let logPath = tempDir.appendingPathComponent("Logs/flickd.log").path

        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(
            status: EngineStatusSnapshot(
                isRunning: true,
                accessibilityTrusted: true,
                connectedTrackpadCount: 1,
                gesturesEnabled: true,
                reverseMouseScroll: true,
                loginItemStatus: .notRegistered
            ),
            configFilePath: configPath,
            logFilePath: logPath
        )

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: false,
            onQuit: {}
        )

        try performItem(tag: .openConfig, on: controller)
        try assertTrue(FileManager.default.fileExists(atPath: configPath), "Open Config must create default config if missing")
        try assertTrue(workspace.openedFilePaths.contains(configPath))

        try performItem(tag: .reloadConfig, on: controller)
        try assertEqual(engine.reloadConfigCount, 1)

        try performItem(tag: .viewLogs, on: controller)
        try assertTrue(FileManager.default.fileExists(atPath: logPath), "View Logs must create log file if missing")
        try assertTrue(workspace.openedFilePaths.contains(logPath))
    }

    private static func testHideShowAndQuit() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: true,
            connectedTrackpadCount: 1,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notRegistered
        ))
        var quitCalled = 0

        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: true,
            onQuit: {
                quitCalled += 1
            }
        )
        defer { controller.hideStatusItem() }

        try assertTrue(controller.isStatusItemVisible)
        let originalItem = controller.statusItem

        // Hide Menu Bar Icon hides statusItem without shutting down or quitting
        try performItem(tag: .hideIcon, on: controller)
        try assertFalse(controller.isStatusItemVisible)
        try assertNil(controller.statusItem)
        try assertEqual(engine.shutdownCount, 0)
        try assertEqual(quitCalled, 0)

        // showStatusItem() restores it, and calling again is idempotent (same NSStatusItem)
        controller.showStatusItem()
        try assertTrue(controller.isStatusItemVisible)
        let restoredItem = try assertNotNil(controller.statusItem)
        try assertTrue(restoredItem !== originalItem || originalItem == nil)
        controller.showStatusItem()
        try assertTrue(controller.statusItem === restoredItem, "Repeated showStatusItem() must be idempotent")

        // Quit calls engine.shutdown() and onQuit
        try performItem(tag: .quit, on: controller)
        try assertEqual(engine.shutdownCount, 1)
        try assertEqual(quitCalled, 1)
    }

    private static func testEnglishAndSimplifiedChineseTitles() throws {
        ensureHeadlessAppInitialized()
        for (lang, strings) in [
            (AppLanguage.en, Localizer.englishStrings),
            (AppLanguage.zhHans, Localizer.simplifiedChineseStrings),
        ] {
            let workspace = MockWorkspace()
            let login = MockLoginItem(status: .enabled)
            let ax = MockAccessibility(trusted: true, workspace: workspace)
            let engine = MockEngine(status: EngineStatusSnapshot(
                isRunning: true,
                accessibilityTrusted: true,
                connectedTrackpadCount: 1,
                gesturesEnabled: true,
                reverseMouseScroll: true,
                loginItemStatus: .enabled
            ))

            let controller = StatusBarController(
                engine: engine,
                loginItem: login,
                accessibility: ax,
                workspace: workspace,
                localizer: Localizer(language: lang),
                showImmediately: false,
                onQuit: {}
            )

            let assertTitle: (StatusBarMenuItemTag, String) throws -> Void = { tag, key in
                let actual = try item(withTag: tag, in: controller.menu).item.title
                let expected = strings[key] ?? ""
                try assertEqual(actual, expected, "Mismatch for \(lang.rawValue) key \(key)")
            }
            try assertTitle(.status, "status.running.one")
            try assertTitle(.gesturesToggle, "menu.enable_gestures")
            try assertTitle(.reverseScrollToggle, "menu.reverse_scroll")
            try assertTitle(.launchAtLogin, "menu.launch_at_login")
            try assertTitle(.openConfig, "menu.open_config")
            try assertTitle(.reloadConfig, "menu.reload_config")
            try assertTitle(.viewLogs, "menu.view_logs")
            try assertTitle(.hideIcon, "menu.hide_icon")
            try assertTitle(.quit, "menu.quit")
        }
    }

    private static func testRepeatedShowHideCyclesAndRapidTransitions() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: false, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: false,
            connectedTrackpadCount: 0,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notRegistered
        ))
        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: false,
            onQuit: {}
        )
        defer { controller.hideStatusItem() }

        for i in 0..<25 {
            controller.showStatusItem()
            try assertTrue(controller.isStatusItemVisible, "Expected status item visible on cycle \(i)")
            controller.hideStatusItem()
            try assertFalse(controller.isStatusItemVisible, "Expected status item hidden on cycle \(i)")
        }

        controller.showStatusItem()
        let statusRow = try item(withTag: .status, in: controller.menu).item

        let untrusted = EngineStatusSnapshot(isRunning: true, accessibilityTrusted: false, connectedTrackpadCount: 0, gesturesEnabled: true, reverseMouseScroll: true, loginItemStatus: .notRegistered)
        let trusted0 = EngineStatusSnapshot(isRunning: true, accessibilityTrusted: true, connectedTrackpadCount: 0, gesturesEnabled: true, reverseMouseScroll: true, loginItemStatus: .notRegistered)
        let trusted2 = EngineStatusSnapshot(isRunning: true, accessibilityTrusted: true, connectedTrackpadCount: 2, gesturesEnabled: true, reverseMouseScroll: true, loginItemStatus: .notRegistered)

        controller.applyStatus(untrusted)
        try assertTrue(statusRow.isEnabled)
        try assertNotNil(statusRow.attributedTitle)

        controller.applyStatus(trusted0)
        try assertFalse(statusRow.isEnabled)
        try assertNil(statusRow.attributedTitle)
        try assertEqual(statusRow.title, Localizer.englishStrings["status.running.zero"])

        controller.applyStatus(trusted2)
        try assertEqual(statusRow.title, "Running — 2 trackpads connected")
    }

    private static func testOffMainThreadApplyStatusDoesNotClobberNewerMainThreadUpdate() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: false, workspace: workspace)
        let untrusted = EngineStatusSnapshot(isRunning: true, accessibilityTrusted: false, connectedTrackpadCount: 0, gesturesEnabled: true, reverseMouseScroll: true, loginItemStatus: .notRegistered)
        let trusted2 = EngineStatusSnapshot(isRunning: true, accessibilityTrusted: true, connectedTrackpadCount: 2, gesturesEnabled: true, reverseMouseScroll: true, loginItemStatus: .notRegistered)

        let engine = MockEngine(status: untrusted)
        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: true,
            onQuit: {}
        )
        defer { controller.hideStatusItem() }

        let statusRow = try item(withTag: .status, in: controller.menu).item

        // 1. Background thread queues an older status snapshot first.
        let bgQueued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            controller.applyStatus(untrusted)
            bgQueued.signal()
        }
        bgQueued.wait()

        // 2. Main thread applies a newer status snapshot synchronously afterwards.
        controller.applyStatus(trusted2)
        try assertFalse(statusRow.isEnabled)
        try assertEqual(statusRow.title, "Running — 2 trackpads connected")

        // 3. Once the main runloop drains, the older background dispatch must NOT overwrite trusted2.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        try assertFalse(statusRow.isEnabled, "Stale off-main-thread applyStatus must not clobber newer main-thread applyStatus")
        try assertEqual(statusRow.title, "Running — 2 trackpads connected")
    }

    private static func testOffMainThreadVisibilityDoesNotClobberNewerMainThreadState() throws {
        ensureHeadlessAppInitialized()
        let workspace = MockWorkspace()
        let login = MockLoginItem(status: .notRegistered)
        let ax = MockAccessibility(trusted: true, workspace: workspace)
        let engine = MockEngine(status: EngineStatusSnapshot(
            isRunning: true,
            accessibilityTrusted: true,
            connectedTrackpadCount: 1,
            gesturesEnabled: true,
            reverseMouseScroll: true,
            loginItemStatus: .notRegistered
        ))
        let controller = StatusBarController(
            engine: engine,
            loginItem: login,
            accessibility: ax,
            workspace: workspace,
            localizer: Localizer(language: .en),
            showImmediately: true,
            onQuit: {}
        )
        defer { controller.hideStatusItem() }

        let hideQueued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            controller.hideStatusItem()
            hideQueued.signal()
        }
        hideQueued.wait()
        controller.showStatusItem()
        try assertTrue(controller.isStatusItemVisible)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        try assertTrue(controller.isStatusItemVisible, "Stale off-main-thread hideStatusItem must not hide newer main-thread showStatusItem")

        let showQueued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            controller.showStatusItem()
            showQueued.signal()
        }
        showQueued.wait()
        controller.hideStatusItem()
        try assertFalse(controller.isStatusItemVisible)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        try assertFalse(controller.isStatusItemVisible, "Stale off-main-thread showStatusItem must not show after newer main-thread hideStatusItem")
    }
}
