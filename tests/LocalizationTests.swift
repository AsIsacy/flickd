import Foundation

public enum LocalizationTests {
    public static func register(in runner: TestRunner) {
        runner.register("LocalizationTests.resolveLanguageSelectsChineseAndEnglishWithFallback") {
            try testResolveLanguage()
        }
        runner.register("LocalizationTests.stringsFilesMatchCompiledDictionariesAndAreIdentical") {
            try testStringsFilesMatchDictionaries()
        }
        runner.register("LocalizationTests.allCoreMenuAndStatusStringsRenderNonEmptyInEnAndZhHans") {
            try testAllCoreStringsRenderNonEmpty()
        }
        runner.register("LocalizationTests.bundleLprojLoadingMatchesStringsFiles") {
            try testBundleLprojLoading()
        }
    }

    private static func testResolveLanguage() throws {
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hans"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hans-TW", "en-TW"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hans-SG", "en-US"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hant-TW", "en-US"]), .zhHans, "Traditional Chinese must resolve to Chinese rather than English")
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-Hant-HK"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["zh-TW"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["fr-FR", "zh-Hant-TW"]), .zhHans)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["en-US", "zh-Hans-CN"]), .en, "English preferred before Chinese must stay .en")
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["en-US"]), .en)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["en"]), .en)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["fr-FR"]), .en, "Unsupported locale must fall back to .en")
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: ["ja-JP", "de-DE"]), .en)
        try assertEqual(Localizer.resolveLanguage(preferredLanguages: []), .en)
    }

    private static func loadStringsPlist(at path: String) throws -> [String: String] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        var format = PropertyListSerialization.PropertyListFormat.openStep
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        guard let dict = plist as? [String: String] else {
            try failTest("Expected [String: String] plist at \(path)")
        }
        return dict
    }

    private static func resolveResourcesRoot() throws -> URL {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let candidate = cwd.appendingPathComponent("Resources", isDirectory: true)
        if fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let testFileDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fallback = testFileDir.appendingPathComponent("Resources", isDirectory: true)
        if fm.fileExists(atPath: fallback.path) {
            return fallback
        }
        try failTest("Could not locate Resources directory from \(cwd.path) or \(testFileDir.path)")
    }

    private static func testStringsFilesMatchDictionaries() throws {
        let resourcesDir = try resolveResourcesRoot()
        let enPath = resourcesDir.appendingPathComponent("en.lproj/Localizable.strings").path
        let zhPath = resourcesDir.appendingPathComponent("zh-Hans.lproj/Localizable.strings").path

        let enPlist = try loadStringsPlist(at: enPath)
        let zhPlist = try loadStringsPlist(at: zhPath)

        try assertEqual(Set(enPlist.keys), Set(zhPlist.keys), "en and zh-Hans .strings files must have identical key sets")
        try assertEqual(enPlist, Localizer.englishStrings, "en.lproj/Localizable.strings must match Localizer.englishStrings 100%")
        try assertEqual(zhPlist, Localizer.simplifiedChineseStrings, "zh-Hans.lproj/Localizable.strings must match Localizer.simplifiedChineseStrings 100%")
    }

    private static func testAllCoreStringsRenderNonEmpty() throws {
        let keys = Array(Localizer.englishStrings.keys).sorted()
        try assertTrue(keys.count >= 17, "Expected all status, menu, and tooltip keys to be defined")

        let enLocalizer = Localizer(language: .en, bundle: Bundle(for: BundleToken.self))
        let zhLocalizer = Localizer(language: .zhHans, bundle: Bundle(for: BundleToken.self))

        for key in keys {
            let enVal = enLocalizer.string(forKey: key)
            let zhVal = zhLocalizer.string(forKey: key)
            try assertFalse(enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en string for key \(key)")
            try assertFalse(zhVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans string for key \(key)")
            try assertNotEqual(enVal, key, "Key \(key) must resolve to localized en text")
            try assertNotEqual(zhVal, key, "Key \(key) must resolve to localized zh-Hans text")
        }

        // Verify all 6 core menu groups & status variations in both languages
        let coreKeys = [
            "status.running.zero",
            "status.running.one",
            "status.running.many",
            "status.stopped",
            "status.ax_missing",
            "menu.enable_gestures",
            "menu.reverse_scroll",
            "menu.launch_at_login",
            "menu.launch_at_login.approval",
            "menu.launch_at_login.unavailable",
            "menu.open_config",
            "menu.reload_config",
            "menu.view_logs",
            "menu.hide_icon",
            "menu.quit",
            "alert.login_item_failed.title",
            "alert.login_item_failed.message",
            "alert.login_item_failed.open_settings",
            "alert.ok",
        ]
        for key in coreKeys {
            try assertEqual(enLocalizer.string(forKey: key), Localizer.englishStrings[key])
            try assertEqual(zhLocalizer.string(forKey: key), Localizer.simplifiedChineseStrings[key])
        }

        // Formatted trackpad counts (0, 1, 2)
        try assertEqual(enLocalizer.statusRunning(trackpadCount: 0), Localizer.englishStrings["status.running.zero"])
        try assertEqual(enLocalizer.statusRunning(trackpadCount: 1), Localizer.englishStrings["status.running.one"])
        try assertEqual(enLocalizer.statusRunning(trackpadCount: 2), "Running — 2 trackpads connected")

        try assertEqual(zhLocalizer.statusRunning(trackpadCount: 0), Localizer.simplifiedChineseStrings["status.running.zero"])
        try assertEqual(zhLocalizer.statusRunning(trackpadCount: 1), Localizer.simplifiedChineseStrings["status.running.one"])
        try assertEqual(zhLocalizer.statusRunning(trackpadCount: 2), "运行中 — 已连接 2 台触控板")
    }

    private static func testBundleLprojLoading() throws {
        let resourcesDir = try resolveResourcesRoot()
        guard let resourcesBundle = Bundle(path: resourcesDir.path) else {
            try failTest("Unable to create Bundle at \(resourcesDir.path)")
        }

        let enLocalizer = Localizer(preferredLanguages: ["en-US"], bundle: resourcesBundle)
        let zhLocalizer = Localizer(preferredLanguages: ["zh-Hans-CN"], bundle: resourcesBundle)

        try assertEqual(enLocalizer.language, .en)
        try assertEqual(zhLocalizer.language, .zhHans)
        try assertEqual(enLocalizer.string(forKey: "menu.quit"), "Quit Flickd")
        try assertEqual(zhLocalizer.string(forKey: "menu.quit"), "退出 Flickd")
        try assertEqual(zhLocalizer.string(forKey: "status.ax_missing"), Localizer.simplifiedChineseStrings["status.ax_missing"])
    }
}

private final class BundleToken {}
