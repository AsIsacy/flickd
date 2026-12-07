import CoreGraphics
import Darwin
import Foundation
import os

// MARK: - Configuration Models

public struct ShortcutSpec: Codable, Equatable {
    public let key: String
    public let modifiers: [String]

    public init(key: String, modifiers: [String]) {
        self.key = key
        self.modifiers = modifiers
    }
}

public struct AppGestures: Codable, Equatable {
    public let left: ShortcutSpec?
    public let right: ShortcutSpec?
    public let up: ShortcutSpec?
    public let down: ShortcutSpec?

    public init(
        left: ShortcutSpec? = nil,
        right: ShortcutSpec? = nil,
        up: ShortcutSpec? = nil,
        down: ShortcutSpec? = nil
    ) {
        self.left = left
        self.right = right
        self.up = up
        self.down = down
    }

    public func shortcut(for direction: SwipeDirection) -> ShortcutSpec? {
        switch direction {
        case .left: return left
        case .right: return right
        case .up: return up
        case .down: return down
        }
    }
}

public struct Config: Codable, Equatable {
    public var gesturesEnabled: Bool
    public var reverseMouseScroll: Bool
    public var reverseMouseHorizontalScroll: Bool
    public var swipeFingers: Int
    public var swipeThreshold: Double
    public var axisDominance: Double
    public var maxSwipeDuration: Double
    public var suppressScrollDuringSwipe: Bool
    public var landingSkewWindow: Double
    public var postSwipeCooldown: Double
    public var apps: [String: AppGestures]

    public static let defaultApps: [String: AppGestures] = {
        let browser = AppGestures(
            left: ShortcutSpec(key: "]", modifiers: ["cmd", "shift"]),
            right: ShortcutSpec(key: "[", modifiers: ["cmd", "shift"]),
            up: ShortcutSpec(key: "t", modifiers: ["cmd"]),
            down: ShortcutSpec(key: "w", modifiers: ["cmd"])
        )
        return [
            "com.google.Chrome": browser,
            "com.apple.Safari": browser,
        ]
    }()

    public static let defaultConfig = Config()

    public init(
        gesturesEnabled: Bool = true,
        reverseMouseScroll: Bool = true,
        reverseMouseHorizontalScroll: Bool = false,
        swipeFingers: Int = 3,
        swipeThreshold: Double = 0.05,
        axisDominance: Double = 1.6,
        maxSwipeDuration: Double = 0.75,
        suppressScrollDuringSwipe: Bool = true,
        landingSkewWindow: Double = 0.045,
        postSwipeCooldown: Double = 0.20,
        apps: [String: AppGestures] = Config.defaultApps
    ) {
        self.gesturesEnabled = gesturesEnabled
        self.reverseMouseScroll = reverseMouseScroll
        self.reverseMouseHorizontalScroll = reverseMouseHorizontalScroll
        self.swipeFingers = swipeFingers
        self.swipeThreshold = swipeThreshold
        self.axisDominance = axisDominance
        self.maxSwipeDuration = maxSwipeDuration
        self.suppressScrollDuringSwipe = suppressScrollDuringSwipe
        self.landingSkewWindow = landingSkewWindow
        self.postSwipeCooldown = postSwipeCooldown
        self.apps = apps
    }

    private enum CodingKeys: String, CodingKey {
        case gesturesEnabled
        case reverseMouseScroll
        case reverseMouseHorizontalScroll
        case swipeFingers
        case swipeThreshold
        case axisDominance
        case maxSwipeDuration
        case suppressScrollDuringSwipe
        case landingSkewWindow
        case postSwipeCooldown
        case apps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.defaultConfig
        self.gesturesEnabled = try container.decodeIfPresent(Bool.self, forKey: .gesturesEnabled) ?? d.gesturesEnabled
        self.reverseMouseScroll = try container.decodeIfPresent(Bool.self, forKey: .reverseMouseScroll) ?? d.reverseMouseScroll
        self.reverseMouseHorizontalScroll = try container.decodeIfPresent(Bool.self, forKey: .reverseMouseHorizontalScroll) ?? d.reverseMouseHorizontalScroll
        self.swipeFingers = try container.decodeIfPresent(Int.self, forKey: .swipeFingers) ?? d.swipeFingers
        self.swipeThreshold = try container.decodeIfPresent(Double.self, forKey: .swipeThreshold) ?? d.swipeThreshold
        self.axisDominance = try container.decodeIfPresent(Double.self, forKey: .axisDominance) ?? d.axisDominance
        self.maxSwipeDuration = try container.decodeIfPresent(Double.self, forKey: .maxSwipeDuration) ?? d.maxSwipeDuration
        self.suppressScrollDuringSwipe = try container.decodeIfPresent(Bool.self, forKey: .suppressScrollDuringSwipe) ?? d.suppressScrollDuringSwipe
        self.landingSkewWindow = try container.decodeIfPresent(Double.self, forKey: .landingSkewWindow) ?? d.landingSkewWindow
        self.postSwipeCooldown = try container.decodeIfPresent(Double.self, forKey: .postSwipeCooldown) ?? d.postSwipeCooldown
        self.apps = try container.decodeIfPresent([String: AppGestures].self, forKey: .apps) ?? d.apps
    }
}

public enum SwipeDirection: String, Equatable {
    case left, right, up, down
}

public struct CompiledShortcut: Equatable {
    public let keyCode: CGKeyCode
    public let flags: CGEventFlags
    public let label: String

    public init(keyCode: CGKeyCode, flags: CGEventFlags, label: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.label = label
    }
}

public struct CompiledAppGestures: Equatable {
    public let left: CompiledShortcut?
    public let right: CompiledShortcut?
    public let up: CompiledShortcut?
    public let down: CompiledShortcut?

    public init(
        left: CompiledShortcut?,
        right: CompiledShortcut?,
        up: CompiledShortcut?,
        down: CompiledShortcut?
    ) {
        self.left = left
        self.right = right
        self.up = up
        self.down = down
    }

    public func shortcut(for dir: SwipeDirection) -> CompiledShortcut? {
        switch dir {
        case .left: return left
        case .right: return right
        case .up: return up
        case .down: return down
        }
    }
}

public struct RuntimeConfig: Equatable {
    public let gesturesEnabled: Bool
    public let reverseMouseScroll: Bool
    public let reverseMouseHorizontalScroll: Bool
    public let swipeFingers: Int
    public let swipeThreshold: Float
    public let axisDominance: Float
    public let maxSwipeDuration: Double
    public let suppressScrollDuringSwipe: Bool
    public let landingSkewWindow: Double
    public let postSwipeCooldown: Double
    public let apps: [String: CompiledAppGestures]
}

// MARK: - Keycode Mapping & Compilation

public let keyCodeTable: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
    "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
    "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
    "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
    "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
    "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
    "delete": 51, "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126,
]

public func compileShortcut(_ spec: ShortcutSpec?, logger: Logger = .shared) -> CompiledShortcut? {
    guard let spec = spec else { return nil }
    guard let code = keyCodeTable[spec.key.lowercased()] else {
        logger.error("Unknown key name in config: \(spec.key)")
        return nil
    }
    var flags: CGEventFlags = []
    var symbols = ""
    for m in spec.modifiers {
        switch m.lowercased() {
        case "cmd", "command", "⌘":
            flags.insert(.maskCommand)
            symbols += "⌘"
        case "shift", "⇧":
            flags.insert(.maskShift)
            symbols += "⇧"
        case "opt", "option", "alt", "⌥":
            flags.insert(.maskAlternate)
            symbols += "⌥"
        case "ctrl", "control", "⌃":
            flags.insert(.maskControl)
            symbols += "⌃"
        default:
            logger.error("Unknown modifier in config: \(m)")
        }
    }
    return CompiledShortcut(keyCode: code, flags: flags, label: "\(symbols)\(spec.key.uppercased())")
}

private func sanitizeDouble(_ value: Double, minimum: Double, maximum: Double, fallback: Double) -> Double {
    guard value.isFinite else { return fallback }
    return min(maximum, max(minimum, value))
}

public func compileConfig(_ cfg: Config, logger: Logger = .shared) -> RuntimeConfig {
    let defaults = Config.defaultConfig
    var compiledApps: [String: CompiledAppGestures] = [:]
    for (bundleID, g) in cfg.apps {
        compiledApps[bundleID] = CompiledAppGestures(
            left: compileShortcut(g.left, logger: logger),
            right: compileShortcut(g.right, logger: logger),
            up: compileShortcut(g.up, logger: logger),
            down: compileShortcut(g.down, logger: logger)
        )
    }
    return RuntimeConfig(
        gesturesEnabled: cfg.gesturesEnabled,
        reverseMouseScroll: cfg.reverseMouseScroll,
        reverseMouseHorizontalScroll: cfg.reverseMouseHorizontalScroll,
        swipeFingers: max(2, min(5, cfg.swipeFingers)),
        swipeThreshold: Float(sanitizeDouble(cfg.swipeThreshold, minimum: 0.001, maximum: 1.0, fallback: defaults.swipeThreshold)),
        axisDominance: Float(sanitizeDouble(cfg.axisDominance, minimum: 0.0, maximum: 10.0, fallback: defaults.axisDominance)),
        maxSwipeDuration: sanitizeDouble(cfg.maxSwipeDuration, minimum: 0.05, maximum: 5.0, fallback: defaults.maxSwipeDuration),
        suppressScrollDuringSwipe: cfg.suppressScrollDuringSwipe,
        landingSkewWindow: sanitizeDouble(cfg.landingSkewWindow, minimum: 0.0, maximum: 0.5, fallback: defaults.landingSkewWindow),
        postSwipeCooldown: sanitizeDouble(cfg.postSwipeCooldown, minimum: 0.0, maximum: 2.0, fallback: defaults.postSwipeCooldown),
        apps: compiledApps
    )
}

// MARK: - Config Persistence Store

public final class ConfigStore {
    public static var defaultConfigPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/flickd/config.json")
    }

    public let filePath: String
    private let logger: Logger
    private var lock = os_unfair_lock()
    private var _lastLoadSucceeded: Bool = true

    public var lastLoadSucceeded: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return _lastLoadSucceeded
    }

    private enum PathPresence {
        case missing
        case regularFile
        case validSymlink(targetURL: URL)
        case brokenOrNonRegularSymlink
        case nonRegular
        case inaccessible(Int32)
    }

    public init(filePath: String = ConfigStore.defaultConfigPath, logger: Logger = .shared) {
        self.filePath = filePath
        self.logger = logger
    }

    private func inspectPathLocked() -> PathPresence {
        var lst = Darwin.stat()
        if Darwin.lstat(filePath, &lst) != 0 {
            let err = errno
            return err == ENOENT ? .missing : .inaccessible(err)
        }
        let mode = lst.st_mode & S_IFMT
        if mode == S_IFREG {
            return .regularFile
        }
        if mode == S_IFLNK {
            let targetURL = URL(fileURLWithPath: filePath).standardizedFileURL.resolvingSymlinksInPath()
            var targetStat = Darwin.stat()
            if Darwin.lstat(targetURL.path, &targetStat) == 0 && (targetStat.st_mode & S_IFMT) == S_IFREG {
                return .validSymlink(targetURL: targetURL)
            }
            return .brokenOrNonRegularSymlink
        }
        return .nonRegular
    }

    @discardableResult
    public func ensureFileExists(defaultConfig: Config = .defaultConfig) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return ensureFileExistsLocked(defaultConfig: defaultConfig)
    }

    @discardableResult
    private func ensureFileExistsLocked(defaultConfig: Config) -> Bool {
        switch inspectPathLocked() {
        case .regularFile, .validSymlink:
            return true
        case .brokenOrNonRegularSymlink, .nonRegular:
            logger.error("Refusing to overwrite non-regular config entry or broken symlink at \(filePath)")
            return false
        case .inaccessible(let err):
            logger.error("Cannot access config path \(filePath): errno=\(err)")
            return false
        case .missing:
            break
        }

        let fm = FileManager.default
        let dir = (filePath as NSString).deletingLastPathComponent
        do {
            if !dir.isEmpty && !fm.fileExists(atPath: dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(defaultConfig)
            try data.write(to: URL(fileURLWithPath: filePath), options: .atomic)
            logger.info("Created default config at \(filePath)")
            return true
        } catch {
            logger.error("Failed to create default config at \(filePath): \(error)")
            return false
        }
    }

    public func load() -> Config {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        _ = ensureFileExistsLocked(defaultConfig: .defaultConfig)
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
            let cfg = try JSONDecoder().decode(Config.self, from: data)
            _lastLoadSucceeded = true
            return cfg
        } catch {
            _lastLoadSucceeded = false
            logger.error("Failed to load config \(filePath): \(error). Using defaults.")
            return .defaultConfig
        }
    }

    @discardableResult
    public func save(_ config: Config) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return saveLocked(config)
    }

    @discardableResult
    private func saveLocked(_ config: Config) -> Bool {
        let presence = inspectPathLocked()
        if !_lastLoadSucceeded {
            if case .missing = presence {
                // Corrupt file was deleted; no invalid file remains to protect.
            } else {
                logger.error("Refusing to overwrite invalid config file at \(filePath); keeping in-memory override only.")
                return false
            }
        }

        let targetURL: URL
        switch presence {
        case .missing, .regularFile:
            targetURL = URL(fileURLWithPath: filePath)
        case .validSymlink(let resolvedURL):
            targetURL = resolvedURL
        case .brokenOrNonRegularSymlink, .nonRegular:
            logger.error("Refusing to overwrite non-regular config entry or broken symlink at \(filePath)")
            return false
        case .inaccessible(let err):
            logger.error("Cannot access config path \(filePath): errno=\(err)")
            return false
        }

        let fm = FileManager.default
        let dir = targetURL.deletingLastPathComponent().path
        do {
            if !dir.isEmpty && !fm.fileExists(atPath: dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(config)
            try data.write(to: targetURL, options: .atomic)
            _lastLoadSucceeded = true
            return true
        } catch {
            logger.error("Failed to save config to \(filePath): \(error)")
            return false
        }
    }

    /// Performs a read-modify-write update so runtime UI toggles preserve valid external
    /// edits made on disk while never clobbering malformed/in-progress JSON edits.
    @discardableResult
    public func update(fallback: Config, _ mutate: (inout Config) -> Void) -> (config: Config, saved: Bool) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        switch inspectPathLocked() {
        case .regularFile, .validSymlink:
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
                var onDisk = try JSONDecoder().decode(Config.self, from: data)
                _lastLoadSucceeded = true
                mutate(&onDisk)
                let saved = saveLocked(onDisk)
                return (onDisk, saved)
            } catch {
                _lastLoadSucceeded = false
                logger.error("Refusing to overwrite invalid config file at \(filePath) during update (\(error)); keeping in-memory override only.")
                var inMemory = fallback
                mutate(&inMemory)
                return (inMemory, false)
            }
        case .brokenOrNonRegularSymlink, .nonRegular, .inaccessible:
            _lastLoadSucceeded = false
            logger.error("Refusing to overwrite non-regular or inaccessible config entry at \(filePath) during update; keeping in-memory override only.")
            var inMemory = fallback
            mutate(&inMemory)
            return (inMemory, false)
        case .missing:
            // No config file exists on disk (e.g. deleted after a corrupt load),
            // so there is no invalid file left to protect.
            var inMemory = fallback
            mutate(&inMemory)
            let saved = saveLocked(inMemory)
            return (inMemory, saved)
        }
    }
}

public var configPath: String = ConfigStore.defaultConfigPath
