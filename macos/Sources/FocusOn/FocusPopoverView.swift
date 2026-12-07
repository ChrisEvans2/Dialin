import AppKit
import FocusCore

extension FocusSchedule {
    // Zero minutes is an editable UI state without a runnable native schedule.
    var isZeroDurationSetup: Bool {
        !running && startedAt == nil && sessionId == nil && elapsed == 0 &&
            phases.count == 1 && phases[0].kind == "focus" && phases[0].seconds == 0
    }
}

struct MenuBarSnapshot {
    var title: String
    var status: String
    var remaining: Int
    var duration: Int
    var round: Int
    var rounds: Int
    var running: Bool
    var hasSession: Bool
    var finished: Bool
    var isBreak: Bool
    var progress: Double

    var time: String { Self.clock(remaining) }
    var actionTitle: String { isBreak && !finished ? "跳过休息" : running ? "暂停" : finished ? "重新开始" : hasSession ? "继续专注" : "开始专注" }
    static func clock(_ seconds: Int) -> String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }

    static func make(schedule: FocusSchedule?, taskTitle: String, at now: Double) -> Self {
        let phases = schedule?.phases ?? [FocusPhase(kind: "focus", seconds: 1500)]
        var elapsed = schedule?.elapsed ?? 0
        if schedule?.running == true, let start = schedule?.startedAt { elapsed += max(0, now - start) }
        let total = phases.reduce(0) { $0 + $1.seconds }
        let finished = total > 0 && elapsed >= total
        var index = 0
        while index < phases.count - 1 && elapsed >= phases[index].seconds {
            elapsed -= phases[index].seconds
            index += 1
        }
        let phase = phases[index]
        let running = schedule?.running == true && !finished
        let hasSession = schedule?.sessionId != nil
        let status = finished ? "已完成" : !hasSession ? "准备开始" : !running ? "已暂停" : phase.kind == "break" ? "休息中" : "专注中"
        return Self(title: taskTitle.isEmpty ? "未设置任务" : taskTitle, status: status,
                    remaining: max(0, Int(ceil(phase.seconds - elapsed))), duration: Int(ceil(phase.seconds)),
                    round: phases.prefix(index + 1).filter { $0.kind == "focus" }.count,
                    rounds: phases.filter { $0.kind == "focus" }.count,
                    running: running, hasSession: hasSession, finished: finished, isBreak: phase.kind == "break",
                    progress: hasSession ? min(1, max(0, (phase.seconds - elapsed) / phase.seconds)) : 0)
    }
}

struct FocusPopoverPalette {
    let canvas: NSColor, text: NSColor, muted: NSColor, accent: NSColor, rest: NSColor, soft: NSColor, line: NSColor, onAccent: NSColor
    init(dark: Bool) {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        canvas = color(dark ? 0x232221 : 0xf7f7f3)
        text = color(dark ? 0xebebeb : 0x2d302d)
        muted = color(dark ? 0xababab : 0x757a73)
        accent = color(dark ? 0xd6e92f : 0x597e6f)
        rest = color(dark ? 0x7f96e3 : 0xa86234)
        soft = color(dark ? 0x333333 : 0xedf1eb)
        line = color(dark ? 0x3b3b3b : 0xe5e7e0)
        onAccent = color(dark ? 0x1b1a19 : 0xffffff)
    }
}

final class FocusPopoverView: NSView {
    let statusLabel = NSTextField(labelWithString: "")
    let roundsLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let timeLabel = NSTextField(labelWithString: "")
    let durationLabel = NSTextField(labelWithString: "")
    let toggleButton = HoverActionButton(title: "", target: nil, action: nil)
    let resetButton = HoverActionButton(title: "", target: nil, action: nil)
    let completeButton = HoverActionButton(title: "", target: nil, action: nil)
    private let track = NSView()
    private let fill = NSView()
    var onToggle: (() -> Void)?
    var onReset: (() -> Void)?
    var onComplete: (() -> Void)?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 272, height: 184))
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        for view in [titleLabel, timeLabel, durationLabel, statusLabel, roundsLabel, track, toggleButton, resetButton, completeButton] {
            addSubview(view)
        }
        track.addSubview(fill)
        for view in [track, fill] { view.wantsLayer = true }
        track.layer?.cornerRadius = 3
        fill.layer?.cornerRadius = 3
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        for label in [statusLabel, roundsLabel, durationLabel] { label.font = .systemFont(ofSize: 11, weight: .medium) }
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        roundsLabel.alignment = .right
        durationLabel.alignment = .right
        for button in [toggleButton, resetButton, completeButton] {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 8
            button.layer?.borderWidth = 1
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.setButtonType(.momentaryChange)
            button.target = self
        }
        toggleButton.action = #selector(toggle)
        toggleButton.imagePosition = .imageLeft
        toggleButton.imageHugsTitle = true
        resetButton.action = #selector(reset)
        resetButton.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "重置整个专注计时")
        resetButton.imagePosition = .imageOnly
        resetButton.toolTip = "重置整个专注计时，返回第一轮"
        resetButton.setAccessibilityLabel("重置整个专注计时")
        completeButton.action = #selector(completeTask)
        completeButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "完成当前任务")
        completeButton.imagePosition = .imageOnly
        completeButton.toolTip = "完成当前任务"
        completeButton.setAccessibilityLabel("完成当前任务")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggle() { onToggle?() }
    @objc private func reset() { onReset?() }
    @objc private func completeTask() { onComplete?() }

    func render(_ state: MenuBarSnapshot, dark: Bool, busy: Bool, hasTask: Bool) {
        let palette = FocusPopoverPalette(dark: dark)
        let resting = state.isBreak && !state.finished
        let accent = resting ? palette.rest : palette.accent
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        layer?.backgroundColor = palette.canvas.cgColor
        layer?.borderColor = palette.line.cgColor
        statusLabel.stringValue = state.status
        roundsLabel.stringValue = "第 \(state.round) / \(state.rounds) 轮"
        titleLabel.stringValue = state.title
        titleLabel.toolTip = state.title
        timeLabel.stringValue = state.time
        durationLabel.stringValue = "/ \(MenuBarSnapshot.clock(state.duration))"
        for label in [statusLabel, roundsLabel, durationLabel] { label.textColor = palette.muted }
        titleLabel.textColor = palette.text
        timeLabel.textColor = palette.text
        track.layer?.backgroundColor = palette.line.cgColor
        fill.layer?.backgroundColor = accent.cgColor
        // Match the dial: remaining time shrinks the bar; reset leaves it empty.
        titleLabel.frame = NSRect(x: 16, y: 12, width: 240, height: 38)
        timeLabel.frame = NSRect(x: 14, y: 50, width: 176, height: 42)
        durationLabel.frame = NSRect(x: 192, y: 67, width: 64, height: 18)
        statusLabel.frame = NSRect(x: 16, y: 94, width: 132, height: 18)
        roundsLabel.frame = NSRect(x: 156, y: 94, width: 100, height: 18)
        track.frame = NSRect(x: 16, y: 120, width: 240, height: 5)
        fill.frame = NSRect(x: 0, y: 0, width: track.bounds.width * state.progress, height: track.bounds.height)
        resetButton.isHidden = resting || !state.hasSession
        completeButton.isHidden = resting || !hasTask
        let secondary = [resetButton, completeButton].filter { !$0.isHidden }
        let primaryWidth = 240 - CGFloat(secondary.count) * 42
        toggleButton.frame = NSRect(x: 16, y: 138, width: primaryWidth, height: 32)
        for (index, button) in secondary.enumerated() {
            button.frame = NSRect(x: 16 + primaryWidth + 8 + CGFloat(index) * 42, y: 138, width: 34, height: 32)
        }
        toggleButton.nextKeyView = secondary.first ?? toggleButton
        resetButton.nextKeyView = completeButton.isHidden ? toggleButton : completeButton
        completeButton.nextKeyView = toggleButton
        toggleButton.title = state.actionTitle
        toggleButton.setAccessibilityLabel(state.actionTitle)
        toggleButton.image = NSImage(systemSymbolName: resting ? "forward.end.fill" : state.running ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        toggleButton.contentTintColor = state.running && !resting ? palette.text : palette.onAccent
        toggleButton.layer?.backgroundColor = (state.running && !resting ? palette.soft : accent).cgColor
        toggleButton.layer?.borderColor = (state.running && !resting ? palette.line : accent).cgColor
        for button in [resetButton, completeButton] {
            button.contentTintColor = palette.muted
            button.layer?.backgroundColor = palette.canvas.cgColor
            button.layer?.borderColor = palette.line.cgColor
        }
        toggleButton.isEnabled = !busy && state.duration > 0
        resetButton.isEnabled = !resetButton.isHidden && !busy
        completeButton.isEnabled = !completeButton.isHidden && !busy
    }
}
