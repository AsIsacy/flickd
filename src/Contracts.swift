import Foundation

public enum LoginItemStatus: Equatable {
    case enabled
    case requiresApproval
    case notRegistered
    case notFound
}

public struct EngineStatusSnapshot: Equatable {
    public let isRunning: Bool
    public let accessibilityTrusted: Bool
    public let connectedTrackpadCount: Int
    public let gesturesEnabled: Bool
    public let reverseMouseScroll: Bool
    public let loginItemStatus: LoginItemStatus

    public init(
        isRunning: Bool,
        accessibilityTrusted: Bool,
        connectedTrackpadCount: Int,
        gesturesEnabled: Bool,
        reverseMouseScroll: Bool,
        loginItemStatus: LoginItemStatus
    ) {
        self.isRunning = isRunning
        self.accessibilityTrusted = accessibilityTrusted
        self.connectedTrackpadCount = connectedTrackpadCount
        self.gesturesEnabled = gesturesEnabled
        self.reverseMouseScroll = reverseMouseScroll
        self.loginItemStatus = loginItemStatus
    }
}

public protocol FlickdEngineControlling: AnyObject {
    var currentStatus: EngineStatusSnapshot { get }
    var onStatusChanged: ((EngineStatusSnapshot) -> Void)? { get set }
    var configFilePath: String { get }
    var logFilePath: String { get }
    func setGesturesEnabled(_ enabled: Bool)
    func setReverseMouseScroll(_ enabled: Bool)
    func reloadConfig()
    func refreshStatus()
    func shutdown()
}

public protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    @discardableResult func setEnabled(_ enabled: Bool) throws -> LoginItemStatus
    func openLoginItemsSettings()
}

public protocol AccessibilityControlling: AnyObject {
    func isTrusted() -> Bool
    @discardableResult func promptIfUntrusted() -> Bool
    func openAccessibilitySettings()
}

public protocol WorkspaceOpening {
    @discardableResult func openURL(_ url: URL) -> Bool
    @discardableResult func openFile(atPath path: String) -> Bool
}

public enum AppLanguage: String, Equatable {
    case en
    case zhHans = "zh-Hans"
}
