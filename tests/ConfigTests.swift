import CoreGraphics
import Darwin
import Foundation

public enum ConfigTests {
    public static func register(in runner: TestRunner) {
        runner.register("ConfigTests.legacyConfigDecodesWithNewDefaults") {
            try testLegacyConfigDecodesWithNewDefaults()
        }
        runner.register("ConfigTests.minimalEmptyJSONDecodesToDefaults") {
            try testMinimalEmptyJSONDecodesToDefaults()
        }
        runner.register("ConfigTests.atomicSaveAndLastLoadSucceededProtection") {
            try testAtomicSaveAndLastLoadSucceededProtection()
        }
        runner.register("ConfigTests.compileConfigClampsAndCompilesShortcuts") {
            try testCompileConfigClampsAndCompilesShortcuts()
        }
        runner.register("LoggerTests.createsLogFileAndGatesDebugMode") {
            try testLoggerCreatesFileAndGatesDebug()
        }
        runner.register("LoggerTests.rotatesWhenExceedingMaxBytes") {
            try testLoggerRotatesFile()
        }
        runner.register("LoggerTests.deduplicatesWhenStderrRedirectedToLogFile") {
            try testLoggerStderrDedup()
        }
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func testLegacyConfigDecodesWithNewDefaults() throws {
        // Legacy pre-R6 config JSON without gesturesEnabled, suppressScrollDuringSwipe,
        // landingSkewWindow, or postSwipeCooldown.
        let legacyJSON = """
        {
          "reverseMouseScroll": false,
          "reverseMouseHorizontalScroll": true,
          "swipeFingers": 3,
          "swipeThreshold": 0.08,
          "axisDominance": 2.0,
          "maxSwipeDuration": 0.6,
          "apps": {
            "com.google.Chrome": {
              "left": { "key": "]", "modifiers": ["cmd", "shift"] },
              "right": { "key": "[", "modifiers": ["cmd", "shift"] }
            }
          }
        }
        """.data(using: .utf8)!

        let cfg = try JSONDecoder().decode(Config.self, from: legacyJSON)

        // Preserved legacy fields
        try assertFalse(cfg.reverseMouseScroll)
        try assertTrue(cfg.reverseMouseHorizontalScroll)
        try assertEqual(cfg.swipeFingers, 3)
        try assertApproxEqual(cfg.swipeThreshold, 0.08)
        try assertApproxEqual(cfg.axisDominance, 2.0)
        try assertApproxEqual(cfg.maxSwipeDuration, 0.6)
        let chrome = try assertNotNil(cfg.apps["com.google.Chrome"])
        try assertEqual(chrome.left?.key, "]")
        try assertEqual(chrome.right?.key, "[")
        try assertNil(chrome.up)
        try assertNil(chrome.down)

        // Backfilled new defaults
        try assertTrue(cfg.gesturesEnabled, "gesturesEnabled should default to true")
        try assertTrue(cfg.suppressScrollDuringSwipe, "suppressScrollDuringSwipe should default to true")
        try assertApproxEqual(cfg.landingSkewWindow, 0.045, accuracy: 1e-9, "landingSkewWindow should default to 0.045")
        try assertApproxEqual(cfg.postSwipeCooldown, 0.20, accuracy: 1e-9, "postSwipeCooldown should default to 0.20")
    }

    private static func testMinimalEmptyJSONDecodesToDefaults() throws {
        let emptyJSON = "{}".data(using: .utf8)!
        let cfg = try JSONDecoder().decode(Config.self, from: emptyJSON)
        try assertEqual(cfg, Config.defaultConfig)
    }

    private static func testAtomicSaveAndLastLoadSucceededProtection() throws {
        let dir = try makeTempDir(prefix: "flickd-config-test")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("nested/config.json")
        let store = ConfigStore(filePath: configURL.path)

        // 1. Initial load creates default config and marks lastLoadSucceeded = true
        let initial = store.load()
        try assertTrue(store.lastLoadSucceeded)
        try assertEqual(initial, Config.defaultConfig)
        try assertTrue(FileManager.default.fileExists(atPath: configURL.path))

        // 2. Saving a valid modification succeeds and persists atomically
        var updated = initial
        updated.gesturesEnabled = false
        updated.reverseMouseScroll = false
        try assertTrue(store.save(updated))

        let reloaded = store.load()
        try assertTrue(store.lastLoadSucceeded)
        try assertFalse(reloaded.gesturesEnabled)
        try assertFalse(reloaded.reverseMouseScroll)

        // 3. Malformed JSON on disk: load() falls back to defaults and marks lastLoadSucceeded = false
        let corruptContents = "{ invalid json -- user's WIP edits }"
        try corruptContents.write(to: configURL, atomically: true, encoding: .utf8)

        let fallback = store.load()
        try assertFalse(store.lastLoadSucceeded, "Malformed JSON must set lastLoadSucceeded = false")
        try assertEqual(fallback, Config.defaultConfig)

        // 4. Attempting to save runtime toggle must NOT overwrite/destroy the malformed file on disk
        var runtimeToggled = fallback
        runtimeToggled.gesturesEnabled = false
        let saveResult = store.save(runtimeToggled)
        try assertFalse(saveResult, "save() must refuse when lastLoadSucceeded == false")

        let diskContentsAfterSave = try String(contentsOf: configURL, encoding: .utf8)
        try assertEqual(
            diskContentsAfterSave,
            corruptContents,
            "User's malformed config.json must remain untouched on disk"
        )

        // 5. Once user fixes JSON, load() recovers lastLoadSucceeded = true and save() works again
        let fixedJSON = "{\"reverseMouseScroll\": true}"
        try fixedJSON.write(to: configURL, atomically: true, encoding: .utf8)
        let recovered = store.load()
        try assertTrue(store.lastLoadSucceeded)
        try assertTrue(recovered.reverseMouseScroll)
        try assertTrue(store.save(recovered))
    }

    private static func testCompileConfigClampsAndCompilesShortcuts() throws {
        var cfg = Config.defaultConfig
        cfg.swipeFingers = 1
        cfg.landingSkewWindow = -0.5
        cfg.postSwipeCooldown = -1.0
        cfg.apps["com.example.App"] = AppGestures(
            left: ShortcutSpec(key: "Tab", modifiers: ["ctrl", "opt"]),
            right: ShortcutSpec(key: "invalid_key_name", modifiers: ["cmd"]),
            up: ShortcutSpec(key: "t", modifiers: ["cmd", "shift"]),
            down: nil
        )

        let compiled = compileConfig(cfg)
        try assertEqual(compiled.swipeFingers, 2, "swipeFingers must clamp to >= 2")
        try assertApproxEqual(compiled.landingSkewWindow, 0.0)
        try assertApproxEqual(compiled.postSwipeCooldown, 0.0)

        var highCfg = Config.defaultConfig
        highCfg.swipeFingers = 9
        try assertEqual(compileConfig(highCfg).swipeFingers, 5, "swipeFingers must clamp to <= 5")

        let app = try assertNotNil(compiled.apps["com.example.App"])
        let left = try assertNotNil(app.left)
        try assertEqual(left.keyCode, 48)
        try assertTrue(left.flags.contains(.maskControl))
        try assertTrue(left.flags.contains(.maskAlternate))
        try assertEqual(left.label, "⌃⌥TAB")
        try assertNil(app.right, "Unknown key must compile to nil")
        let up = try assertNotNil(app.up)
        try assertEqual(up.keyCode, 17)
        try assertEqual(up.label, "⌘⇧T")
        try assertNil(app.down)

        let chrome = try assertNotNil(compiled.apps["com.google.Chrome"])
        try assertEqual(chrome.left?.keyCode, 30)  // ]
        try assertEqual(chrome.right?.keyCode, 33) // [
    }

    private static func testLoggerCreatesFileAndGatesDebug() throws {
        let dir = try makeTempDir(prefix: "flickd-log-test")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("Logs/flickd.log")
        let logger = Logger(logFilePath: logURL.path, maxBytes: 1024 * 1024)
        logger.ensureLogFileExists()
        try assertTrue(FileManager.default.fileExists(atPath: logURL.path))

        logger.debugMode = false
        logger.debug("should-not-appear")
        logger.info("hello-info")
        logger.error("hello-error")

        var content = try String(contentsOf: logURL, encoding: .utf8)
        try assertFalse(content.contains("should-not-appear"))
        try assertTrue(content.contains("[flickd] hello-info"))
        try assertTrue(content.contains("[flickd] ERROR: hello-error"))

        logger.debugMode = true
        logger.debug("now-visible")
        content = try String(contentsOf: logURL, encoding: .utf8)
        try assertTrue(content.contains("[flickd] DEBUG: now-visible"))
    }

    private static func testLoggerRotatesFile() throws {
        let dir = try makeTempDir(prefix: "flickd-log-rotate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("flickd.log")
        let rotatedURL = dir.appendingPathComponent("flickd.log.1")
        // Logger enforces min maxBytes = 1024
        let logger = Logger(logFilePath: logURL.path, maxBytes: 1024)

        let payload = String(repeating: "A", count: 256)
        for i in 0..<10 {
            logger.info("line-\(i)-\(payload)")
        }

        try assertTrue(FileManager.default.fileExists(atPath: rotatedURL.path), "Rotated .1 log file should exist")
        try assertTrue(FileManager.default.fileExists(atPath: logURL.path), "Active log file should exist after rotation")
    }

    private static func testLoggerStderrDedup() throws {
        let dir = try makeTempDir(prefix: "flickd-log-dedup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("flickd.log")
        let logger = Logger(logFilePath: logURL.path, maxBytes: 1024 * 1024)
        logger.ensureLogFileExists()

        // Redirect STDERR_FILENO to the log file temporarily and restore afterwards.
        let savedStderr = Darwin.dup(STDERR_FILENO)
        try assertTrue(savedStderr >= 0, "dup(STDERR_FILENO) must succeed")
        defer {
            _ = Darwin.dup2(savedStderr, STDERR_FILENO)
            _ = Darwin.close(savedStderr)
        }

        let targetFD = Darwin.open(logURL.path, O_WRONLY | O_APPEND)
        try assertTrue(targetFD >= 0, "open log file must succeed")
        _ = Darwin.dup2(targetFD, STDERR_FILENO)
        _ = Darwin.close(targetFD)

        let marker = "unique-dedup-marker-\(UUID().uuidString)"
        logger.info(marker)

        // Restore stderr before reading/asserting so test output appears normally
        _ = Darwin.dup2(savedStderr, STDERR_FILENO)

        let contents = try String(contentsOf: logURL, encoding: .utf8)
        let occurrences = contents.components(separatedBy: marker).count - 1
        try assertEqual(occurrences, 1, "Log line must be written exactly once when stderr is redirected to logFilePath")
    }
}
