import CoreGraphics
import Foundation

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

public func compileShortcut(_ spec: ShortcutSpec?) -> CompiledShortcut? {
    guard let spec = spec else { return nil }
    guard let code = keyCodeTable[spec.key.lowercased()] else {
        logError("Unknown key name in config: \(spec.key)")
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
            logError("Unknown modifier in config: \(m)")
        }
    }
    return CompiledShortcut(keyCode: code, flags: flags, label: "\(symbols)\(spec.key.uppercased())")
}

public func compileConfig(_ cfg: Config) -> RuntimeConfig {
    var compiledApps: [String: CompiledAppGestures] = [:]
    for (bundleID, g) in cfg.apps {
        compiledApps[bundleID] = CompiledAppGestures(
            left: compileShortcut(g.left),
            right: compileShortcut(g.right),
            up: compileShortcut(g.up),
            down: compileShortcut(g.down)
        )
    }
    return RuntimeConfig(
        gesturesEnabled: cfg.gesturesEnabled,
        reverseMouseScroll: cfg.reverseMouseScroll,
        reverseMouseHorizontalScroll: cfg.reverseMouseHorizontalScroll,
        swipeFingers: max(2, min(5, cfg.swipeFingers)),
        swipeThreshold: Float(cfg.swipeThreshold),
        axisDominance: Float(cfg.axisDominance),
        maxSwipeDuration: cfg.maxSwipeDuration,
        suppressScrollDuringSwipe: cfg.suppressScrollDuringSwipe,
        landingSkewWindow: max(0.0, cfg.landingSkewWindow),
        postSwipeCooldown: max(0.0, cfg.postSwipeCooldown),
        apps: compiledApps
    )
}

// MARK: - Config Persistence Store

public final class ConfigStore {
    public static var defaultConfigPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".config/flickd/config.json")
    }

    public let filePath: String
    public private(set) var lastLoadSucceeded: Bool = true

    public init(filePath: String = ConfigStore.defaultConfigPath) {
        self.filePath = filePath
    }

    @discardableResult
    public func ensureFileExists(defaultConfig: Config = .defaultConfig) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: filePath) {
            return true
        }
        let dir = (filePath as NSString).deletingLastPathComponent
        do {
            if !dir.isEmpty && !fm.fileExists(atPath: dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(defaultConfig)
            try data.write(to: URL(fileURLWithPath: filePath), options: .atomic)
            logInfo("Created default config at \(filePath)")
            return true
        } catch {
            logError("Failed to create default config at \(filePath): \(error)")
            return false
        }
    }

    public func load() -> Config {
        _ = ensureFileExists()
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
            let cfg = try JSONDecoder().decode(Config.self, from: data)
            lastLoadSucceeded = true
            return cfg
        } catch {
            lastLoadSucceeded = false
            logError("Failed to load config \(filePath): \(error). Using defaults.")
            return .defaultConfig
        }
    }

    @discardableResult
    public func save(_ config: Config) -> Bool {
        guard lastLoadSucceeded else {
            logError("Refusing to overwrite invalid config file at \(filePath); keeping in-memory override only.")
            return false
        }

        let fm = FileManager.default
        let dir = (filePath as NSString).deletingLastPathComponent
        do {
            if !dir.isEmpty && !fm.fileExists(atPath: dir) {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(config)
            try data.write(to: URL(fileURLWithPath: filePath), options: .atomic)
            return true
        } catch {
            logError("Failed to save config to \(filePath): \(error)")
            return false
        }
    }
}

public var configPath: String = ConfigStore.defaultConfigPath
