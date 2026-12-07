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
        runner.register("ConfigTests.compileConfigSanitizesInvalidNumericValues") {
            try testCompileConfigSanitizesInvalidNumericValues()
        }
        runner.register("ConfigTests.configStoreUpdateMergesExternalEditsAndProtectsCorruptDisk") {
            try testConfigStoreUpdateMergesAndProtects()
        }
        runner.register("ConfigTests.corruptLoadThenDeleteFileAllowsUpdateToRecreateConfig") {
            try testCorruptLoadThenDeleteFileAllowsUpdateToRecreateConfig()
        }
        runner.register("ConfigTests.corruptLoadThenDeleteFileAllowsDirectSaveToRecreateConfig") {
            try testCorruptLoadThenDeleteFileAllowsDirectSave()
        }
        runner.register("ConfigTests.symlinksAndDirectoryAtConfigPathAreHandledSafely") {
            try testSymlinksAndDirectoryAtConfigPath()
        }
        runner.register("ConfigTests.exampleConfigMatchesDefaultConfigAndContainsAllKeys") {
            try testExampleConfigMatchesDefaultConfig()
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

    private static func testCompileConfigSanitizesInvalidNumericValues() throws {
        var cfg = Config.defaultConfig
        cfg.swipeThreshold = -0.25
        cfg.axisDominance = -3.0
        cfg.maxSwipeDuration = 0.0
        cfg.landingSkewWindow = .nan
        cfg.postSwipeCooldown = .infinity

        let compiled = compileConfig(cfg)
        try assertTrue(compiled.swipeThreshold >= 0.001, "Negative swipeThreshold must clamp to positive minimum")
        try assertTrue(compiled.axisDominance >= 0.0, "Negative axisDominance must clamp to >= 0")
        try assertTrue(compiled.maxSwipeDuration >= 0.05, "Zero/negative maxSwipeDuration must clamp to >= 0.05")
        try assertApproxEqual(compiled.landingSkewWindow, Config.defaultConfig.landingSkewWindow)
        try assertApproxEqual(compiled.postSwipeCooldown, Config.defaultConfig.postSwipeCooldown)

        // Accidental millisecond typos (e.g. 45 instead of 0.045) must clamp to safe upper bounds
        var typoCfg = Config.defaultConfig
        typoCfg.swipeThreshold = 5.0
        typoCfg.axisDominance = 99.0
        typoCfg.maxSwipeDuration = 120.0
        typoCfg.landingSkewWindow = 45.0
        typoCfg.postSwipeCooldown = 200.0
        typoCfg.apps["com.example.BadKey"] = AppGestures(left: ShortcutSpec(key: "notakey", modifiers: ["badmod"]))

        let dir = try makeTempDir(prefix: "flickd-compile-log")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("compile.log")
        let customLogger = Logger(logFilePath: logURL.path)

        let clamped = compileConfig(typoCfg, logger: customLogger)
        try assertApproxEqual(Double(clamped.swipeThreshold), 1.0)
        try assertApproxEqual(Double(clamped.axisDominance), 10.0)
        try assertApproxEqual(clamped.maxSwipeDuration, 5.0)
        try assertApproxEqual(clamped.landingSkewWindow, 0.5)
        try assertApproxEqual(clamped.postSwipeCooldown, 2.0)

        let logText = try String(contentsOf: logURL, encoding: .utf8)
        try assertTrue(logText.contains("Unknown key name in config: notakey"), "compileConfig must route errors to injected logger")
    }

    private static func testConfigStoreUpdateMergesAndProtects() throws {
        let dir = try makeTempDir(prefix: "flickd-update-test")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let logger = Logger(logFilePath: dir.appendingPathComponent("config.log").path)
        let store = ConfigStore(filePath: configURL.path, logger: logger)

        let initial = store.load()
        try assertTrue(store.lastLoadSucceeded)

        // User edits disk externally without calling load()
        let externalJSON = """
        {
          "gesturesEnabled": true,
          "reverseMouseScroll": true,
          "apps": {
            "com.brave.Browser": {
              "left": { "key": "]", "modifiers": ["cmd", "shift"] }
            }
          }
        }
        """
        try externalJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let (merged, saved) = store.update(fallback: initial) { cfg in
            cfg.reverseMouseScroll = false
        }
        try assertTrue(saved)
        try assertFalse(merged.reverseMouseScroll)
        try assertNotNil(merged.apps["com.brave.Browser"], "update() must preserve external disk edits")

        let persisted = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))
        try assertFalse(persisted.reverseMouseScroll)
        try assertNotNil(persisted.apps["com.brave.Browser"])

        // User introduces broken WIP JSON on disk without calling load()
        let brokenWIP = "{ \"apps\": { broken"
        try brokenWIP.write(to: configURL, atomically: true, encoding: .utf8)

        let (inMem, savedBroken) = store.update(fallback: merged) { cfg in
            cfg.gesturesEnabled = false
        }
        try assertFalse(savedBroken, "update() must refuse to overwrite invalid JSON on disk")
        try assertFalse(store.lastLoadSucceeded)
        try assertFalse(inMem.gesturesEnabled)
        let preservedBroken = try String(contentsOf: configURL, encoding: .utf8)
        try assertEqual(preservedBroken, brokenWIP)
    }

    private static func testCorruptLoadThenDeleteFileAllowsUpdateToRecreateConfig() throws {
        let dir = try makeTempDir(prefix: "flickd-corrupt-delete-update")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let logger = Logger(logFilePath: dir.appendingPathComponent("config.log").path)
        let store = ConfigStore(filePath: configURL.path, logger: logger)

        // 1. Corrupt config.json causes load() to set lastLoadSucceeded = false
        try "{ corrupt json".write(to: configURL, atomically: true, encoding: .utf8)
        let fallback = store.load()
        try assertFalse(store.lastLoadSucceeded, "Corrupt load() must set lastLoadSucceeded = false")
        try assertEqual(fallback, Config.defaultConfig)

        // 2. User deletes the corrupt config.json, then toggles a setting via update()
        try FileManager.default.removeItem(at: configURL)
        try assertFalse(FileManager.default.fileExists(atPath: configURL.path))

        let (recreated, saved) = store.update(fallback: fallback) { cfg in
            cfg.gesturesEnabled = false
        }
        try assertTrue(saved, "update() must recreate config.json once corrupt file has been deleted")
        try assertTrue(store.lastLoadSucceeded, "lastLoadSucceeded must reset to true when recreating deleted config")
        try assertFalse(recreated.gesturesEnabled)
        try assertTrue(FileManager.default.fileExists(atPath: configURL.path), "config.json must exist on disk after update()")

        let reloaded = store.load()
        try assertTrue(store.lastLoadSucceeded)
        try assertFalse(reloaded.gesturesEnabled)
        try assertEqual(reloaded, recreated)

        // 3. Same recovery path when lastLoadSucceeded was flipped to false by a prior update()
        try "{ broken again".write(to: configURL, atomically: true, encoding: .utf8)
        let (inMemAfterBroken, savedBroken) = store.update(fallback: reloaded) { cfg in
            cfg.reverseMouseScroll = false
        }
        try assertFalse(savedBroken)
        try assertFalse(store.lastLoadSucceeded)

        try FileManager.default.removeItem(at: configURL)
        let (recoveredAgain, savedAgain) = store.update(fallback: inMemAfterBroken) { cfg in
            cfg.gesturesEnabled = true
        }
        try assertTrue(savedAgain, "update() must also recover after corrupt-update -> delete -> update")
        try assertTrue(store.lastLoadSucceeded)
        let decodedAgain = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))
        try assertEqual(decodedAgain, recoveredAgain)
        try assertTrue(decodedAgain.gesturesEnabled)
        try assertFalse(decodedAgain.reverseMouseScroll)
    }

    private static func isSymlink(atPath path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func testCorruptLoadThenDeleteFileAllowsDirectSave() throws {
        let dir = try makeTempDir(prefix: "flickd-corrupt-delete-save")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let logger = Logger(logFilePath: dir.appendingPathComponent("config.log").path)
        let store = ConfigStore(filePath: configURL.path, logger: logger)

        try "{ invalid json".write(to: configURL, atomically: true, encoding: .utf8)
        _ = store.load()
        try assertFalse(store.lastLoadSucceeded)

        var custom = Config.defaultConfig
        custom.reverseMouseScroll = false
        try assertFalse(store.save(custom), "save() must still refuse while corrupt file exists on disk")

        // Delete the corrupt file -> direct save() must now recreate config.json and recover lastLoadSucceeded
        try FileManager.default.removeItem(at: configURL)
        try assertTrue(store.save(custom), "direct save() must recreate config.json once corrupt file is deleted")
        try assertTrue(store.lastLoadSucceeded, "direct save() must reset lastLoadSucceeded to true after recreating file")
        let decoded = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))
        try assertEqual(decoded, custom)
    }

    private static func testSymlinksAndDirectoryAtConfigPath() throws {
        let dir = try makeTempDir(prefix: "flickd-symlink-dir")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let logger = Logger(logFilePath: dir.appendingPathComponent("config.log").path)

        // 1. Broken symlink must NEVER be overwritten or replaced by ensureFileExists/load/update/save
        let brokenLink = dir.appendingPathComponent("broken-config.json")
        let missingTarget = dir.appendingPathComponent("does-not-exist.json")
        try fm.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: missingTarget.path)
        try assertTrue(isSymlink(atPath: brokenLink.path))

        let brokenStore = ConfigStore(filePath: brokenLink.path, logger: logger)
        try assertFalse(brokenStore.ensureFileExists(), "ensureFileExists must not clobber a broken symlink")
        try assertTrue(isSymlink(atPath: brokenLink.path), "Broken symlink must remain a symlink after ensureFileExists")

        let brokenLoaded = brokenStore.load()
        try assertEqual(brokenLoaded, Config.defaultConfig)
        try assertFalse(brokenStore.lastLoadSucceeded)
        try assertTrue(isSymlink(atPath: brokenLink.path), "Broken symlink must remain a symlink after load")

        let (brokenUpdated, brokenSaved) = brokenStore.update(fallback: brokenLoaded) { $0.gesturesEnabled = false }
        try assertFalse(brokenSaved, "update() must refuse to overwrite a broken symlink")
        try assertFalse(brokenUpdated.gesturesEnabled)
        try assertTrue(isSymlink(atPath: brokenLink.path), "Broken symlink must remain a symlink after update")

        try assertFalse(brokenStore.save(brokenUpdated), "save() must refuse to overwrite a broken symlink")
        try assertTrue(isSymlink(atPath: brokenLink.path), "Broken symlink must remain a symlink after save")
        try assertFalse(fm.fileExists(atPath: missingTarget.path))

        // 2. Valid relative symlink must remain a symlink while atomic writes update the target dotfiles file
        let dotfilesDir = dir.appendingPathComponent("dotfiles", isDirectory: true)
        let cfgDir = dir.appendingPathComponent("cfg", isDirectory: true)
        try fm.createDirectory(at: dotfilesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let realTarget = dotfilesDir.appendingPathComponent("flickd.json")
        try "{\"reverseMouseScroll\": true}".write(to: realTarget, atomically: true, encoding: .utf8)

        let validLink = cfgDir.appendingPathComponent("config.json")
        try fm.createSymbolicLink(atPath: validLink.path, withDestinationPath: "../dotfiles/flickd.json")
        try assertTrue(isSymlink(atPath: validLink.path))

        let symlinkStore = ConfigStore(filePath: validLink.path, logger: logger)
        let loadedViaLink = symlinkStore.load()
        try assertTrue(symlinkStore.lastLoadSucceeded)
        try assertTrue(loadedViaLink.reverseMouseScroll)

        let (updatedViaLink, savedViaLink) = symlinkStore.update(fallback: loadedViaLink) { cfg in
            cfg.reverseMouseScroll = false
        }
        try assertTrue(savedViaLink, "update() through a valid symlink must succeed")
        try assertFalse(updatedViaLink.reverseMouseScroll)
        try assertTrue(isSymlink(atPath: validLink.path), "update() must preserve valid symlink instead of replacing it with a regular file")
        let targetDecoded = try JSONDecoder().decode(Config.self, from: Data(contentsOf: realTarget))
        try assertFalse(targetDecoded.reverseMouseScroll, "Symlink target file must receive the updated config")

        // 3. Directory at config path must never be clobbered
        let dirAtConfig = dir.appendingPathComponent("dir-as-config.json", isDirectory: true)
        try fm.createDirectory(at: dirAtConfig, withIntermediateDirectories: true)
        let dirStore = ConfigStore(filePath: dirAtConfig.path, logger: logger)
        try assertFalse(dirStore.ensureFileExists())
        _ = dirStore.load()
        try assertFalse(dirStore.lastLoadSucceeded)
        let (_, dirUpdateSaved) = dirStore.update(fallback: .defaultConfig) { $0.gesturesEnabled = false }
        try assertFalse(dirUpdateSaved)
        try assertFalse(dirStore.save(.defaultConfig))
        var isDir: ObjCBool = false
        try assertTrue(fm.fileExists(atPath: dirAtConfig.path, isDirectory: &isDir) && isDir.boolValue, "Directory at config path must remain intact")
    }

    private static func resolveRepoRoot() throws -> URL {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        if fm.fileExists(atPath: cwd.appendingPathComponent("config.example.json").path) {
            return cwd
        }
        let fromFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        if fm.fileExists(atPath: fromFile.appendingPathComponent("config.example.json").path) {
            return fromFile
        }
        try failTest("Could not locate repository root containing config.example.json")
    }

    private static func testExampleConfigMatchesDefaultConfig() throws {
        let root = try resolveRepoRoot()
        let exampleURL = root.appendingPathComponent("config.example.json")
        let data = try Data(contentsOf: exampleURL)
        let decoded = try JSONDecoder().decode(Config.self, from: data)
        try assertEqual(decoded, Config.defaultConfig, "config.example.json must match Config.defaultConfig")

        // Verify all top-level keys of Config.defaultConfig are explicitly documented in config.example.json
        let defaultData = try JSONEncoder().encode(Config.defaultConfig)
        let defaultJSON = try JSONSerialization.jsonObject(with: defaultData) as? [String: Any]
        let exampleJSON = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let defaultObj = try assertNotNil(defaultJSON)
        let exampleObj = try assertNotNil(exampleJSON)
        try assertEqual(
            Set(exampleObj.keys),
            Set(defaultObj.keys),
            "config.example.json must include every config key from Config.defaultConfig"
        )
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
