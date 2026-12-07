import AppKit
import Darwin
import Foundation
import ServiceManagement

public enum AppBundleForwardFlowTests {
    public static func registerCLIHostTests(in runner: TestRunner) {
        runner.register("AppBundleForwardFlowTests.packagedAppBundleStructureCodeSignPlistIconAndLocalizations") {
            try testPackagedAppBundleIntegrity()
        }
        runner.register("AppBundleForwardFlowTests.cliHelpAndMissingConfigArgumentError") {
            try testCLIHelpAndInvalidArgs()
        }
        runner.register("AppBundleForwardFlowTests.multiProcessLifecycleSIGHUPReloadSingleInstanceReopenWakeupAndSIGTERM") {
            try testMultiProcessLifecycleAndReopenWakeup()
        }
        runner.register("AppBundleForwardFlowTests.unregisterLoginItemCLIOnIsolatedClonedAppBundle") {
            try testUnregisterLoginItemCLIOnIsolatedClonedBundle()
        }
        runner.register("AppBundleForwardFlowTests.installScriptFreshInstallLegacyMigrationAndSafeUninstall") {
            try testInstallScriptFreshInstallMigrationAndSafeUninstall()
        }
    }

    public static func registerInBundleTests(in runner: TestRunner) {
        runner.register("BundledAppInProcessTests.realBundleIdentityIconAndLocalizedStringsFromAppResources") {
            try testInBundleIdentityIconAndLocalizations()
        }
        runner.register("BundledAppInProcessTests.realSMAppServiceAndStatusBarMenuInFreshAppBundle") {
            try testInBundleRealSMAppServiceAndStatusBarMenu()
        }
        runner.register("BundledAppInProcessTests.realSMAppServiceUnregisterIsIdempotentWhenNotRegistered") {
            try testInBundleRealSMAppServiceIdempotentUnregister()
        }
        if ProcessInfo.processInfo.environment["FLICKD_TEST_LIVE_SMAPPSERVICE"] == "1" {
            runner.register("BundledAppInProcessTests.realSMAppServiceRegisterAndUnregisterRoundtrip") {
                try testInBundleRealSMAppServiceRegisterAndUnregisterRoundtrip()
            }
        } else {
            print("Note: Set FLICKD_TEST_LIVE_SMAPPSERVICE=1 to also run the live SMAppService register/unregister roundtrip test.")
        }
    }

    // MARK: - Helpers

    private static func resolveAppBundleURL() throws -> URL {
        if let envPath = ProcessInfo.processInfo.environment["FLICKD_TEST_APP_PATH"], !envPath.isEmpty {
            let url = URL(fileURLWithPath: envPath, isDirectory: true)
            try assertTrue(FileManager.default.fileExists(atPath: url.path), "FLICKD_TEST_APP_PATH does not exist: \(url.path)")
            return url
        }
        let fm = FileManager.default
        let cwdApp = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("build/Flickd.app", isDirectory: true)
        if fm.fileExists(atPath: cwdApp.path) {
            return cwdApp
        }
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fallbackApp = repoRoot.appendingPathComponent("build/Flickd.app", isDirectory: true)
        if fm.fileExists(atPath: fallbackApp.path) {
            return fallbackApp
        }
        try failTest("Could not locate built build/Flickd.app (run `make bundle` or `make test`)")
    }

    private struct ProcessOutput {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runSync(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: Double = 10.0
    ) throws -> ProcessOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let env = environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in env {
                merged[k] = v
            }
            proc.environment = merged
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            try failTest("Process timed out after \(timeout)s: \(executable) \(arguments.joined(separator: " "))")
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return ProcessOutput(
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private static func waitUntil(timeout: Double, interval: Double = 0.03, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: interval)
        }
        return condition()
    }

    private static func readFileString(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func menuItem(_ tag: StatusBarMenuItemTag, in menu: NSMenu) throws -> NSMenuItem {
        for item in menu.items where item.tag == tag.rawValue {
            return item
        }
        try failTest("Missing menu item for tag \(tag)")
    }

    // MARK: - CLI Host Tests Against Real build/Flickd.app

    private static func testPackagedAppBundleIntegrity() throws {
        let appURL = try resolveAppBundleURL()
        let fm = FileManager.default

        let execURL = appURL.appendingPathComponent("Contents/MacOS/flickd")
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let iconURL = appURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        let enStringsURL = appURL.appendingPathComponent("Contents/Resources/en.lproj/Localizable.strings")
        let zhStringsURL = appURL.appendingPathComponent("Contents/Resources/zh-Hans.lproj/Localizable.strings")

        try assertTrue(fm.isExecutableFile(atPath: execURL.path), "App executable must exist and be executable")
        try assertTrue(fm.fileExists(atPath: plistURL.path), "Contents/Info.plist must exist")
        try assertTrue(fm.fileExists(atPath: iconURL.path), "Contents/Resources/AppIcon.icns must exist")
        try assertTrue(fm.fileExists(atPath: enStringsURL.path), "en.lproj/Localizable.strings must exist in app bundle")
        try assertTrue(fm.fileExists(atPath: zhStringsURL.path), "zh-Hans.lproj/Localizable.strings must exist in app bundle")

        // Verify Info.plist structure & core macOS keys
        let plistLint = try runSync(executable: "/usr/bin/plutil", arguments: ["-lint", plistURL.path])
        try assertEqual(plistLint.exitCode, 0, "Info.plist lint failed: \(plistLint.stderr)")

        let plistData = try Data(contentsOf: plistURL)
        let parsedPlist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        let plistObj = try assertNotNil(parsedPlist)
        try assertEqual(plistObj["CFBundleIdentifier"] as? String, "com.asisacy.flickd")
        try assertEqual(plistObj["CFBundleExecutable"] as? String, "flickd")
        try assertEqual(plistObj["CFBundleIconFile"] as? String, "AppIcon")
        try assertEqual(plistObj["LSUIElement"] as? Bool, true)

        // Verify AppIcon.icns loads as a valid NSImage
        let iconImg = try assertNotNil(NSImage(contentsOfFile: iconURL.path), "AppIcon.icns must load as a valid NSImage")
        try assertFalse(iconImg.representations.isEmpty, "AppIcon.icns must contain image representations")

        // Verify Bundle & Localizer load directly from the packaged Flickd.app
        let appBundle = try assertNotNil(Bundle(path: appURL.path), "Bundle(path:) must load build/Flickd.app")
        try assertEqual(appBundle.bundleIdentifier, "com.asisacy.flickd")
        let enLoc = Localizer(preferredLanguages: ["en-US"], bundle: appBundle)
        let zhLoc = Localizer(preferredLanguages: ["zh-Hans-CN"], bundle: appBundle)
        try assertEqual(enLoc.string(forKey: "menu.launch_at_login"), "Launch at Login")
        try assertEqual(zhLoc.string(forKey: "menu.launch_at_login"), "登录时启动")

        // Verify deep strict code signature on packaged Flickd.app
        let signVerify = try runSync(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        try assertEqual(signVerify.exitCode, 0, "codesign --verify failed: \(signVerify.stderr)")
    }

    private static func testCLIHelpAndInvalidArgs() throws {
        let appURL = try resolveAppBundleURL()
        let execPath = appURL.appendingPathComponent("Contents/MacOS/flickd").path

        let helpOut = try runSync(executable: execPath, arguments: ["--help"])
        try assertEqual(helpOut.exitCode, 0, "--help must exit 0")
        try assertTrue(helpOut.stdout.contains("--headless"))
        try assertTrue(helpOut.stdout.contains("--config"))
        try assertTrue(helpOut.stdout.contains("--unregister-login-item"))

        let missingCfgOut = try runSync(executable: execPath, arguments: ["--config"])
        try assertEqual(missingCfgOut.exitCode, 2, "--config without path argument must exit 2")
        try assertTrue(missingCfgOut.stderr.contains("Missing path argument"))

        let flagAsCfgOut = try runSync(executable: execPath, arguments: ["--config", "--headless"])
        try assertEqual(flagAsCfgOut.exitCode, 2, "--config followed by another flag must exit 2 instead of creating a file named --headless")
        try assertTrue(flagAsCfgOut.stderr.contains("Missing path argument"))

        // Unwritable instance lock path (parent is an existing regular file) must fail with exit 1, NOT exit 0
        let dir = try makeTempDir("flickd-badlock")
        defer { try? FileManager.default.removeItem(at: dir) }
        let blockingFile = dir.appendingPathComponent("blocker")
        try "not-a-directory".write(to: blockingFile, atomically: true, encoding: .utf8)
        let badLockOut = try runSync(
            executable: execPath,
            arguments: ["--headless"],
            environment: [
                "FLICKD_LOCK_PATH": blockingFile.appendingPathComponent("instance.lock").path,
                "FLICKD_LOG_PATH": dir.appendingPathComponent("flickd.log").path,
            ]
        )
        try assertEqual(badLockOut.exitCode, 1, "Unwritable instance lock path must exit 1 instead of pretending another instance is running")
        try assertTrue(badLockOut.stderr.contains("Error:"), "Unwritable instance lock must print error to stderr")
    }

    private static func testMultiProcessLifecycleAndReopenWakeup() throws {
        let appURL = try resolveAppBundleURL()
        let execPath = appURL.appendingPathComponent("Contents/MacOS/flickd").path

        let dir = try makeTempDir("flickd-e2e-proc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfgURL = dir.appendingPathComponent("config.json")
        let logURL = dir.appendingPathComponent("flickd.log")
        let lockURL = dir.appendingPathComponent("instance.lock")
        let notifName = "com.asisacy.flickd.e2e.reopen.\(UUID().uuidString)"

        let isolatedEnv: [String: String] = [
            "FLICKD_LOG_PATH": logURL.path,
            "FLICKD_LOCK_PATH": lockURL.path,
            "FLICKD_REOPEN_NOTIFICATION": notifName,
        ]

        // 1. Launch primary headless instance from the REAL packaged Flickd.app
        let primary = Process()
        primary.executableURL = URL(fileURLWithPath: execPath)
        primary.arguments = ["--headless", "--debug", "--config", cfgURL.path]
        var primaryEnv = ProcessInfo.processInfo.environment
        for (k, v) in isolatedEnv { primaryEnv[k] = v }
        primary.environment = primaryEnv
        primary.standardOutput = FileHandle.nullDevice
        primary.standardError = FileHandle.nullDevice

        try primary.run()
        defer {
            if primary.isRunning {
                primary.terminate()
                _ = waitUntil(timeout: 2.0) { !primary.isRunning }
                if primary.isRunning {
                    kill(primary.processIdentifier, SIGKILL)
                }
            }
        }

        let started = waitUntil(timeout: 5.0) {
            readFileString(logURL).contains("flickd started (PID \(primary.processIdentifier))")
        }
        try assertTrue(started, "Primary Flickd.app process failed to start; log:\n\(readFileString(logURL))")
        try assertTrue(FileManager.default.fileExists(atPath: cfgURL.path), "Primary process must create default config.json")
        let lockContents = readFileString(lockURL).trimmingCharacters(in: .whitespacesAndNewlines)
        try assertEqual(lockContents, "\(primary.processIdentifier)", "InstanceLock file must contain running PID")

        // 2. Real SIGHUP hot config reload
        let modifiedConfig = """
        {
          "gesturesEnabled": false,
          "reverseMouseScroll": false,
          "apps": {
            "com.example.ReloadedApp": {
              "up": { "key": "t", "modifiers": ["cmd"] }
            }
          }
        }
        """
        try modifiedConfig.write(to: cfgURL, atomically: true, encoding: .utf8)
        kill(primary.processIdentifier, SIGHUP)

        let reloaded = waitUntil(timeout: 4.0) {
            let log = readFileString(logURL)
            return log.contains("Received SIGHUP; reloading config")
                && log.contains("gesturesEnabled=false, reverseMouseScroll=false, apps=com.example.ReloadedApp")
        }
        try assertTrue(reloaded, "Primary process must reload config on SIGHUP; log:\n\(readFileString(logURL))")

        // 3. Second --headless instance must detect single-instance lock, log, and exit 0
        let dupHeadless = try runSync(
            executable: execPath,
            arguments: ["--headless", "--config", cfgURL.path],
            environment: isolatedEnv,
            timeout: 5.0
        )
        try assertEqual(dupHeadless.exitCode, 0, "Duplicate headless instance must exit cleanly with 0")
        try assertTrue(
            dupHeadless.stderr.contains("Another flickd instance is already running")
                || readFileString(logURL).contains("Another flickd instance is already running"),
            "Duplicate headless instance must log single-instance exit"
        )
        try assertTrue(primary.isRunning, "Primary instance must stay running after duplicate headless exit")

        // 4. Second GUI launch (no --headless) must post real cross-process Darwin notification -> wake primary instance
        let dupGUI = try runSync(
            executable: execPath,
            arguments: ["--config", cfgURL.path],
            environment: isolatedEnv,
            timeout: 5.0
        )
        try assertEqual(dupGUI.exitCode, 0, "Duplicate GUI launch must signal reopen and exit 0")

        let wokeUp = waitUntil(timeout: 4.0) {
            readFileString(logURL).contains("Received reopen wakeup; showing menu bar icon")
        }
        try assertTrue(wokeUp, "Primary instance must receive cross-process reopen Darwin notification; log:\n\(readFileString(logURL))")

        // 5. Real SIGTERM clean shutdown releases InstanceLock
        kill(primary.processIdentifier, SIGTERM)
        let exited = waitUntil(timeout: 4.0) { !primary.isRunning }
        try assertTrue(exited, "Primary process must exit cleanly on SIGTERM")
        try assertEqual(primary.terminationStatus, 0, "SIGTERM clean shutdown must exit with status 0")
        try assertTrue(
            readFileString(logURL).contains("flickd shut down cleanly"),
            "SIGTERM shutdown must log clean shutdown"
        )

        // Lock must now be immediately acquirable
        let postShutdownLock = InstanceLock(lockPath: lockURL.path)
        try assertTrue(postShutdownLock.acquire(), "InstanceLock must be released after SIGTERM shutdown")
        postShutdownLock.release()
    }

    private static func resolveRepoRoot() throws -> URL {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        if fm.fileExists(atPath: cwd.appendingPathComponent("install.sh").path) {
            return cwd
        }
        let fromFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        if fm.fileExists(atPath: fromFile.appendingPathComponent("install.sh").path) {
            return fromFile
        }
        try failTest("Could not locate repository root containing install.sh")
    }

    private static func cloneAppBundleWithIsolatedID(
        from sourceAppURL: URL,
        to destAppURL: URL,
        bundleID: String
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destAppURL.path) {
            try fm.removeItem(at: destAppURL)
        }
        try fm.copyItem(at: sourceAppURL, to: destAppURL)
        let plistPath = destAppURL.appendingPathComponent("Contents/Info.plist").path
        let pl = try runSync(executable: "/usr/bin/plutil", arguments: ["-replace", "CFBundleIdentifier", "-string", bundleID, plistPath])
        try assertEqual(pl.exitCode, 0, "Failed to rewrite CFBundleIdentifier: \(pl.stderr)")
        let cs = try runSync(executable: "/usr/bin/codesign", arguments: ["--force", "--sign", "-", "--identifier", bundleID, destAppURL.path])
        try assertEqual(cs.exitCode, 0, "Failed to ad-hoc sign cloned bundle: \(cs.stderr)")
    }

    private static func testUnregisterLoginItemCLIOnIsolatedClonedBundle() throws {
        let appURL = try resolveAppBundleURL()
        let dir = try makeTempDir("flickd-unreg-cli")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Clone with isolated bundle ID so we exercise the real production binary's
        // --unregister-login-item path without touching any real com.asisacy.flickd login item.
        let clonedApp = dir.appendingPathComponent("Flickd.app", isDirectory: true)
        let testBundleID = "com.asisacy.flickd.e2e-unreg-test"
        try cloneAppBundleWithIsolatedID(from: appURL, to: clonedApp, bundleID: testBundleID)

        let out = try runSync(
            executable: clonedApp.appendingPathComponent("Contents/MacOS/flickd").path,
            arguments: ["--unregister-login-item"],
            timeout: 5.0
        )
        try assertEqual(out.exitCode, 0, "--unregister-login-item on unregistered isolated .app must exit 0; stderr=\(out.stderr)")
    }

    private static func testInstallScriptFreshInstallMigrationAndSafeUninstall() throws {
        let appURL = try resolveAppBundleURL()
        let repoRoot = try resolveRepoRoot()
        let dir = try makeTempDir("flickd-install-e2e")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Stage a release-like local directory containing install.sh, config.example.json, and an isolated-ID Flickd.app
        let stageDir = dir.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let stagedScript = stageDir.appendingPathComponent("install.sh")
        let stagedExample = stageDir.appendingPathComponent("config.example.json")
        let stagedApp = stageDir.appendingPathComponent("Flickd.app", isDirectory: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("install.sh"), to: stagedScript)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("config.example.json"), to: stagedExample)
        try cloneAppBundleWithIsolatedID(from: appURL, to: stagedApp, bundleID: "com.asisacy.flickd.e2e-install-test")

        let targetApp = dir.appendingPathComponent("Applications/Flickd.app", isDirectory: true)
        let legacyApp = dir.appendingPathComponent("UserApps/Flickd.app", isDirectory: true)
        let legacyPlist = dir.appendingPathComponent("LaunchAgents/com.asisacy.flickd.plist")
        let configDir = dir.appendingPathComponent("config", isDirectory: true)
        let logDir = dir.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: targetApp.deletingLastPathComponent(), withIntermediateDirectories: true)

        let env: [String: String] = [
            "FLICKD_APP_DIR": targetApp.path,
            "FLICKD_LEGACY_APP_DIR": legacyApp.path,
            "FLICKD_LEGACY_PLIST": legacyPlist.path,
            "FLICKD_CONFIG_DIR": configDir.path,
            "FLICKD_LOG_DIR": logDir.path,
            "FLICKD_SKIP_LAUNCH": "1",
            "FLICKD_SKIP_PKILL": "1",
        ]

        // 1. Fresh local install creates signed Flickd.app & default config.json
        let fresh = try runSync(executable: "/bin/bash", arguments: [stagedScript.path], environment: env, timeout: 10.0)
        try assertEqual(fresh.exitCode, 0, "Fresh install.sh failed: \(fresh.stderr)\n\(fresh.stdout)")
        try assertTrue(FileManager.default.fileExists(atPath: targetApp.appendingPathComponent("Contents/MacOS/flickd").path))
        let verify = try runSync(executable: "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", targetApp.path])
        try assertEqual(verify.exitCode, 0, "Installed Flickd.app must pass strict codesign verification")

        let cfgURL = configDir.appendingPathComponent("config.json")
        try assertTrue(FileManager.default.fileExists(atPath: cfgURL.path), "Fresh install must create config.json")
        let installedCfg = try JSONDecoder().decode(Config.self, from: Data(contentsOf: cfgURL))
        try assertEqual(installedCfg, Config.defaultConfig)

        // 2. Upgrade + legacy migration removes legacy app & plist while preserving custom config.json
        try FileManager.default.createDirectory(at: legacyApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyPlist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "<plist/>".write(to: legacyPlist, atomically: true, encoding: .utf8)
        let customConfig = "{\"reverseMouseScroll\": false, \"apps\": {}}"
        try customConfig.write(to: cfgURL, atomically: true, encoding: .utf8)

        let upgrade = try runSync(executable: "/bin/bash", arguments: [stagedScript.path], environment: env, timeout: 10.0)
        try assertEqual(upgrade.exitCode, 0, "Upgrade install.sh failed: \(upgrade.stderr)")
        try assertFalse(FileManager.default.fileExists(atPath: legacyApp.path), "Upgrade must remove legacy ~/Applications/Flickd.app")
        try assertFalse(FileManager.default.fileExists(atPath: legacyPlist.path), "Upgrade must remove legacy LaunchAgent plist")
        let cfgAfterUpgrade = try String(contentsOf: cfgURL, encoding: .utf8)
        try assertEqual(cfgAfterUpgrade, customConfig, "Upgrade must preserve existing config.json")

        // 3. Uninstall removes installed app bundle and preserves config.json
        let uninstall = try runSync(executable: "/bin/bash", arguments: [stagedScript.path, "--uninstall"], environment: env, timeout: 10.0)
        try assertEqual(uninstall.exitCode, 0, "install.sh --uninstall failed: \(uninstall.stderr)")
        try assertFalse(FileManager.default.fileExists(atPath: targetApp.path), "Uninstall must remove Flickd.app")
        let cfgAfterUninstall = try String(contentsOf: cfgURL, encoding: .utf8)
        try assertEqual(cfgAfterUninstall, customConfig, "Uninstall must preserve config.json")

        // 4. Uninstall against a legacy v0.2.0-style binary (whose --help lacks --unregister-login-item
        //    and which would hang forever if invoked with unknown flags) MUST complete promptly!
        let legacyBinDir = targetApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyBinDir, withIntermediateDirectories: true)
        let legacyBin = legacyBinDir.appendingPathComponent("flickd")
        let fakeV020Script = """
        #!/usr/bin/env bash
        if [ "${1:-}" = "--help" ]; then
          echo "Usage: flickd [--headless] [--debug] [--config <path>] [--help]"
          exit 0
        fi
        # Simulate v0.2.0 ignoring unknown --unregister-login-item and launching the GUI daemon forever
        sleep 30
        """
        try fakeV020Script.write(to: legacyBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacyBin.path)

        let legacyUninstall = try runSync(executable: "/bin/bash", arguments: [stagedScript.path, "--uninstall"], environment: env, timeout: 5.0)
        try assertEqual(legacyUninstall.exitCode, 0, "Uninstalling v0.2.0-style binary must not hang or fail: \(legacyUninstall.stderr)")
        try assertFalse(FileManager.default.fileExists(atPath: targetApp.path), "Legacy v0.2.0 Flickd.app must be removed")
    }

    // MARK: - In-Bundle Real `.app` Tests (Run Inside Signed FlickdBundleTests.app)

    private static func testInBundleIdentityIconAndLocalizations() throws {
        try assertEqual(
            Bundle.main.bundleURL.pathExtension.lowercased(),
            "app",
            "In-bundle tests must execute from inside a real .app bundle"
        )
        let bundleID = try assertNotNil(Bundle.main.bundleIdentifier, "Bundled app must have CFBundleIdentifier")
        try assertTrue(bundleID.hasPrefix("com.asisacy.flickd"), "Unexpected bundle identifier: \(bundleID)")

        let iconPath = try assertNotNil(
            Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
            "AppIcon.icns must be resolvable from Bundle.main"
        )
        let icon = try assertNotNil(NSImage(contentsOfFile: iconPath), "AppIcon.icns must load as NSImage")
        try assertFalse(icon.representations.isEmpty)

        try assertNotNil(Bundle.main.path(forResource: "en", ofType: "lproj"), "en.lproj must exist in Bundle.main")
        try assertNotNil(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"), "zh-Hans.lproj must exist in Bundle.main")

        let enLoc = Localizer(preferredLanguages: ["en-US"], bundle: .main)
        let zhLoc = Localizer(preferredLanguages: ["zh-Hans-CN"], bundle: .main)
        for key in Localizer.englishStrings.keys {
            try assertEqual(enLoc.string(forKey: key), Localizer.englishStrings[key], "Bundle en mismatch for \(key)")
            try assertEqual(zhLoc.string(forKey: key), Localizer.simplifiedChineseStrings[key], "Bundle zh-Hans mismatch for \(key)")
        }
    }

    private static func testInBundleRealSMAppServiceAndStatusBarMenu() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        // ZERO mocks: query real SMAppService.mainApp inside this real signed .app bundle!
        // On a fresh unregistered .app bundle on macOS, SMAppService.mainApp.status returns `.notFound`
        // (rawValue 3); SMAppServiceLoginItemController must map it to `.notRegistered` so the user
        // can actually click "Launch at Login" / "登录时启动".
        let rawStatus = SMAppService.mainApp.status
        let realLoginItem = SMAppServiceLoginItemController()
        let mappedStatus = realLoginItem.status

        try assertNotEqual(
            mappedStatus,
            .notFound,
            "Real bundled .app must NEVER report .notFound (raw SMAppService.mainApp.status=\(rawStatus.rawValue))"
        )
        try assertTrue(
            mappedStatus == .notRegistered || mappedStatus == .enabled || mappedStatus == .requiresApproval,
            "Unexpected mapped LoginItemStatus in bundled app: \(mappedStatus)"
        )

        let dir = try makeTempDir("flickd-inbundle-menu")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        let realAccessibility = SystemAccessibilityController()
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: realLoginItem,
            accessibility: realAccessibility,
            shortcutPoster: { _ in },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()

        // Verify real StatusBarController menu in both English and Simplified Chinese using Bundle.main
        for (preferredLangs, unavailableTitle, expectedEnabledTitle) in [
            (["en-US"], Localizer.englishStrings["menu.launch_at_login.unavailable"]!, Localizer.englishStrings["menu.launch_at_login"]!),
            (["zh-Hans-CN"], Localizer.simplifiedChineseStrings["menu.launch_at_login.unavailable"]!, Localizer.simplifiedChineseStrings["menu.launch_at_login"]!),
        ] {
            let localizer = Localizer(preferredLanguages: preferredLangs, bundle: .main)
            let controller = StatusBarController(
                engine: engine,
                loginItem: realLoginItem,
                accessibility: realAccessibility,
                localizer: localizer,
                logger: logger,
                showImmediately: false,
                onQuit: {}
            )

            // Exercise the exact user flow when opening the menu bar dropdown
            controller.menuWillOpen(controller.menu)

            let loginMenuItem = try menuItem(.launchAtLogin, in: controller.menu)
            try assertTrue(
                loginMenuItem.isEnabled,
                "Launch at Login menu item MUST be clickable in a real .app bundle (raw SMAppService.status=\(rawStatus.rawValue), title=\(loginMenuItem.title))"
            )
            try assertNotEqual(
                loginMenuItem.title,
                unavailableTitle,
                "Real .app bundle must never show App Bundle Required title"
            )
            if mappedStatus == .notRegistered {
                try assertEqual(loginMenuItem.title, expectedEnabledTitle)
                try assertEqual(loginMenuItem.state, .off)
            }
        }
    }

    private static func testInBundleRealSMAppServiceIdempotentUnregister() throws {
        // Only run unregister test on our dedicated unregistered selftest bundle ID so we never
        // alter the user's real com.asisacy.flickd login item registration.
        let bundleID = try assertNotNil(Bundle.main.bundleIdentifier)
        try assertTrue(
            bundleID.hasSuffix(".bundle-selftest"),
            "Idempotent unregister test must only run under the isolated selftest bundle ID"
        )
        let realLoginItem = SMAppServiceLoginItemController()
        let result = try realLoginItem.setEnabled(false)
        try assertEqual(result, .notRegistered, "Unregistering an unregistered .app bundle must succeed idempotently")
    }

    private static func testInBundleRealSMAppServiceRegisterAndUnregisterRoundtrip() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        // Strictly require the isolated selftest bundle ID so this live BTM roundtrip
        // can never affect the user's real com.asisacy.flickd login item.
        let bundleID = try assertNotNil(Bundle.main.bundleIdentifier, "Bundled app must have CFBundleIdentifier")
        try assertTrue(
            bundleID.hasSuffix(".bundle-selftest"),
            "Live SMAppService roundtrip test must only run under the isolated selftest bundle ID (got: \(bundleID))"
        )

        let dir = try makeTempDir("flickd-inbundle-sm-roundtrip")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logger = Logger(logFilePath: dir.appendingPathComponent("flickd.log").path)
        let store = ConfigStore(filePath: dir.appendingPathComponent("config.json").path, logger: logger)
        let realLoginItem = SMAppServiceLoginItemController()
        let realAccessibility = SystemAccessibilityController()
        let engine = FlickdEngine(
            configStore: store,
            logger: logger,
            loginItem: realLoginItem,
            accessibility: realAccessibility,
            shortcutPoster: { _ in },
            scrollEventPoster: { _ in }
        )
        engine.loadConfig()

        let controller = StatusBarController(
            engine: engine,
            loginItem: realLoginItem,
            accessibility: realAccessibility,
            localizer: Localizer(preferredLanguages: ["en-US"], bundle: .main),
            logger: logger,
            showImmediately: false,
            onQuit: {}
        )

        // Start from a guaranteed clean unregistered state and always unregister on exit.
        let initialStatus = try realLoginItem.setEnabled(false)
        try assertEqual(initialStatus, .notRegistered, "Pre-roundtrip cleanup must leave selftest bundle .notRegistered")
        try assertEqual(realLoginItem.status, .notRegistered)
        defer {
            _ = try? realLoginItem.setEnabled(false)
        }

        // 1. Register real SMAppService.mainApp -> .enabled or .requiresApproval
        let registeredStatus = try realLoginItem.setEnabled(true)
        let rawRegisteredStatus = SMAppService.mainApp.status
        try assertTrue(
            registeredStatus == .enabled || registeredStatus == .requiresApproval,
            "Live SMAppService.mainApp.register() must produce .enabled or .requiresApproval (got: \(registeredStatus), raw: \(rawRegisteredStatus.rawValue))"
        )
        try assertTrue(
            rawRegisteredStatus == .enabled || rawRegisteredStatus == .requiresApproval,
            "Raw SMAppService.mainApp.status must be .enabled or .requiresApproval after register() (got: \(rawRegisteredStatus.rawValue))"
        )
        try assertEqual(
            realLoginItem.status,
            registeredStatus,
            "Re-querying real SMAppService.mainApp.status after register() must match returned status"
        )

        // Idempotent second register() while already registered must succeed with the same status
        let reregisteredStatus = try realLoginItem.setEnabled(true)
        try assertEqual(
            reregisteredStatus,
            registeredStatus,
            "Re-calling setEnabled(true) while already registered must be idempotent"
        )

        // Verify StatusBarController renders the live registered state accurately when the menu opens.
        controller.menuWillOpen(controller.menu)
        let loginMenuItem = try menuItem(.launchAtLogin, in: controller.menu)
        try assertTrue(loginMenuItem.isEnabled, "Launch at Login menu item must stay enabled after registration")
        if registeredStatus == .enabled {
            try assertEqual(loginMenuItem.state, .on, "Registered .enabled login item must show checked state")
            try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login"])
        } else {
            try assertEqual(loginMenuItem.state, .off, "Registered .requiresApproval login item must show unchecked state")
            try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login.approval"])
        }

        // 2. Unregister real SMAppService.mainApp -> .notRegistered
        // When live status is .enabled, exercise the real StatusBarController menu click path;
        // when .requiresApproval, call setEnabled(false) directly to avoid opening System Settings UI.
        if registeredStatus == .enabled {
            guard let itemIndex = controller.menu.items.firstIndex(where: { $0.tag == StatusBarMenuItemTag.launchAtLogin.rawValue }) else {
                try failTest("Missing Launch at Login menu item index")
            }
            controller.menu.performActionForItem(at: itemIndex)
        } else {
            let unregisteredStatus = try realLoginItem.setEnabled(false)
            try assertEqual(
                unregisteredStatus,
                .notRegistered,
                "Live SMAppService.mainApp.unregister() must transition status back to .notRegistered"
            )
            controller.menuWillOpen(controller.menu)
        }
        try assertEqual(
            realLoginItem.status,
            .notRegistered,
            "Re-querying real SMAppService.mainApp.status after unregister() must return .notRegistered"
        )
        let rawPostUnregister = SMAppService.mainApp.status
        try assertTrue(
            rawPostUnregister == .notRegistered || rawPostUnregister == .notFound,
            "Raw SMAppService.mainApp.status after unregister() must be .notRegistered/.notFound (got: \(rawPostUnregister.rawValue))"
        )

        try assertTrue(loginMenuItem.isEnabled)
        try assertEqual(loginMenuItem.state, .off, "Unregistered login item must return to unchecked state")
        try assertEqual(loginMenuItem.title, Localizer.englishStrings["menu.launch_at_login"])
    }
}
