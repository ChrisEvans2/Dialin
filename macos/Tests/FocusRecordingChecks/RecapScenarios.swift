import FocusCore
import FocusRecording
import FocusStorage
import Foundation

func checkRecapFeedback() throws {
    try withTemporaryDatabase { url in
        let store = try RecordingStore(url: url)
        let epoch = Date().timeIntervalSince1970
        let browser = "com.apple.Safari"
        var site = "reddit.com"
        let coordinator = RecordingCoordinator(store: store, rules: RecordingRules(strongSeconds: 15, strategy: .desktop)) { _ in
            var desktop = DesktopFeatures()
            desktop.domainStatus = .available
            desktop.domain = site
            return (browser, desktop)
        }
        coordinator.activityLists = ActivityLists(allowed: ["work.example"], blocked: ["video.example"])
        let schedule = FocusSchedule(running: true, startedAt: epoch, elapsed: 0,
            phases: [.init(kind: "focus", seconds: 35), .init(kind: "break", seconds: 4), .init(kind: "focus", seconds: 20)],
            monitoring: false, sessionId: "review")
        func tick(_ second: Int) throws {
            try coordinator.update(schedule: schedule, at: epoch + Double(second), uptime: Double(second))
        }
        for second in 0..<7 { try tick(second) }
        site = "video.example"
        for second in 7...24 { try tick(second) }
        let id = "review#0"
        let reminder = "review#0/s22"
        try require(coordinator.proposedReminderID == reminder, "A strong reminder lost its stable round and segment ID")
        try require((try? store.focusRecap(roundID: id)) == nil, "An ongoing recording was offered as a completed recap")
        try coordinator.recordReminder(id: reminder, source: coordinator.ruleVersion, at: epoch + 24)
        try require(try !coordinator.recordFeedback(reminderID: "review#0/s0", value: .focused, at: epoch + 24),
                    "A stale reminder labeled another piece of the active round")
        try require(try coordinator.recordFeedback(reminderID: reminder, value: .focused, at: epoch + 24),
                    "The visible strong reminder failed to write feedback")
        try require(try coordinator.recordFeedback(reminderID: reminder, value: .distracted, at: epoch + 24.25),
                    "A duplicate request for the same reminder was not acknowledged")
        site = "work.example"
        for second in 25..<30 { try tick(second) }
        try tick(35)
        try store.label(roundID: id, segmentID: "s30", value: "focused")
        try require(try !coordinator.recordFeedback(reminderID: reminder, value: .distracted, at: epoch + 35),
                    "A delayed reminder click changed the finished round")

        let reader = try RecordingStore(url: url, readOnly: true)
        let review = try reader.focusRecap(roundID: id)
        try require(review.seconds == 35 && review.segments.map(\.state) == [.distracted, .unknown, .focused, .focused, .unknown],
                    "Recap lost a restricted candidate, showed unobserved time as focus, or ignored the user's correction")
        let budget = review.segments.reduce(0) { $0 + $1.budgetSeconds }
        try require(budget == 3.5 && review.segments.first?.endSecond == 7 && review.segments.last?.canLabel == false &&
                    review.segments.last?.label == nil,
                    "Recap collapsed weighted time into elapsed time or allowed feedback on a sampling gap")
        let before = try reader.recording(id)
        try requireLiveReplayAgreement(before)
        let feedback = try store.saveFeedback(roundID: id, segmentID: "s22", value: .distracted)
        try require(feedback == .focused, "Recap overwrote explicit feedback from the reminder")
        try require((try? store.saveFeedback(roundID: id, segmentID: "s30", value: .distracted)) == nil,
                    "The bridge labeled an unobserved interval")
        _ = try store.saveFeedback(roundID: id, segmentID: "s0", value: .distracted)
        try tick(39)
        try tick(59)
        _ = try store.saveFeedback(roundID: "review#2", segmentID: "s0", value: .focused)
        let after = try reader.recording(id)
        try require(after.labels.count == 3 && after.labels.first(where: { $0.segmentID == "s0" })?.value == "distracted" &&
                    after.segments == before.segments && after.reminders == before.reminders,
                    "Feedback crossed round IDs or rewrote the original observations and reminder history")
    }
}
