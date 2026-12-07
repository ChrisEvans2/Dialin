import AppKit
import Darwin
import Foundation
import FocusCore

public enum DesktopPrivacy {
    private static let browserIDs: Set<String> = {
        let handlers = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
        let identifiers = handlers.compactMap { Bundle(url: $0)?.bundleIdentifier }
        return Set((identifiers + WindowContext.browsers).map { $0.lowercased() })
    }()

    public static func isBrowser(_ appID: String) -> Bool { browserIDs.contains(appID.lowercased()) }
    public static func domain(from address: String) -> String? {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host else { return nil }
        return normalizedHost(host)
    }

    private static func normalizedHost(_ raw: String) -> String? {
        var host = raw.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.contains(":") {
            if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            var address = in6_addr()
            return inet_pton(AF_INET6, host, &address) == 1 ? host : nil
        }
        var components = URLComponents()
        components.scheme = "https"; components.host = host
        guard let ascii = components.url?.host, SceneProfile.isDomain(ascii) else { return nil }
        return ascii.lowercased()
    }

    public static func permitsTitle(appID: String) -> Bool {
        let id = appID.lowercased()
        let sensitive = ["com.apple.mail", "com.apple.ichat", "com.apple.mobilesms", "com.apple.passwords",
                         "com.apple.keychainaccess", "com.apple.wallet", "com.apple.facetime",
                         "com.microsoft.outlook", "com.tinyspeck.slackmacgap", "com.tencent.xinwechat",
                         "org.signal.signal-desktop", "com.hnc.discord", "org.telegram.desktop", "ru.keepcoder.telegram"]
        return !sensitive.contains(id) && !["1password", "bitwarden", "lastpass", "keepass", "dashlane", "protonmail"]
            .contains(where: { id.contains($0) })
    }

    public static func title(_ raw: String?, appID: String) -> String? {
        guard permitsTitle(appID: appID), let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A browser sometimes displays the location itself as the title. Never persist that location.
        guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil,
              value.range(of: #"(?:[a-z][a-z0-9+.\-]*://|(?:^|\s)(?:localhost|\[[a-f0-9:]+\]|(?:[\w-]+\.)+[\w-]+)(?::[0-9]+)?[/?#]|(?:^|\s)(?:file|data|about|mailto):)"#,
                          options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return String(value.prefix(240))
    }
}
