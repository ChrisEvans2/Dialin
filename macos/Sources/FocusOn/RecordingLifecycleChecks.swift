import AppKit
import Foundation
import WebKit
import FocusCore
import FocusStorage

func checkRecordingPresentation(require: (Bool, String) throws -> Void) throws {
    // The real reminder window and native timer, using only a disposable DB and a fake App ID.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let url = scratch.appendingPathComponent("pilot.sqlite3")
    var time = 0.0, wallCorrection = 0.0, foreground = "test.watched"
    let manager = FocusSessionManager(epochTime: { time + wallCorrection }, uptime: { time }, automaticTicks: false)
    let recorder = try SessionRecording(url: url, rules: RecordingRules(watchedApp: foreground, strategy: .dwell),
                                        sampleDesktop: { _ in (foreground, nil) }) { _, _ in }
    manager.recording = recorder
    defer { manager.shutdown() }
    let phases = [FocusPhase(kind: "focus", seconds: 90)]
    func schedule(_ id: String) -> FocusSchedule {
        FocusSchedule(running: true, startedAt: 0, elapsed: 0, phases: phases, monitoring: false, sessionId: id)
    }
    var events: [String] = []
    manager.onDistraction = { id, _, _ in events.append(id) }
    manager.synchronize(schedule("first"))
    manager.synchronize(schedule("pilot"))
    try require(!manager.synchronize(schedule("first")) && manager.schedule?.sessionId == "pilot",
                "Late bridge snapshots cannot replace the active native schedule")
    for second in 1...31 { time = Double(second); manager.tick() }
    try require(recorder.pilotPet.visible && !manager.reminder.visible && events.count == 1,
                "Only the selected pilot shows a real pet, once, with camera and AI disabled")
    foreground = "test.other"
    time += 1
    manager.tick()
    let recording = try RecordingStore(url: url, readOnly: true).recording("pilot#0")
    try require(!recorder.pilotPet.visible && recording.reminders.map(\.id) == events &&
                recording.reminders.first?.second == 30,
                "The offline display event matches the one delivered to task history")

    foreground = "test.watched"
    let phasesWithBreak = [FocusPhase(kind: "focus", seconds: 20), FocusPhase(kind: "break", seconds: 10),
                           FocusPhase(kind: "focus", seconds: 60)]
    manager.synchronize(FocusSchedule(running: true, startedAt: time, elapsed: 0, phases: phasesWithBreak,
                                      monitoring: false, sessionId: "clock-adjustment"))
    for _ in 0..<61 { time += 1; manager.tick() }
    try require(recorder.pilotPet.visible, "The second focus phase can independently present its pilot reminder")
    wallCorrection = -36
    manager.tick()
    try require(!recorder.pilotPet.visible, "Rolling the clock back into a break dismisses the focus reminder")
}

@MainActor
func checkDesktopPetPresentation(require: (Bool, String) throws -> Void) async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: scratch) }
    var time = 0.0, domain = "reddit.com"
    var app = "com.apple.Safari", activations = 0, blockedSwitches = 0
    let manager = FocusSessionManager(epochTime: { time }, uptime: { time }, automaticTicks: false)
    let recorder = try SessionRecording(url: scratch.appendingPathComponent("desktop.sqlite3"), rules: RecordingRules(),
        sampleDesktop: { _ in
            var desktop = DesktopFeatures(appSwitches: activations)
            desktop.blockedAppSwitches = blockedSwitches
            desktop.domainStatus = .available
            desktop.domain = domain
            return (app, desktop)
        }, clock: { time }) { _, _ in }
    manager.recording = recorder
    defer { manager.shutdown() }
    let phases = [FocusPhase(kind: "focus", seconds: 121), FocusPhase(kind: "break", seconds: 3), FocusPhase(kind: "focus", seconds: 180)]
    let schedule = FocusSchedule(running: true, startedAt: 0, elapsed: 0, phases: phases, monitoring: false, sessionId: "desktop")
    var events: [String] = []
    manager.onDistraction = { id, _, _ in events.append(id) }
    manager.synchronize(schedule)
    recorder.coordinator.nextRules = RecordingRules(strongSeconds: 15, strategy: .desktop)
    func advance(_ seconds: ClosedRange<Int>) {
        for second in seconds { time = Double(second); manager.tick() }
    }
    advance(1...119)
    try require(recorder.coordinator.proposedBudgetID != nil && !recorder.pilotPet.visible && events.isEmpty,
                "Shadow mode records a weak-budget candidate without presenting a pet")
    advance(120...243)
    manager.tick()
    try require(recorder.pilotPet.visible && recorder.pilotPet.gentle && recorder.pilotPet.feedbackPanels.isEmpty && !recorder.pilotPet.panels.isEmpty &&
                recorder.pilotPet.panels.allSatisfy { $0.ignoresMouseEvents && !$0.canBecomeKey } && events.isEmpty,
                "The next phase shows one nonactivating budget expression without counting a strong distraction")
    let gentlePanels = recorder.pilotPet.panels
    for _ in 0..<50 where !recorder.pilotPet.panels.isEmpty {
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    try require(!recorder.pilotPet.visible && recorder.pilotPet.panels.isEmpty && gentlePanels.allSatisfy { !$0.isVisible },
                "The budget expression leaves the screen and releases its panels at its dismissal deadline")
    domain = "tiktok.com"
    advance(244...261)
    manager.tick()
    try require(recorder.pilotPet.visible && !recorder.pilotPet.gentle && !manager.reminder.visible && events.count == 1,
                "Sustained restricted desktop use shows one strong reminder after the budget expression")
    domain = "work.example"
    advance(262...262)
    let saved = try recorder.store.recording("desktop#2")
    let shadow = try recorder.store.recording("desktop#0")
    try require(!recorder.pilotPet.visible && shadow.reminders.isEmpty && saved.reminders.map(\.second) == [119, 135] &&
                saved.reminders.first?.id == "desktop#2/budget-119" && saved.reminders.last?.id == events.first,
                "Allowed activity dismisses the pet and SQLite distinguishes the actual expression and strong reminder")
    domain = "tiktok.com"
    advance(263...279)
    let keyWindow = NSApp.keyWindow
    let actionPanels = recorder.pilotPet.feedbackPanels
    let buttons = actionPanels.first?.contentView?.subviews
        .compactMap { $0 as? NSStackView }.first?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
    try require(actionPanels.count == recorder.pilotPet.panels.count && !actionPanels.isEmpty &&
                actionPanels.allSatisfy { !$0.ignoresMouseEvents && !$0.canBecomeKey && !$0.canBecomeMain &&
                    $0.styleMask.contains(.nonactivatingPanel) && $0.frame.size == ReminderFeedbackView.size } &&
                recorder.pilotPet.panels.allSatisfy(\.ignoresMouseEvents) &&
                buttons.map(\.title) == ["回去专注", "我在专注"] &&
                buttons.allSatisfy { $0.acceptsFirstMouse(for: nil) && !$0.needsPanelToBecomeKey },
                "Only the nonactivating action bubble accepts clicks")
    buttons.first { $0.title == "我在专注" }?.performClick(nil)
    buttons.first { $0.title == "回去专注" }?.performClick(nil)
    advance(280...285)
    let feedback = try recorder.store.recording("desktop#2").labels
    try require(!recorder.pilotPet.visible && recorder.pilotPet.feedbackPanels.isEmpty &&
                actionPanels.allSatisfy { !$0.isVisible } && NSApp.keyWindow === keyWindow &&
                feedback.count == 1 && feedback.first?.segmentID == "s154" && feedback.first?.value == "focused",
                "Clicking a strong reminder records one answer, keeps keyboard focus and suppresses that episode")
    func actions() -> [NSButton] {
        recorder.pilotPet.feedbackPanels.first?.contentView?.subviews
            .compactMap { $0 as? NSStackView }.first?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
    }
    recorder.coordinator.nextRules = RecordingRules(switchThreshold: 2, strategy: .desktop)
    recorder.activityLists = ActivityLists(blocked: ["test.first", "test.second"])
    domain = "work.example"
    app = "test.first"
    time = 286
    manager.synchronize(FocusSchedule(running: true, startedAt: time, elapsed: 0,
        phases: [.init(kind: "focus", seconds: 50)], monitoring: false, sessionId: "feedback-switch"))
    app = "test.second"
    advance(287...287)
    app = "test.first"
    advance(288...288)
    let original = actions()
    app = "test.second"; activations = 3; blockedSwitches = 1
    advance(289...289)
    let replacement = actions()
    original.last?.performClick(nil)
    let stale = try recorder.store.recording("feedback-switch#0")
    replacement.first?.performClick(nil)
    let latest = try recorder.store.recording("feedback-switch#0")
    try require(!original.isEmpty && !replacement.isEmpty && original.last !== replacement.last && stale.labels.isEmpty &&
                latest.reminders.map(\.id) == ["feedback-switch#0/s2", "feedback-switch#0/s3"] &&
                latest.labels.first?.segmentID == "s3" && latest.labels.first?.value == "distracted",
                "A replacement strong alert discards stale buttons and writes feedback to the new segment")
}

extension AppDelegate {
    @MainActor
    func checkRecordedDeadline(_ id: String, in store: RecordingStore, require: (Bool, String) throws -> Void) async throws {
        // Resume the same WK session close to its deadline. Both native and web clocks
        // then advance normally, including the completion acknowledgement.
        _ = try await webView.evaluateJavaScript("""
        (() => {
          const s = JSON.parse(localStorage.getItem('focus-on.v1')).session;
          const remaining = (s.minutes * 60 - s.elapsed) * 1000;
          const clock = Date.now;
          try {
            Date.now = () => clock() - remaining + 2400;
            document.querySelector('.start-button').click();
          } finally { Date.now = clock; }
        })()
        """)
        let done = try await recordingUIShows("""
            (() => {
              const state = JSON.parse(localStorage.getItem('focus-on.v1'));
              const slider = document.querySelector('[role=slider]');
              return state.session?.done && state.stats.count === 1 &&
                state.tasks[0].focusSeconds === state.session.minutes * 60 &&
                slider?.getAttribute('aria-valuenow') === String(state.minutes) &&
                document.querySelector('.dial-time').textContent === String(state.minutes).padStart(2, '0') + ':00' &&
                !document.querySelector('.reset-button');
            })()
            """)
        try require(done, "The native deadline settles once and restores the configured, editable dial in WKWebView")
        let completed = try store.recording(id)
        let replay = RecordingReplay.run(features: completed.features, rules: completed.round.rules,
                                         coveredSeconds: completed.round.coveredSeconds)
        try require(completed.round.status == "ended" && completed.features.count >= 3 &&
                    completed.segments.contains { $0.reason == "missing-samples" } && replay == completed.segments,
                    "The finished round retains its real samples and replays its unobserved gap")
        _ = try await webView.evaluateJavaScript("document.querySelector('.recap-trigger').click()")
        let recap = try await recordingUIShows("""
            document.querySelector('.recap-dialog[open] .recap-summary')?.textContent.includes('实际时长 25 分钟')
            """)
        try require(recap, "The bundled end-of-round recap loads the native timeline and actual duration")
        _ = try await webView.evaluateJavaScript("""
            document.querySelector('.recap-clips header button').click()
            """)
        try require(try await recordingUIShows("!!document.querySelector('.recap-actions button')"),
                    "Observed fragments can be labeled from the complete list")
        _ = try await webView.evaluateJavaScript("document.querySelector('.recap-actions button').click()")
        try require(try await recordingUIShows("document.querySelector('.recap-label')?.textContent === '已标为专注'") &&
                    store.recording(id).labels.first?.value == "focused",
                    "Feedback in the bundled recap is acknowledged after the selected segment is saved to SQLite")
        _ = try await webView.evaluateJavaScript("document.querySelector('.recap-heading button').click()")
        _ = try await webView.evaluateJavaScript("document.querySelector('.history-toggle').click()")
        let history = try await recordingUIShows("document.querySelector('.home-page').hidden && document.querySelectorAll('.chart-day').length === 7")
        try require(history, "The toolbar opens the dated seven-day history in the bundled app")
        _ = try await webView.evaluateJavaScript("document.querySelector('.history-total').click()")
        let detail = try await recordingUIShows("""
            !!document.querySelector('.usage-rows [title="com.focuson.fixture"]') &&
            !!document.querySelector('.unknown-usage')
            """)
        try require(detail, "The chosen round shows the actual recorded foreground app and its unknown interval from SQLite")
        _ = try await webView.evaluateJavaScript("document.querySelector('[aria-label=返回任务历史]').click()")
        let returned = try await recordingUIShows("document.activeElement === document.querySelector('.history-total')")
        try require(returned, "Left returns to the chosen day and restores focus to its duration")
        _ = try await webView.evaluateJavaScript("document.querySelector('.history-toggle').click()")
        let home = try await recordingUIShows("""
            !document.querySelector('#task-history') && document.activeElement === document.querySelector('.history-toggle') &&
            JSON.parse(localStorage.getItem('focus-on.v1')).stats.count === 1
            """)
        try require(home, "The toolbar returns to the timer without settling a second time")
    }

    @MainActor
    private func recordingUIShows(_ expression: String) async throws -> Bool {
        for _ in 0..<60 {
            if try await webView.evaluateJavaScript(expression) as? Bool == true { return true }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}
