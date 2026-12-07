import AppKit
import Foundation
import os

public enum StatusBarMenuItemTag: Int, CaseIterable {
    case status = 1
    case gesturesToggle = 2
    case reverseScrollToggle = 3
    case launchAtLogin = 4
    case openConfig = 5
    case reloadConfig = 6
    case viewLogs = 7
    case hideIcon = 8
    case quit = 9
}

public final class StatusBarController: NSObject, NSMenuDelegate {
    public private(set) var statusItem: NSStatusItem?
    public let menu: NSMenu

    public var isStatusItemVisible: Bool {
        statusItem != nil
    }

    private let engine: FlickdEngineControlling
    private let loginItem: LoginItemControlling
    private let accessibility: AccessibilityControlling
    private let workspace: WorkspaceOpening
    private let localizer: Localizer
    private let logger: Logger
    private let onLoginItemError: ((Bool, Error) -> Void)?
    private let onQuit: () -> Void

    private var generationLock = os_unfair_lock()
    private var statusGeneration: UInt64 = 0
    private var visibilityGeneration: UInt64 = 0

    private var statusMenuItem: NSMenuItem!
    private var gesturesToggleItem: NSMenuItem!
    private var reverseScrollToggleItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var openConfigItem: NSMenuItem!
    private var reloadConfigItem: NSMenuItem!
    private var viewLogsItem: NSMenuItem!
    private var hideIconItem: NSMenuItem!
    private var quitItem: NSMenuItem!

    public init(
        engine: FlickdEngineControlling,
        loginItem: LoginItemControlling,
        accessibility: AccessibilityControlling,
        workspace: WorkspaceOpening = SystemWorkspaceOpener(),
        localizer: Localizer = Localizer(),
        logger: Logger = .shared,
        showImmediately: Bool = true,
        onLoginItemError: ((Bool, Error) -> Void)? = nil,
        onQuit: @escaping () -> Void = { NSApp.terminate(nil) }
    ) {
        self.engine = engine
        self.loginItem = loginItem
        self.accessibility = accessibility
        self.workspace = workspace
        self.localizer = localizer
        self.logger = logger
        self.onLoginItemError = onLoginItemError
        self.onQuit = onQuit
        self.menu = NSMenu(title: "Flickd")

        super.init()

        self.menu.autoenablesItems = false
        self.menu.delegate = self
        buildMenuItems()

        if engine.onStatusChanged == nil {
            engine.onStatusChanged = { [weak self] snapshot in
                self?.applyStatus(snapshot)
            }
        }

        if showImmediately {
            showStatusItem()
        }

        applyStatus(engine.currentStatus)
    }

    private func buildMenuItems() {
        // 1. Status line
        statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusMenuItem.tag = StatusBarMenuItemTag.status.rawValue
        statusMenuItem.target = self
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        // 2. Enable/disable trackpad gestures & reverse mouse scroll
        gesturesToggleItem = NSMenuItem(
            title: localizer.string(forKey: "menu.enable_gestures"),
            action: #selector(toggleGesturesAction(_:)),
            keyEquivalent: ""
        )
        gesturesToggleItem.tag = StatusBarMenuItemTag.gesturesToggle.rawValue
        gesturesToggleItem.target = self
        menu.addItem(gesturesToggleItem)

        reverseScrollToggleItem = NSMenuItem(
            title: localizer.string(forKey: "menu.reverse_scroll"),
            action: #selector(toggleReverseScrollAction(_:)),
            keyEquivalent: ""
        )
        reverseScrollToggleItem.tag = StatusBarMenuItemTag.reverseScrollToggle.rawValue
        reverseScrollToggleItem.target = self
        menu.addItem(reverseScrollToggleItem)

        menu.addItem(.separator())

        // 3. Launch at Login (SMAppService)
        launchAtLoginItem = NSMenuItem(
            title: localizer.string(forKey: "menu.launch_at_login"),
            action: #selector(toggleLaunchAtLoginAction(_:)),
            keyEquivalent: ""
        )
        launchAtLoginItem.tag = StatusBarMenuItemTag.launchAtLogin.rawValue
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        // 4. Config & Logs actions
        openConfigItem = NSMenuItem(
            title: localizer.string(forKey: "menu.open_config"),
            action: #selector(openConfigAction(_:)),
            keyEquivalent: ""
        )
        openConfigItem.tag = StatusBarMenuItemTag.openConfig.rawValue
        openConfigItem.target = self
        menu.addItem(openConfigItem)

        reloadConfigItem = NSMenuItem(
            title: localizer.string(forKey: "menu.reload_config"),
            action: #selector(reloadConfigAction(_:)),
            keyEquivalent: ""
        )
        reloadConfigItem.tag = StatusBarMenuItemTag.reloadConfig.rawValue
        reloadConfigItem.target = self
        menu.addItem(reloadConfigItem)

        viewLogsItem = NSMenuItem(
            title: localizer.string(forKey: "menu.view_logs"),
            action: #selector(viewLogsAction(_:)),
            keyEquivalent: ""
        )
        viewLogsItem.tag = StatusBarMenuItemTag.viewLogs.rawValue
        viewLogsItem.target = self
        menu.addItem(viewLogsItem)

        menu.addItem(.separator())

        // 5. Hide Menu Bar Icon
        hideIconItem = NSMenuItem(
            title: localizer.string(forKey: "menu.hide_icon"),
            action: #selector(hideStatusItemAction(_:)),
            keyEquivalent: ""
        )
        hideIconItem.tag = StatusBarMenuItemTag.hideIcon.rawValue
        hideIconItem.target = self
        menu.addItem(hideIconItem)

        // 6. Quit Flickd
        quitItem = NSMenuItem(
            title: localizer.string(forKey: "menu.quit"),
            action: #selector(quitAction(_:)),
            keyEquivalent: "q"
        )
        quitItem.tag = StatusBarMenuItemTag.quit.rawValue
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Status Item Visibility

    private func nextStatusGeneration() -> UInt64 {
        os_unfair_lock_lock(&generationLock)
        defer { os_unfair_lock_unlock(&generationLock) }
        statusGeneration &+= 1
        return statusGeneration
    }

    private func currentStatusGeneration() -> UInt64 {
        os_unfair_lock_lock(&generationLock)
        defer { os_unfair_lock_unlock(&generationLock) }
        return statusGeneration
    }

    private func nextVisibilityGeneration() -> UInt64 {
        os_unfair_lock_lock(&generationLock)
        defer { os_unfair_lock_unlock(&generationLock) }
        visibilityGeneration &+= 1
        return visibilityGeneration
    }

    private func currentVisibilityGeneration() -> UInt64 {
        os_unfair_lock_lock(&generationLock)
        defer { os_unfair_lock_unlock(&generationLock) }
        return visibilityGeneration
    }

    public func showStatusItem() {
        let gen = nextVisibilityGeneration()
        if Thread.isMainThread {
            showStatusItemOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard gen == self.currentVisibilityGeneration() else { return }
                self.showStatusItemOnMain()
            }
        }
    }

    private func showStatusItemOnMain() {
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.menu = menu
            statusItem = item
        }
        applyStatus(engine.currentStatus)
    }

    public func hideStatusItem() {
        let gen = nextVisibilityGeneration()
        if Thread.isMainThread {
            hideStatusItemOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard gen == self.currentVisibilityGeneration() else { return }
                self.hideStatusItemOnMain()
            }
        }
    }

    private func hideStatusItemOnMain() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - NSMenuDelegate

    public func menuWillOpen(_ menu: NSMenu) {
        engine.refreshStatus()
        applyStatus(engine.currentStatus)
    }

    // MARK: - Status Synchronization

    public func applyStatus(_ status: EngineStatusSnapshot) {
        let gen = nextStatusGeneration()
        if Thread.isMainThread {
            applyStatusOnMain(status)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard gen == self.currentStatusGeneration() else { return }
                self.applyStatusOnMain(status)
            }
        }
    }

    private func applyStatusOnMain(_ status: EngineStatusSnapshot) {
        // Item 1: Status line or Accessibility warning alert
        if !status.accessibilityTrusted {
            let warningTitle = localizer.string(forKey: "status.ax_missing")
            statusMenuItem.isEnabled = true
            statusMenuItem.target = self
            statusMenuItem.action = #selector(openAccessibilitySettingsAction(_:))
            statusMenuItem.attributedTitle = NSAttributedString(
                string: warningTitle,
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.menuFont(ofSize: 0),
                ]
            )
            statusMenuItem.image = Self.makeWarningSymbolImage()
        } else {
            let runningTitle = status.isRunning
                ? localizer.statusRunning(trackpadCount: status.connectedTrackpadCount)
                : localizer.string(forKey: "status.stopped")
            statusMenuItem.isEnabled = false
            statusMenuItem.action = nil
            statusMenuItem.image = nil
            statusMenuItem.attributedTitle = nil
            statusMenuItem.title = runningTitle
        }

        // Item 2 & 3: Input toggles
        gesturesToggleItem.title = localizer.string(forKey: "menu.enable_gestures")
        gesturesToggleItem.state = status.gesturesEnabled ? .on : .off

        reverseScrollToggleItem.title = localizer.string(forKey: "menu.reverse_scroll")
        reverseScrollToggleItem.state = status.reverseMouseScroll ? .on : .off

        // Item 4: Launch at Login
        switch status.loginItemStatus {
        case .enabled:
            launchAtLoginItem.title = localizer.string(forKey: "menu.launch_at_login")
            launchAtLoginItem.state = .on
            launchAtLoginItem.isEnabled = true
        case .requiresApproval:
            launchAtLoginItem.title = localizer.string(forKey: "menu.launch_at_login.approval")
            launchAtLoginItem.state = .off
            launchAtLoginItem.isEnabled = true
        case .notRegistered:
            launchAtLoginItem.title = localizer.string(forKey: "menu.launch_at_login")
            launchAtLoginItem.state = .off
            launchAtLoginItem.isEnabled = true
        case .notFound:
            launchAtLoginItem.title = localizer.string(forKey: "menu.launch_at_login.unavailable")
            launchAtLoginItem.state = .off
            launchAtLoginItem.isEnabled = false
        }

        // Items 5..9: Static localized titles
        openConfigItem.title = localizer.string(forKey: "menu.open_config")
        reloadConfigItem.title = localizer.string(forKey: "menu.reload_config")
        viewLogsItem.title = localizer.string(forKey: "menu.view_logs")
        hideIconItem.title = localizer.string(forKey: "menu.hide_icon")
        quitItem.title = localizer.string(forKey: "menu.quit")

        // Status bar button icon & tooltip
        if let button = statusItem?.button {
            button.image = Self.makeMenuBarIcon(accessibilityTrusted: status.accessibilityTrusted)
            button.toolTip = localizer.string(
                forKey: status.accessibilityTrusted ? "tooltip.normal" : "tooltip.ax_missing"
            )
        }
    }

    // MARK: - Actions

    @objc private func openAccessibilitySettingsAction(_ sender: Any?) {
        accessibility.openAccessibilitySettings()
    }

    @objc private func toggleGesturesAction(_ sender: Any?) {
        let next = !engine.currentStatus.gesturesEnabled
        engine.setGesturesEnabled(next)
        applyStatus(engine.currentStatus)
    }

    @objc private func toggleReverseScrollAction(_ sender: Any?) {
        let next = !engine.currentStatus.reverseMouseScroll
        engine.setReverseMouseScroll(next)
        applyStatus(engine.currentStatus)
    }

    @objc private func toggleLaunchAtLoginAction(_ sender: Any?) {
        let current = loginItem.status
        switch current {
        case .notFound:
            return
        case .requiresApproval:
            loginItem.openLoginItemsSettings()
        case .enabled, .notRegistered:
            let targetEnabled = (current != .enabled)
            do {
                let updated = try loginItem.setEnabled(targetEnabled)
                if updated == .requiresApproval {
                    loginItem.openLoginItemsSettings()
                }
            } catch {
                let nsErr = error as NSError
                logger.error("Failed to update Launch at Login (\(targetEnabled)): \(nsErr.domain) (\(nsErr.code)) \(nsErr.localizedDescription)")
                if let errorHandler = onLoginItemError {
                    errorHandler(targetEnabled, error)
                } else {
                    presentLoginItemErrorAlert(error: nsErr)
                }
            }
        }
        engine.refreshStatus()
        applyStatus(engine.currentStatus)
    }

    private func presentLoginItemErrorAlert(error: NSError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localizer.string(forKey: "alert.login_item_failed.title")
        let detail = "\(error.localizedDescription) [\(error.domain): \(error.code)]"
        alert.informativeText = localizer.formatted("alert.login_item_failed.message", detail)
        alert.addButton(withTitle: localizer.string(forKey: "alert.login_item_failed.open_settings"))
        alert.addButton(withTitle: localizer.string(forKey: "alert.ok"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            loginItem.openLoginItemsSettings()
        }
    }

    @objc private func openConfigAction(_ sender: Any?) {
        let store = ConfigStore(filePath: engine.configFilePath, logger: logger)
        _ = store.ensureFileExists(defaultConfig: .defaultConfig)
        _ = workspace.openFile(atPath: engine.configFilePath)
    }

    @objc private func reloadConfigAction(_ sender: Any?) {
        engine.reloadConfig()
        applyStatus(engine.currentStatus)
    }

    @objc private func viewLogsAction(_ sender: Any?) {
        let path = engine.logFilePath
        if path == Logger.shared.logFilePath {
            Logger.shared.ensureLogFileExists()
        } else {
            Logger(logFilePath: path).ensureLogFileExists()
        }
        _ = workspace.openFile(atPath: path)
    }

    @objc private func hideStatusItemAction(_ sender: Any?) {
        hideStatusItem()
    }

    @objc private func quitAction(_ sender: Any?) {
        engine.shutdown()
        onQuit()
    }

    // MARK: - Programmatic Menu Bar Glyph

    public static func makeMenuBarIcon(accessibilityTrusted: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let strokeColor: NSColor = accessibilityTrusted ? .black : .labelColor
            strokeColor.setStroke()

            // Three parallel slanted finger-swipe strokes
            let xOffsets: [CGFloat] = [4.0, 8.5, 13.0]
            for (idx, baseX) in xOffsets.enumerated() {
                let yShift = CGFloat(idx == 1 ? 1.0 : 0.0)
                let path = NSBezierPath()
                path.lineWidth = 1.7
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: baseX - 0.8, y: 4.0 + yShift))
                path.line(to: NSPoint(x: baseX + 1.4, y: 12.2 + yShift))
                path.stroke()
            }

            // Directional swipe chevron cap across top
            let arrow = NSBezierPath()
            arrow.lineWidth = 1.5
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.move(to: NSPoint(x: 11.8, y: 14.3))
            arrow.line(to: NSPoint(x: 14.6, y: 13.6))
            arrow.line(to: NSPoint(x: 13.8, y: 10.8))
            arrow.stroke()

            if !accessibilityTrusted {
                // Distinct orange warning badge in bottom-right corner
                let badgeRect = NSRect(x: rect.maxX - 7.5, y: 1.0, width: 7.0, height: 7.0)
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: badgeRect).fill()

                NSColor.white.setStroke()
                let excl = NSBezierPath()
                excl.lineWidth = 1.1
                excl.lineCapStyle = .round
                excl.move(to: NSPoint(x: badgeRect.midX, y: badgeRect.maxY - 1.7))
                excl.line(to: NSPoint(x: badgeRect.midX, y: badgeRect.minY + 2.9))
                excl.stroke()

                NSColor.white.setFill()
                NSBezierPath(
                    ovalIn: NSRect(x: badgeRect.midX - 0.6, y: badgeRect.minY + 1.1, width: 1.2, height: 1.2)
                ).fill()
            }

            return true
        }
        image.isTemplate = accessibilityTrusted
        return image
    }

    private static func makeWarningSymbolImage() -> NSImage? {
        guard let base = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: nil
        ) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [.systemOrange])
        return base.withSymbolConfiguration(config) ?? base
    }
}
