import AppKit
import ApplicationServices
import FocusCore

public struct ContextValue {
    public let status: SignalStatus
    public let value: String?
    public let tabTitle: String?
    public init(status: SignalStatus, value: String? = nil, tabTitle: String? = nil) {
        self.status = status; self.value = value; self.tabTitle = tabTitle
    }
}

enum WindowContext {
    static func title(pid: pid_t, appID: String) -> ContextValue {
        guard DesktopPrivacy.permitsTitle(appID: appID) else { return ContextValue(status: .filtered) }
        guard AXIsProcessTrusted() else { return ContextValue(status: .denied) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return ContextValue(status: .unavailable) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return ContextValue(status: .unavailable) }
        let focused = window as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.25)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXTitleAttribute as CFString, &raw) == .success,
              let clean = DesktopPrivacy.title(raw as? String, appID: appID) else { return ContextValue(status: .unavailable) }
        return ContextValue(status: .available, value: clean)
    }

    static let browsers = ["com.apple.Safari", "com.google.Chrome"]

    static func automationStatus(_ appID: String, ask: Bool = false) -> OSStatus {
        let descriptor = NSAppleEventDescriptor(bundleIdentifier: appID)
        return withExtendedLifetime(descriptor) {
            guard let target = descriptor.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, ask)
        }
    }

    static func domain(pid: pid_t, appID: String, ask: Bool, includeTitle: Bool, valid: () -> Bool) -> ContextValue {
        guard valid(), browsers.contains(appID) else { return ContextValue(status: .unavailable) }
        guard automationStatus(appID, ask: ask) == noErr else { return ContextValue(status: .denied) }
        guard valid(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return ContextValue(status: .unavailable) }
        let safari = appID == "com.apple.Safari"
        let tab = safari ? "current tab" : "active tab"
        let readTitle = includeTitle && AXIsProcessTrusted()
        let caption = readTitle ? """
            set tabCaption to \(safari ? "name" : "title") of sampledTab
            if (URL of sampledTab) is not tabAddress then return ""
            """ : ""
        // Both the target and the command come from the two fixed browser adapters above.
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let script = """
        use framework "Foundation"
        if application id "\(appID)" is not running then return ""
        set tabCaption to ""
        tell application id "\(appID)"
            with timeout of 1 seconds
                set sampledTab to \(tab) of front window
                set tabAddress to URL of sampledTab
                \(caption)
            end timeout
        end tell
        set parts to current application's NSURLComponents's componentsWithString:tabAddress
        if parts is missing value then return ""
        set webScheme to parts's |scheme|()
        if webScheme is missing value then return ""
        if (webScheme as text) is not in {"http", "https"} then return ""
        set domainName to parts's |host|()
        if domainName is missing value then return ""
        set hostname to domainName as text
        if hostname contains ":" and hostname does not start with "[" then set hostname to "[" & hostname & "]"
        return (webScheme as text) & "://" & hostname & linefeed & tabCaption
        """
        process.arguments = ["-e", script]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard valid() else { return ContextValue(status: .unavailable) }
        do { try process.run() } catch { return ContextValue(status: .unavailable) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard valid(), process.terminationStatus == 0, let output = String(data: data, encoding: .utf8),
              let newline = output.firstIndex(of: "\n"), let host = DesktopPrivacy.domain(from: String(output[..<newline]))
        else { return ContextValue(status: .unavailable) }
        let title = readTitle && AXIsProcessTrusted()
            ? DesktopPrivacy.title(String(output[output.index(after: newline)...]), appID: appID) : nil
        return ContextValue(status: .available, value: host, tabTitle: title)
    }
}
