import Foundation

public final class Localizer {
    public static let supportedLanguages: [String] = ["en", "zh-Hans"]

    public static let englishStrings: [String: String] = [
        "status.running.zero": "Running — No trackpads connected",
        "status.running.one": "Running — 1 trackpad connected",
        "status.running.many": "Running — %d trackpads connected",
        "status.stopped": "Stopped",
        "status.ax_missing": "Accessibility Permission Required — Click to Open Settings",
        "menu.enable_gestures": "Enable Trackpad Gestures",
        "menu.reverse_scroll": "Reverse Mouse Scroll",
        "menu.launch_at_login": "Launch at Login",
        "menu.launch_at_login.approval": "Launch at Login (Approval Required)",
        "menu.launch_at_login.unavailable": "Launch at Login (App Bundle Required)",
        "menu.open_config": "Open Config…",
        "menu.reload_config": "Reload Config",
        "menu.view_logs": "View Logs…",
        "menu.hide_icon": "Hide Menu Bar Icon",
        "menu.quit": "Quit Flickd",
        "tooltip.normal": "Flickd — Trackpad Gestures & Mouse Scroll",
        "tooltip.ax_missing": "Flickd — Accessibility Permission Required",
        "alert.login_item_failed.title": "Unable to Update Launch at Login",
        "alert.login_item_failed.message": "macOS could not update Flickd's Launch at Login setting (%@). You can also manage it manually in System Settings → General → Login Items.",
        "alert.login_item_failed.open_settings": "Open Login Items Settings",
        "alert.ok": "OK",
    ]

    public static let simplifiedChineseStrings: [String: String] = [
        "status.running.zero": "运行中 — 未检测到触控板",
        "status.running.one": "运行中 — 已连接 1 台触控板",
        "status.running.many": "运行中 — 已连接 %d 台触控板",
        "status.stopped": "已停止",
        "status.ax_missing": "需要辅助功能权限（设备控制和数据访问）— 点击打开设置",
        "menu.enable_gestures": "启用触控板手势",
        "menu.reverse_scroll": "反转鼠标滚轮方向",
        "menu.launch_at_login": "登录时启动",
        "menu.launch_at_login.approval": "登录时启动（需在系统设置中批准）",
        "menu.launch_at_login.unavailable": "登录时启动（需要应用包）",
        "menu.open_config": "打开配置文件…",
        "menu.reload_config": "重新加载配置",
        "menu.view_logs": "查看日志…",
        "menu.hide_icon": "隐藏菜单栏图标",
        "menu.quit": "退出 Flickd",
        "tooltip.normal": "Flickd — 触控板手势与鼠标滚轮",
        "tooltip.ax_missing": "Flickd — 需要辅助功能权限（设备控制和数据访问）",
        "alert.login_item_failed.title": "无法更改登录时启动设置",
        "alert.login_item_failed.message": "macOS 未能更新 Flickd 的登录时启动设置（%@）。你也可以前往「系统设置 → 通用 → 登录项」手动管理。",
        "alert.login_item_failed.open_settings": "打开登录项设置",
        "alert.ok": "好",
    ]

    public let language: AppLanguage
    public let bundle: Bundle
    private let localizedBundle: Bundle?

    public static func resolveLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for raw in preferredLanguages {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if tag == "zh" || tag.hasPrefix("zh-") || tag.hasPrefix("zh_") {
                return .zhHans
            }
            if tag == "en" || tag.hasPrefix("en-") || tag.hasPrefix("en_") {
                return .en
            }
        }
        return .en
    }

    public convenience init(
        preferredLanguages: [String] = Locale.preferredLanguages,
        bundle: Bundle = .main
    ) {
        let resolved = Localizer.resolveLanguage(preferredLanguages: preferredLanguages)
        self.init(language: resolved, bundle: bundle)
    }

    public init(language: AppLanguage, bundle: Bundle = .main) {
        self.language = language
        self.bundle = bundle
        if let lprojPath = bundle.path(forResource: language.rawValue, ofType: "lproj") {
            self.localizedBundle = Bundle(path: lprojPath)
        } else {
            self.localizedBundle = nil
        }
    }

    public func string(forKey key: String) -> String {
        if let lproj = localizedBundle {
            let sentinel = "__FLICKD_MISSING_L10N_KEY__"
            let value = lproj.localizedString(forKey: key, value: sentinel, table: nil)
            if value != sentinel {
                return value
            }
        }
        let table = (language == .zhHans) ? Self.simplifiedChineseStrings : Self.englishStrings
        return table[key] ?? Self.englishStrings[key] ?? key
    }

    public func formatted(_ key: String, _ args: CVarArg...) -> String {
        let format = string(forKey: key)
        let locale = Locale(identifier: language.rawValue)
        return String(format: format, locale: locale, arguments: args)
    }

    public func statusRunning(trackpadCount: Int) -> String {
        if trackpadCount <= 0 {
            return string(forKey: "status.running.zero")
        } else if trackpadCount == 1 {
            return string(forKey: "status.running.one")
        } else {
            return formatted("status.running.many", trackpadCount)
        }
    }
}
