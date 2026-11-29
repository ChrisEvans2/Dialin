import Darwin
import Foundation
import FocusCore
import FocusRecording
import FocusSignals
import FocusStorage

/// Production composition. Test managers use no recorder unless one is explicitly injected.
final class SessionRecording {
    let pilotPet = ReminderController()
    let coordinator: RecordingCoordinator
    private let writerLock: Int32
    private let onStatus: (String, String) -> Void
    private var lastStatus = ""
    private var shownPilotID: String?
    private var timerActivity: NSObjectProtocol?

    init(url: URL, rules: RecordingRules, foregroundApp: @escaping () -> String? = ForegroundApplication.bundleID,
         onStatus: @escaping (String, String) -> Void) throws {
        let store = try RecordingStore(url: url)
        let fd = open(url.path + ".writer", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecordingError("无法锁定监测记录文件") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw RecordingError("另一个 Focus On 实例正在记录")
        }
        writerLock = fd
        self.onStatus = onStatus
        coordinator = RecordingCoordinator(store: store, rules: rules, foregroundApp: foregroundApp)
    }

    deinit {
        setTimerActivity(false)
        Darwin.close(writerLock)
    }

    static func rules(environment: [String: String]) -> RecordingRules {
        let target = environment["FOCUS_ON_WATCH_APP"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = target.flatMap { $0.isEmpty ? nil : $0 }
        let pilot = app != nil && environment["FOCUS_ON_REMINDER_STRATEGY"] == "dwell"
        return RecordingRules(watchedApp: app ?? "com.apple.finder", strategy: pilot ? .dwell : .legacy)
    }

    private func publish(_ code: String, _ message: String) {
        guard lastStatus != code + message else { return }
        lastStatus = code + message
        onStatus(code, message)
    }

    func update(_ schedule: FocusSchedule, at now: Double, uptime: Double, vision: RecordedVision?,
                classification: RecordedClassification?) -> String? {
        setTimerActivity(schedule.running && schedule.position(at: now) != nil && schedule.sessionId != nil)
        do {
            try coordinator.update(schedule: schedule, at: now, uptime: uptime, vision: vision, classification: classification)
            let tracking = schedule.sessionId != nil && schedule.phase(at: now) == "focus"
            publish(tracking ? "recording" : "idle", tracking ? "正按秒在本机记录前台应用标识" : "专注期间在本机记录前台应用标识")
            guard tracking, coordinator.strategy == .dwell, let id = coordinator.proposedReminderID else {
                hidePilot()
                return nil
            }
            guard shownPilotID != id else { return nil }
            pilotPet.show()
            guard !pilotPet.panels.isEmpty else { return nil }
            shownPilotID = id
            shown(id: id, source: RecordingRules.currentVersion, at: now)
            return id
        } catch {
            hidePilot()
            publish("error", "本机记录暂不可用：\(error.localizedDescription)")
            return nil
        }
    }

    func shown(id: String, source: String, at now: Double) {
        do { try coordinator.recordReminder(id: id, source: source, at: now) }
        catch { publish("error", "提醒记录写入失败：\(error.localizedDescription)") }
    }

    func suspend(at time: Double) {
        setTimerActivity(false)
        hidePilot()
        do {
            try coordinator.suspend(at: time)
            publish("idle", "专注期间在本机记录前台应用标识")
        } catch { publish("error", "本机记录暂不可用：\(error.localizedDescription)") }
    }

    private func hidePilot() {
        if pilotPet.visible { pilotPet.hide(immediate: true) }
        shownPilotID = nil
    }

    private func setTimerActivity(_ running: Bool) {
        if running && timerActivity == nil {
            timerActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                  reason: "Monitoring the active focus timer")
        } else if !running, let timerActivity {
            ProcessInfo.processInfo.endActivity(timerActivity)
            self.timerActivity = nil
        }
    }
}
