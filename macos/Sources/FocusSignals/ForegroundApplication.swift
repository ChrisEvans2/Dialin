import AppKit

public enum ForegroundApplication {
    public static func bundleID() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }
}
