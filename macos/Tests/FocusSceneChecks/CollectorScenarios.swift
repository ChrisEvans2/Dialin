import FocusCore
import FocusSignals
import Foundation

private let safari = DesktopApp(id: "com.apple.Safari", pid: 100)
private let chrome = DesktopApp(id: "com.google.Chrome", pid: 101)

/// Every source callback is replaced before the collector can start.
private final class SyntheticDesktop {
    var app: DesktopApp? = safari
    var callback: ((DesktopApp?) -> Void)?
    var trusted = false
    var inputAllowed = false
    var inputReads = 0

    func sources() -> DesktopSources {
        var fake = DesktopSources()
        fake.foreground = { self.app }
        fake.observe = { receive in
            self.callback = receive
            return { self.callback = nil }
        }
        fake.input = { enabled, _ in
            self.inputReads += 1
            if !enabled { return (.disabled, nil) }
            return self.inputAllowed ? (.available, InputActivity()) : (.denied, nil)
        }
        fake.stopInput = {}
        fake.titleTrusted = { self.trusted }
        fake.title = { ContextValue(status: .available, value: "Window \($0.pid)") }
        fake.domain = { app, _, _, _ in ContextValue(status: .available, value: app == safari ? "safari.example.test" : "chrome.example.test") }
        return fake
    }

    func activate(_ value: DesktopApp?) {
        app = value
        callback?(value)
    }
}

@MainActor
func checkCollectorSources() async throws {
    let desktop = SyntheticDesktop()
    let collector = DesktopSignalCollector(sources: desktop.sources())
    collector.options.input = true
    collector.options.title = true
    collector.options.domain = true
    collector.start()
    defer { collector.stop() }
    let initial = collector.sample(at: 10)
    try require(initial.appID == safari.id && initial.features.inputStatus == .denied && initial.features.input == nil &&
                initial.features.titleStatus == .denied && initial.features.windowTitle == nil,
                "A permission denial fabricated a source or hid the foreground")
    try await eventually("The independent browser domain disappeared with AX and input denied") {
        collector.sample(at: 10).features.domain == "safari.example.test"
    }
    desktop.activate(chrome)
    desktop.activate(safari)
    desktop.activate(chrome)
    let transition = collector.sample(at: 11)
    try require(transition.appID == chrome.id && transition.features.appSwitches == 3 && transition.features.domain == nil,
                "Foreground switches between ticks or the new browser's origin were misattributed")
    desktop.trusted = true
    desktop.inputAllowed = true
    try await eventually("Independent sources did not recover after permissions changed") {
        let features = collector.sample(at: 11).features
        return features.appSwitches == 0 && features.windowTitle == "Window 101" && features.domain == "chrome.example.test" &&
            features.inputStatus == .available && features.input?.keys == 0
    }
    desktop.activate(DesktopApp(id: "com.apple.Passwords", pid: 102))
    let sensitive = collector.sample(at: 12)
    try require(sensitive.features.titleStatus == .filtered && sensitive.features.windowTitle == nil &&
                sensitive.features.domain == nil && sensitive.features.inputStatus == .available,
                "Switching to a sensitive app retained earlier titles/domains or disabled independent input")
    let a = DesktopApp(id: "test.blocked.one", pid: 103), b = DesktopApp(id: "test.blocked.two", pid: 104)
    collector.activityLists = ActivityLists(blocked: [a.id, b.id, safari.id])
    desktop.activate(a); desktop.activate(b); desktop.activate(a); desktop.activate(safari)
    let batch = collector.sample(at: 13).features
    try require(batch.appSwitches == 4 && batch.blockedAppSwitches == 2,
                "Only transitions between two explicitly restricted native apps count without knowing the browser tab")
    collector.stop()
    let count = desktop.inputReads
    try require(desktop.callback == nil && collector.sample(at: 13).appID == nil && desktop.inputReads == count,
                "Stopping the collector left an active workspace observer or input sample")
}

private final class BlockedDomain {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var started = false
    private var permitted: Bool?
    var isWaiting: Bool { lock.withLock { started } }
    var result: Bool? { lock.withLock { permitted } }

    func read(_ app: DesktopApp, _ ask: Bool, _ valid: () -> Bool) -> ContextValue {
        lock.withLock { started = true }
        _ = release.wait(timeout: .now() + 4)
        let allowed = valid()
        lock.withLock { permitted = allowed }
        return ContextValue(status: .available, value: "stale.example.test")
    }
}

@MainActor
func checkLateDesktopRead() async throws {
    let desktop = SyntheticDesktop()
    let pending = BlockedDomain()
    var sources = desktop.sources()
    sources.domain = { app, ask, _, valid in pending.read(app, ask, valid) }
    let collector = DesktopSignalCollector(sources: sources)
    collector.options.domain = true
    collector.start()
    defer { pending.release.signal(); collector.stop() }
    _ = collector.sample(at: 10)
    try await eventually("The synthetic automation read did not start") { pending.isWaiting }
    collector.options.domain = false
    pending.release.signal()
    try await eventually("The delayed browser permission never returned") { pending.result != nil }
    let after = collector.sample(at: 11).features
    try require(pending.result == false && after.domainStatus == .disabled && after.domain == nil,
                "A dismissed automation prompt still authorized a superseded browser read")
    collector.stop()
    collector.start()
    let restored = collector.sample(at: 12).features
    try require(restored.domain == nil, "An earlier asynchronous domain leaked past stop and restart")
}

@MainActor
func checkTabTitleBinding() async throws {
    let desktop = SyntheticDesktop()
    desktop.trusted = true
    for (title, expected) in [("Private tab", nil), ("Public tab — Safari", "Public tab")] {
        var sources = desktop.sources()
        sources.title = { _ in ContextValue(status: .available, value: title) }
        sources.domain = { _, _, verify, _ in
            ContextValue(status: .available, value: "public.example", tabTitle: verify ? "Public tab" : nil)
        }
        let collector = DesktopSignalCollector(sources: sources)
        collector.options.title = true
        collector.options.domain = true
        collector.verifyBrowserTitles = true
        collector.activityLists = ActivityLists(blocked: ["private.example"])
        collector.start()
        defer { collector.stop() }
        try await eventually("The AX window title and the tab that supplied the domain were incorrectly paired") {
            let features = collector.sample(at: 1).features
            return features.windowTitle == title && features.domain == "public.example" &&
                features.titleSampleUptime == features.domainSampleUptime && features.browserTabTitle == expected
        }
    }
}
