import AppKit
import ApplicationServices
import FocusCore

public struct DesktopOptions: Codable, Equatable {
    public var input = false, title = false, domain = false
    public init() {}
}

public struct DesktopApp: Equatable {
    public let id: String
    public let pid: pid_t
    public let name: String?
    public init(id: String, pid: pid_t, name: String? = nil) { self.id = id; self.pid = pid; self.name = name }
    fileprivate init?(_ app: NSRunningApplication?) {
        guard let app, let id = app.bundleIdentifier else { return nil }
        self.init(id: id, pid: app.processIdentifier, name: app.localizedName)
    }
}

public struct DesktopSources {
    public var foreground: () -> DesktopApp?
    public var observe: (@escaping (DesktopApp?) -> Void) -> () -> Void
    public var input: (Bool, Double) -> (SignalStatus, InputActivity?)
    public var stopInput: () -> Void
    public var titleTrusted: () -> Bool
    public var title: (DesktopApp) -> ContextValue
    public var domain: (DesktopApp, Bool, Bool, () -> Bool) -> ContextValue
    public init() {
        let monitor = InputMonitor()
        foreground = { DesktopApp(NSWorkspace.shared.frontmostApplication) }
        observe = { receive in
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
                receive(DesktopApp(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication))
            }
            return { center.removeObserver(token) }
        }
        input = monitor.sample; stopInput = monitor.stop
        titleTrusted = AXIsProcessTrusted
        title = { WindowContext.title(pid: $0.pid, appID: $0.id) }
        domain = { WindowContext.domain(pid: $0.pid, appID: $0.id, ask: $1, includeTitle: $2, valid: $3) }
    }
}

private final class ReadPermission {
    private let lock = NSLock()
    private var active = true
    func valid() -> Bool { lock.lock(); defer { lock.unlock() }; return active }
    func cancel() { lock.lock(); active = false; lock.unlock() }
}

/// Slow accessibility/automation calls are independent, bounded to one per source, and never hold up the clock.
private final class ContextReader {
    private let queue: DispatchQueue
    private var permission = ReadPermission()
    private var busy = false
    private var latest: (ContextValue, Double)?
    init(_ name: String) { queue = DispatchQueue(label: "com.focuson." + name, qos: .utility) }
    func clear() { permission.cancel(); permission = ReadPermission(); latest = nil }
    func sample(at time: Double, read: @escaping (_ valid: () -> Bool) -> ContextValue) -> (ContextValue, Double?) {
        if !busy {
            busy = true
            let permission = self.permission
            queue.async {
                let result = permission.valid() ? read(permission.valid) : ContextValue(status: .unavailable)
                DispatchQueue.main.async {
                    self.busy = false
                    if permission.valid() { self.latest = (result, time) }
                }
            }
        }
        if let (value, captured) = latest, (0...2.5).contains(time - captured) { return (value, captured) }
        return (ContextValue(status: .pending), nil)
    }
}

public final class DesktopSignalCollector {
    public var activityLists = ActivityLists() {
        didSet { if activityLists != oldValue { blockedSwitches = 0; domains.clear() } }
    }
    public var verifyBrowserTitles = false {
        didSet { if verifyBrowserTitles != oldValue { domains.clear() } }
    }
    public var options = DesktopOptions() {
        didSet {
            if options.title != oldValue.title { titles.clear(); domains.clear() }
            if options.domain != oldValue.domain { domains.clear(); requestedBrowsers.removeAll() }
            if !options.input { sources.stopInput() }
        }
    }
    public var onSample: ((DesktopFeatures) -> Void)?
    private let sources: DesktopSources
    private let titles = ContextReader("window-title"), domains = ContextReader("browser-domain")
    private var removeObserver: (() -> Void)?
    private var foreground: DesktopApp?
    private var switches = 0
    private var blockedSwitches = 0
    private var lastSample: Double?
    private var requestedBrowsers = Set<String>()
    public init(sources: DesktopSources = .init()) { self.sources = sources }

    public static func requestInput() { _ = CGRequestListenEventAccess() }
    public static func requestTitle() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    public func start() {
        guard removeObserver == nil else { return }
        foreground = sources.foreground()
        removeObserver = sources.observe { [weak self] in self?.activate($0) }
    }

    private func activate(_ app: DesktopApp?) {
        guard app != foreground else { return }
        if let old = foreground, let app, old.id != app.id {
            switches += 1
            if activityLists.mark(appID: old.id, domain: nil) == .blocked,
               activityLists.mark(appID: app.id, domain: nil) == .blocked,
               !DesktopPrivacy.isBrowser(old.id), !DesktopPrivacy.isBrowser(app.id) { blockedSwitches += 1 }
        }
        foreground = app
        titles.clear(); domains.clear()
    }

    public func sample(at time: Double) -> (appID: String?, features: DesktopFeatures) {
        guard removeObserver != nil else { return (nil, DesktopFeatures()) }
        activate(sources.foreground())
        if let lastSample, time - lastSample > 1.75 {
            sources.stopInput(); titles.clear(); domains.clear(); switches = 0; blockedSwitches = 0
        }
        lastSample = time
        var sample = DesktopFeatures(appSwitches: switches)
        sample.blockedAppSwitches = blockedSwitches > 0 ? blockedSwitches : nil
        switches = 0; blockedSwitches = 0
        (sample.inputStatus, sample.input) = sources.input(options.input, time)
        defer { onSample?(sample) }
        guard let app = foreground else {
            sample.titleStatus = options.title ? .unavailable : .disabled
            sample.domainStatus = options.domain ? .unavailable : .disabled
            return (nil, sample)
        }
        sample.appName = app.name
        if options.title {
            if !DesktopPrivacy.permitsTitle(appID: app.id) { sample.titleStatus = .filtered }
            else if !sources.titleTrusted() { titles.clear(); sample.titleStatus = .denied }
            else {
                let (v, sampledAt) = titles.sample(at: time) { [sources] _ in sources.title(app) }
                sample.titleStatus = v.status; sample.windowTitle = v.value; sample.titleSampleUptime = sampledAt
            }
        }
        if options.domain && WindowContext.browsers.contains(app.id) {
            let ask = !requestedBrowsers.contains(app.id)
            let verify = verifyBrowserTitles && options.title && !(activityLists.allowed.isEmpty && activityLists.blocked.isEmpty) &&
                sources.titleTrusted()
            let (v, sampledAt) = domains.sample(at: time) { [sources] valid in sources.domain(app, ask, verify, valid) }
            if v.status != .pending { requestedBrowsers.insert(app.id) }
            sample.domainStatus = v.status; sample.domain = v.value; sample.domainSampleUptime = sampledAt
            if verify, v.status == .available, sample.titleStatus == .available, let axTitle = sample.windowTitle,
               let caption = v.tabTitle, axTitle == caption || axTitle.hasPrefix(caption + " - ") || axTitle.hasPrefix(caption + " — ") {
                sample.browserTabTitle = caption
            }
        } else if options.domain { sample.domainStatus = .unavailable }
        return (app.id, sample)
    }

    public func stop() {
        guard let removeObserver else { return }
        removeObserver()
        self.removeObserver = nil; foreground = nil; lastSample = nil; switches = 0; blockedSwitches = 0
        titles.clear(); domains.clear(); sources.stopInput()
    }

    deinit { stop() }
}
