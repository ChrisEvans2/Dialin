import Foundation
import FocusCore
import FocusStorage

/// All inputs come from the native timer, including when the web view is hidden.
public final class RecordingCoordinator {
    private final class Active {
        let round: RecordedRound
        var engine: RecordingRuleEngine
        var taskID: String?
        var profileTaskID: String?
        var profile: SceneProfile?
        var status = "running"
        var breakBefore = true
        var anchorElapsed, anchorUptime, lastWall, lastUptime: Double
        var covered: Int
        init(_ recording: RoundRecording, at time: Double, uptime: Double, elapsed: Double) {
            round = recording.round
            taskID = round.taskID
            if let change = recording.sceneChanges.last {
                profileTaskID = change.taskID; profile = change.profile
            } else {
                profileTaskID = recording.features.last?.taskId; profile = recording.features.last?.sceneProfile
            }
            covered = round.coveredSeconds
            anchorElapsed = max(elapsed, Double(recording.features.last?.second ?? 0))
            anchorUptime = uptime
            lastWall = time
            lastUptime = uptime
            engine = RecordingRuleEngine(rules: round.rules)
            for tick in recording.features { _ = engine.ingest(tick) }
        }

        func sampleSecond(elapsed: Double, wall: Double, uptime: Double) -> Int {
            let wallAdjustment = (wall - lastWall) - (uptime - lastUptime)
            if abs(wallAdjustment) > 1.75 {
                // A forward jump can skip schedule seconds. A backward jump must not
                // stall sampling until the system clock catches up.
                anchorElapsed = max(elapsed, anchorElapsed + (uptime - anchorUptime))
                anchorUptime = uptime
                if wallAdjustment > 0 { breakBefore = true }
            }
            lastWall = wall
            lastUptime = uptime
            return Int(anchorElapsed + max(0, uptime - anchorUptime))
        }
    }

    private let store: RecordingStore
    public var nextRules: RecordingRules
    public var activityLists = ActivityLists()
    public var resolveTitle: ((FocusSchedule, String?, DesktopFeatures?, ActivityLists, Double) -> TitleAssessment?)?
    public var attentionWindows: AttentionWindows? { active?.engine.windows }
    private let sampleDesktop: (Double) -> (String?, DesktopFeatures?)
    private var active: Active?
    private var previousSchedule: FocusSchedule?
    private var currentSessionID: String?
    private var lastFocusIndex = -1
    private var nextCleanup: Double?
    private struct PendingReminder {
        let roundID, id, source: String
        let time: Double
        let second: Int
    }
    private var pendingReminders: [PendingReminder] = []
    public var ruleVersion: String { active?.round.rules.version ?? nextRules.version }
    public var strategy: ReminderStrategy { active?.round.rules.strategy ?? .legacy }
    public var proposedReminderID: String? {
        guard let active, active.status == "running", !active.breakBefore,
              let segmentID = active.engine.strongSegmentID else { return nil }
        return "\(active.round.id)/\(segmentID)"
    }
    public var proposedBudgetID: String? {
        guard let active, active.status == "running", !active.breakBefore,
              let segment = active.engine.current, let notice = segment.budgetNotices?.last,
              notice.second == segment.endSecond - 1 else { return nil }
        return "\(active.round.id)/\(notice.id)"
    }

    public init(store: RecordingStore, rules: RecordingRules = .init(), foregroundApp: @escaping () -> String?) {
        self.store = store
        self.nextRules = rules
        self.sampleDesktop = { _ in (foregroundApp(), nil) }
    }

    public init(store: RecordingStore, rules: RecordingRules, sampleDesktop: @escaping (Double) -> (String?, DesktopFeatures?)) {
        self.store = store
        self.nextRules = rules
        self.sampleDesktop = sampleDesktop
    }

    public func update(schedule: FocusSchedule, at time: Double, uptime: Double, vision: RecordedVision? = nil,
                       classification: RecordedClassification? = nil) throws {
        guard time.isFinite, uptime.isFinite else { return }
        if let active, active.status == "running", uptime < active.lastUptime { return }
        try flushReminders()
        if nextCleanup == nil { try store.recoverInterrupted() }
        if time >= (nextCleanup ?? time) {
            try store.prune(before: time - 30 * 86_400)
            nextCleanup = time + 86_400
        }
        let position = schedule.position(at: time)
        if let incoming = schedule.sessionId, incoming != currentSessionID {
            if currentSessionID != nil, try store.hasSession(incoming) { return }
            if schedule.isValid {
                try store.finishInterrupted(sessionID: incoming, before: position?.index ?? schedule.phases.count)
            }
            currentSessionID = incoming
            lastFocusIndex = -1
        }
        if let position, schedule.sessionId == currentSessionID, position.index < lastFocusIndex {
            if let active, time < active.lastWall { active.breakBefore = true }
            return
        }
        guard let sessionID = schedule.sessionId, !sessionID.isEmpty, let position,
              schedule.phases[position.index].kind == "focus" else {
            try close(status: "ended", at: time, schedule: schedule)
            active = nil
            previousSchedule = nil
            return
        }
        let id = "\(sessionID)#\(position.index)"
        if let active, active.round.id != id {
            try close(status: "ended", at: time, schedule: schedule)
            self.active = nil
        }
        guard schedule.running else {
            try close(status: "paused", at: time, schedule: schedule)
            previousSchedule = schedule
            return
        }
        lastFocusIndex = position.index
        if active == nil || active?.status == "paused" {
            let recording = try store.openRound(id: id, sessionID: sessionID, phaseIndex: position.index,
                                                taskID: schedule.taskId, start: time - position.elapsed, now: time,
                                                duration: schedule.phases[position.index].seconds, rules: nextRules)
            guard recording.round.status != "ended" else { return }
            guard RecordingRules.supportedVersions.contains(recording.round.rules.version) else {
                throw RecordingError("本轮使用了不支持的规则版本")
            }
            active = Active(recording, at: time, uptime: uptime, elapsed: position.elapsed)
        }
        guard let active else { return }
        previousSchedule = schedule
        if let taskID = schedule.taskId, taskID != active.taskID {
            try store.attachTask(taskID, to: id)
            active.taskID = taskID
        }
        let second = active.sampleSecond(elapsed: position.elapsed, wall: time, uptime: uptime)
        if active.profile != schedule.sceneProfile || active.profileTaskID != schedule.taskId {
            try store.recordSceneChange(in: id, second: second, at: time, taskID: schedule.taskId, profile: schedule.sceneProfile)
            active.profile = schedule.sceneProfile; active.profileTaskID = schedule.taskId
        }
        guard second >= (active.engine.current?.endSecond ?? 0) else { return }
        let (appID, desktop) = sampleDesktop(uptime)
        let usesDesktopRules = active.round.rules.version == RecordingRules.currentVersion
        let mark = usesDesktopRules ? activityLists.mark(appID: appID, domain: desktop?.availableDomain) : nil
        let title = usesDesktopRules ? resolveTitle?(schedule, appID, desktop, activityLists, time) : nil
        let tick = FeatureTick(second: second, observedAt: time, uptime: uptime, appID: appID,
                               breakBefore: active.breakBefore, vision: vision, classification: classification,
                               desktop: desktop, taskId: schedule.taskId, subtaskId: schedule.subtaskId, sceneProfile: schedule.sceneProfile,
                               activityMark: mark, titleAssessment: title)
        var next = active.engine
        let changes = next.ingest(tick)
        if try store.append(tick, segments: changes, to: id) {
            active.engine = next
            active.breakBefore = false
            active.covered = max(active.covered, second + 1)
        } else {
            // A retry can observe a sample already committed by another connection.
            self.active = nil
        }
    }

    /// Native pause/close/sleep invalidates evidence before the web acknowledgement.
    public func suspend(at time: Double) throws {
        active?.breakBefore = true
        try close(status: "paused", at: time, schedule: nil)
        try flushReminders()
    }

    private func close(status: String, at time: Double, schedule: FocusSchedule?) throws {
        guard let active, active.status != status else { return }
        let round = active.round
        let clock = schedule?.sessionId == round.sessionID ? schedule : previousSchedule
        var covered = active.covered
        if let clock, active.status == "running" {
            if let position = clock.position(at: time) {
                if position.index == round.phaseIndex { covered = max(covered, Int(ceil(position.elapsed))) }
                if position.index > round.phaseIndex { covered = max(covered, Int(ceil(round.plannedSeconds))) }
            } else if clock.isValid { covered = max(covered, Int(ceil(round.plannedSeconds))) }
        }
        try store.close(round.id, status: status, at: time, coveredSeconds: covered,
                        gap: active.engine.gap(until: covered))
        active.status = status
        active.covered = covered
        active.breakBefore = true
    }

    public func recordReminder(id: String, source: String, at time: Double) throws {
        guard let active, active.status == "running", time >= active.lastWall,
              let schedule = previousSchedule, schedule.running,
              schedule.sessionId == active.round.sessionID, let position = schedule.position(at: time),
              position.index == active.round.phaseIndex else { return }
        let elapsed = active.anchorElapsed + active.lastUptime - active.anchorUptime + time - active.lastWall
        if !pendingReminders.contains(where: { $0.roundID == active.round.id && $0.id == id }) {
            pendingReminders.append(PendingReminder(roundID: active.round.id, id: id, source: source,
                                                    time: time, second: Int(max(0, elapsed))))
        }
        try flushReminders()
    }

    public func recordFeedback(reminderID: String, value: FocusFeedback, at time: Double) throws -> Bool {
        guard strategy == .desktop, proposedReminderID == reminderID, let active,
              let segmentID = active.engine.strongSegmentID,
              let schedule = previousSchedule, schedule.running,
              schedule.position(at: time)?.index == active.round.phaseIndex else { return false }
        try flushReminders()
        _ = try store.saveFeedback(roundID: active.round.id, segmentID: segmentID, value: value, fromReminder: true)
        return true
    }

    private func flushReminders() throws {
        // A visible reminder keeps its original round and timestamp if SQLite is busy.
        while let event = pendingReminders.first {
            try store.rememberReminder(roundID: event.roundID, id: event.id, source: event.source,
                                       at: event.time, second: event.second)
            pendingReminders.removeFirst()
        }
    }
}
