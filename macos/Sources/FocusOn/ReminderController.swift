import AppKit
import FocusStorage

final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ReminderController {
    private(set) var panels: [PetPanel] = []
    private(set) var feedbackPanels: [PetPanel] = []
    private var feedback: ((FocusFeedback) -> Void)?
    private var identity: String?
    private var animation: Timer?
    private var generation = 0
    private var shownAt = 0.0
    private var isShowing = false
    private var screenObserver: NSObjectProtocol?
    private var motionObserver: NSObjectProtocol?
    private let isPhaseReminder: Bool
    private var dismissal: DispatchWorkItem?
    private var dismissAt = 0.0
    private(set) var message: String?
    private(set) var gentle = false
    var isAnimating: Bool { animation?.isValid == true }
    var theme: PetTheme = .light {
        didSet {
            for panel in panels { (panel.contentView as? PetCompanionView)?.theme = theme }
            for panel in feedbackPanels { panel.appearance = feedbackAppearance }
        }
    }
    private var feedbackAppearance: NSAppearance? { NSAppearance(named: theme == .dark ? .darkAqua : .aqua) }

    init(isPhaseReminder: Bool = false) {
        self.isPhaseReminder = isPhaseReminder
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isShowing else { return }
            let message = self.message
            let feedback = self.feedback
            let identity = self.identity
            let remaining = max(0, self.dismissAt - ProcessInfo.processInfo.systemUptime)
            self.hide(immediate: true)
            self.show(message: message, duration: remaining, gentle: self.gentle, identity: identity, feedback: feedback)
        }
        motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.updateMotion() }
    }

    deinit {
        animation?.invalidate()
        dismissal?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
        (panels + feedbackPanels).forEach { $0.orderOut(nil) }
    }
    func show(message: String? = nil, duration: Double = 10, gentle: Bool = false,
              identity: String? = nil, feedback: ((FocusFeedback) -> Void)? = nil) {
        guard !isShowing || self.message != message || self.gentle != gentle || self.identity != identity else { return }
        hide(immediate: true)
        self.message = message
        self.gentle = gentle
        self.feedback = feedback
        self.identity = identity
        generation += 1; isShowing = true; shownAt = ProcessInfo.processInfo.systemUptime
        // Keep the companion visible on external displays without moving or activating any app.
        panels = NSScreen.screens.map { screen in
            let frame: NSRect
            if gentle {
                let area = screen.visibleFrame
                frame = NSRect(x: area.maxX - 142, y: area.minY + 12, width: 130, height: 100)
            } else if isPhaseReminder {
                let area = screen.visibleFrame, size = PhaseReminderView.reminderSize
                frame = NSRect(x: area.maxX - size.width, y: (area.minY + area.height * 0.22).rounded(),
                               width: size.width, height: size.height)
            } else {
                let area = screen.frame, size = PetCompanionView.canvasSize
                frame = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
            }
            let panel = PetPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
            let bounds = NSRect(origin: .zero, size: frame.size)
            let pet: PetCompanionView = isPhaseReminder ? PhaseReminderView(frame: bounds, message: message ?? "") : PetCompanionView(frame: bounds)
            pet.theme = theme
            pet.gentle = gentle
            pet.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.contentView = pet
            panel.alphaValue = 0; panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
                panel.animator().alphaValue = 1
            }
            return panel
        }
        if let feedback {
            feedbackPanels = NSScreen.screens.map { screen in
                let area = screen.visibleFrame
                let size = ReminderFeedbackView.size
                let frame = NSRect(x: area.midX - size.width / 2, y: max(area.minY + 10, screen.frame.midY - 234),
                                   width: size.width, height: size.height)
                let panel = PetPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
                panel.level = .floating
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                panel.becomesKeyOnlyIfNeeded = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
                panel.appearance = feedbackAppearance
                panel.contentView = ReminderFeedbackView(submit: feedback)
                panel.orderFrontRegardless()
                return panel
            }
        }
        updateMotion()
        if isPhaseReminder || gentle {
            dismissAt = shownAt + duration
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            dismissal = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    private func updateMotion() {
        animation?.invalidate(); animation = nil
        guard isShowing else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for panel in panels {
            if let pet = panel.contentView as? PetCompanionView {
                pet.reducedMotion = reduced
                pet.time = ProcessInfo.processInfo.systemUptime - shownAt
                pet.needsDisplay = true
            }
        }
        guard !reduced else { return }
        animation = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] _ in
            guard let self else { return }
            for panel in self.panels {
                if let pet = panel.contentView as? PetCompanionView {
                    pet.time = ProcessInfo.processInfo.systemUptime - self.shownAt
                    pet.needsDisplay = true
                }
            }
        }
        animation?.tolerance = 0.008
        RunLoop.main.add(animation!, forMode: .common)
    }
    func hide(immediate: Bool = false) {
        guard isShowing || immediate else { return }
        isShowing = false; generation += 1
        feedback = nil
        identity = nil
        feedbackPanels.forEach { $0.orderOut(nil) }
        feedbackPanels.removeAll()
        dismissal?.cancel(); dismissal = nil
        let token = generation
        animation?.invalidate(); animation = nil
        guard !panels.isEmpty else { return }
        if immediate {
            panels.forEach { $0.orderOut(nil) }; panels.removeAll(); return
        }
        let fading = panels
        for panel in fading { (panel.contentView as? PetCompanionView)?.returning = true; panel.contentView?.needsDisplay = true }
        let fadeDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 0.25
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            fading.forEach { $0.animator().alphaValue = 0 }
        }
        // WindowServer can defer animation completions while the screen is locked.
        // The panel's lifetime still ends at the native dismissal deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + fadeDuration) { [weak self] in
            fading.forEach { $0.orderOut(nil) }
            if self?.generation == token { self?.panels.removeAll() }
        }
    }
    var visible: Bool { isShowing }
}
