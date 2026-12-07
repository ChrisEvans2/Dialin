import Foundation

public enum SignalStatus: String, Codable, Sendable { case disabled, unavailable, denied, available, pending, filtered }

public struct InputActivity: Codable, Equatable, Sendable {
    public var keys = 0, clicks = 0, scrolls = 0
    public var idleSeconds: Double?
    public var lastInterval: Double?
    public init() {}
}

/// One native sample. Missing permissions and a quiet second have different representations.
public struct DesktopFeatures: Codable, Equatable, Sendable {
    public var appSwitches: Int
    /// Observed activations between two explicitly blocked non-browser apps in this sample.
    public var blockedAppSwitches: Int?
    public var appName: String?
    public var inputStatus: SignalStatus = .disabled
    public var input: InputActivity?
    public var titleStatus: SignalStatus = .disabled
    public var windowTitle: String?
    /// A browser tab caption corroborated by the focused AX window and the tab that supplied the domain.
    public var browserTabTitle: String?
    public var titleSampleUptime: Double?
    public var domainStatus: SignalStatus = .disabled
    public var domain: String?
    public var domainSampleUptime: Double?
    public init(appSwitches: Int = 0) { self.appSwitches = appSwitches }

    public var availableDomain: String? { domainStatus == .available ? domain : nil }

    public func context(appID: String?) -> String? {
        if titleStatus == .available, let windowTitle { return windowTitle }
        if domainStatus == .available, let domain { return domain }
        return appID
    }
}
