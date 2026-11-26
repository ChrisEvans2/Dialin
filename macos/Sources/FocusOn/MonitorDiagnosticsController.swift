import AppKit

/// Reads production monitoring state; opening this window never starts another camera.
final class MonitorDiagnosticsController {
    private(set) var window: NSWindow?
    private let values = NSTextField(wrappingLabelWithString: "尚未开始专注监测。")
    private var latest = "尚未开始专注监测。"

    func update(_ text: String) {
        latest = text
        if window?.isVisible == true { values.stringValue = text }
    }

    func show() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 710),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            panel.title = "Focus On · 监测诊断"
            panel.minSize = NSSize(width: 550, height: 400)
            panel.isReleasedWhenClosed = false
            let root = NSView(); panel.contentView = root
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
            scroll.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: root.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ])
            let document = NSView(); document.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = document
            let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 18
            stack.translatesAutoresizingMaskIntoConstraints = false; document.addSubview(stack)
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -24),
                stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
                stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
            ])
            let heading = NSTextField(labelWithString: "为什么还没提醒？")
            heading.font = .systemFont(ofSize: 21, weight: .semibold)
            values.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            values.isSelectable = true
            let note = NSTextField(wrappingLabelWithString: "AI 会结合当前任务与连续画面，推断可能专注或分神，并区分画面事实与推断依据。它看不到电脑屏幕内容，证据不足时返回不确定。此窗口只读，不保存画面。")
            note.font = .systemFont(ofSize: 13); note.textColor = .secondaryLabelColor
            for view in [heading, values, note] {
                stack.addArrangedSubview(view)
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            panel.center(); window = panel
        }
        values.stringValue = latest
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
}
