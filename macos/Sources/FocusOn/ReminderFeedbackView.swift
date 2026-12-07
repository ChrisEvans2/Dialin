import AppKit
import FocusStorage

private final class FeedbackButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

final class ReminderFeedbackView: NSVisualEffectView {
    static let size = NSSize(width: 228, height: 48)
    private let submit: (FocusFeedback) -> Void

    init(submit: @escaping (FocusFeedback) -> Void) {
        self.submit = submit
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        let back = FeedbackButton(title: "回去专注", target: self, action: #selector(returnToTask))
        let focused = FeedbackButton(title: "我在专注", target: self, action: #selector(confirmFocus))
        for button in [back, focused] {
            button.bezelStyle = .rounded
            button.controlSize = .regular
            button.font = .systemFont(ofSize: 13, weight: .medium)
        }
        let actions = NSStackView(views: [back, focused])
        actions.distribution = .fillEqually
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        addSubview(actions)
        NSLayoutConstraint.activate([
            actions.centerYAnchor.constraint(equalTo: centerYAnchor),
            actions.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { nil }

    @objc private func returnToTask() { submit(.distracted) }
    @objc private func confirmFocus() { submit(.focused) }
}
