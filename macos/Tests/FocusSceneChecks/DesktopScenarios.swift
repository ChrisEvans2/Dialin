import FocusCore
import FocusSignals
import Foundation

func checkBrowserDomains() throws {
    let url = "https://Docs.Example.test:8443/workspace/private-document?q=sample-secret#paragraph-4"
    try require(DesktopPrivacy.domain(from: url) == "docs.example.test",
                "A browser feature must keep the normalized host and discard port, path, query and fragment")
    let credentialed = DesktopPrivacy.domain(from: "https://alice:password@example.test/private")
    try require(credentialed == nil || credentialed == "example.test",
                "Browser credentials or paths leaked into a domain")
    for unsupported in ["file:///Users/example/private-document", "about:blank", "chrome://settings/syncSetup",
                        "javascript:alert(1)", "not a browser address"] {
        try require(DesktopPrivacy.domain(from: unsupported) == nil,
                    "A browser-internal or non-web address produced a domain")
    }
}

func checkDesktopFallbacks() throws {
    var sample = DesktopFeatures(appSwitches: 2)
    sample.titleStatus = .denied
    sample.domainStatus = .available
    sample.domain = "lessons.example.test"
    try require(sample.context(appID: "com.apple.Safari") == "lessons.example.test",
                "Revoking AX title access hid the browser domain")
    sample.titleStatus = .available
    sample.windowTitle = "公开课程"
    try require(sample.context(appID: "com.apple.Safari") == "公开课程",
                "A permitted focused window title did not take priority")
    sample.windowTitle = nil
    sample.domain = nil
    sample.domainStatus = .denied
    try require(sample.context(appID: "com.apple.Safari") == "com.apple.Safari" && sample.context(appID: nil) == nil,
                "Missing optional sources prevented app-level fallback")
}

func checkInputCounts() throws {
    var input = InputAccumulator()
    let initial = input.take(at: 9)
    try require(initial.keys + initial.clicks + initial.scrolls == 0 && initial.idleSeconds == nil,
                "A new input source fabricated an event or idle duration")
    input.record(.key, at: 10)
    input.record(.key, at: 10.25)
    input.record(.click, at: 10.5)
    input.record(.scroll, at: 10.75)
    input.record(.scroll, at: 10.5)
    input.record(.key, at: .nan)
    let active = input.take(at: 11)
    try require([active.keys, active.clicks, active.scrolls] == [2, 1, 1] &&
                active.lastInterval == 0.25 && active.idleSeconds == 0.25,
                "A source counted a stale event or lost event types or intervals")
    let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(active)) as? [String: Any]
    try require(Set(fields?.keys.map { $0 } ?? []) == ["keys", "clicks", "scrolls", "idleSeconds", "lastInterval"],
                "Input persistence contains fields beyond aggregate counts and timing")
    let quiet = input.take(at: 12)
    try require(quiet.keys + quiet.clicks + quiet.scrolls == 0 && quiet.lastInterval == nil && quiet.idleSeconds == 1.25,
                "An event was credited twice or an observed quiet second lost its elapsed idle time")
}

func checkSensitiveTitles() throws {
    for app in ["com.apple.mail", "com.apple.Passwords", "com.1password.1password", "com.microsoft.Outlook"] {
        try require(!DesktopPrivacy.permitsTitle(appID: app) && DesktopPrivacy.title("Synthetic private item", appID: app) == nil,
                    "Sensitive app titles should be filtered before sampling")
    }
    let browser = "com.google.Chrome"
    try require(DesktopPrivacy.title("  公开资料  ", appID: browser) == "公开资料", "An ordinary allowed title was discarded")
    for address in ["https://docs.example.test/q?token=s", "docs.example.test/path?q=s",
                    "docs.example.test:8443/path?q=s", "file:///Users/example/private",
                    "Some page — https://docs.example.test/private"] {
        try require(DesktopPrivacy.title(address, appID: browser) == nil, "A full web address leaked through AXTitle")
    }
}
