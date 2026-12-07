import AppKit
import Foundation

// MARK: - CLI Arguments

private struct CLIOptions {
    var headless = false
    var debug = false
    var promptAccessibility = false
    var customConfigPath: String? = nil
    var showHelp = false
}

private func parseCLIOptions() -> CLIOptions {
    var options = CLIOptions()
    var args = CommandLine.arguments.dropFirst()
    while let arg = args.popFirst() {
        switch arg {
        case "--headless":
            options.headless = true
        case "--debug", "-d":
            options.debug = true
        case "--prompt-accessibility":
            options.promptAccessibility = true
        case "--config", "-c":
            if let path = args.popFirst() {
                options.customConfigPath = path
            }
        case "--help", "-h":
            options.showHelp = true
        default:
            break
        }
    }
    return options
}

private func printUsage() {
    print("""
    flickd - Ultra-lightweight macOS 3-finger swipe & mouse scroll-reverser

    Usage: flickd [--headless] [--debug] [--prompt-accessibility] [--config <path>] [--help]
      --headless              Run in background without a menu bar icon
      -d, --debug             Enable verbose debug logging
      --prompt-accessibility  Prompt for Accessibility permission on startup
      -c, --config <path>     Use a custom config file (default: ~/.config/flickd/config.json)
      -h, --help              Show this help message and exit

    Config: ~/.config/flickd/config.json (send SIGHUP to reload)
    Logs:   ~/Library/Logs/flickd.log
    """)
}

// MARK: - Application Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let headless: Bool
    private let promptAccessibility: Bool
    private let customConfigPath: String?
    private let instanceLock: InstanceLock

    private let engine: FlickdEngine
    private let workspace: SystemWorkspaceOpener
    private let loginItem: SMAppServiceLoginItemController
    private let accessibility: SystemAccessibilityController
    private let localizer: Localizer
    private let reopenNotifier: ReopenNotifier

    private var statusBarController: StatusBarController?
    private var terminationSignals: [DispatchSourceSignal] = []

    init(
        headless: Bool,
        promptAccessibility: Bool,
        customConfigPath: String?,
        instanceLock: InstanceLock
    ) {
        self.headless = headless
        self.promptAccessibility = promptAccessibility
        self.customConfigPath = customConfigPath
        self.instanceLock = instanceLock
        self.engine = FlickdEngine.shared
        self.workspace = SystemWorkspaceOpener()
        self.loginItem = SMAppServiceLoginItemController(workspace: workspace)
        self.accessibility = SystemAccessibilityController(workspace: workspace)
        self.localizer = Localizer()
        self.reopenNotifier = ReopenNotifier()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        reopenNotifier.observeReopenNotifications { [weak self] in
            self?.onReopenWakeup()
        }

        installTerminationSignalHandlers()

        if !headless {
            ensureStatusBarController()
            statusBarController?.showStatusItem()
        }

        engine.start(
            promptAccessibility: promptAccessibility,
            configPath: customConfigPath,
            loginItem: loginItem,
            accessibility: accessibility
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        onReopenWakeup()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        for src in terminationSignals {
            src.cancel()
        }
        terminationSignals.removeAll()

        if engine.currentStatus.isRunning {
            engine.shutdown()
        }
        reopenNotifier.stopObserving()
        instanceLock.release()
    }

    private func ensureStatusBarController() {
        if statusBarController == nil {
            statusBarController = StatusBarController(
                engine: engine,
                loginItem: loginItem,
                accessibility: accessibility,
                workspace: workspace,
                localizer: localizer,
                showImmediately: false,
                onQuit: { NSApp.terminate(nil) }
            )
        }
        engine.onStatusChanged = { [weak self] status in
            self?.statusBarController?.applyStatus(status)
        }
    }

    private func onReopenWakeup() {
        let wakeup = {
            NSApp.setActivationPolicy(.accessory)
            self.ensureStatusBarController()
            self.statusBarController?.showStatusItem()
        }
        if Thread.isMainThread {
            wakeup()
        } else {
            DispatchQueue.main.async(execute: wakeup)
        }
    }

    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                NSApp.terminate(nil)
            }
            src.resume()
            terminationSignals.append(src)
        }
    }
}

// MARK: - Strict Entrypoint Order

private let cliOptions = parseCLIOptions()

if cliOptions.showHelp {
    printUsage()
    exit(0)
}

if cliOptions.debug {
    debugMode = true
}

if let customPath = cliOptions.customConfigPath {
    configPath = customPath
}

private let instanceLock = InstanceLock()
guard instanceLock.acquire() else {
    if cliOptions.headless {
        logInfo("Another flickd instance is already running; exiting.")
    } else {
        ReopenNotifier().postReopenNotification()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    exit(0)
}

private let app = NSApplication.shared
app.setActivationPolicy(cliOptions.headless ? .prohibited : .accessory)

private let appDelegate = AppDelegate(
    headless: cliOptions.headless,
    promptAccessibility: !cliOptions.headless || cliOptions.promptAccessibility,
    customConfigPath: cliOptions.customConfigPath,
    instanceLock: instanceLock
)
app.delegate = appDelegate

withExtendedLifetime((instanceLock, appDelegate)) {
    app.run()
}
