import Darwin
import Foundation
import AppKit
import FocusCore
import FocusRecording
import FocusSignals
import FocusStorage

/// Production composition. Test managers use no recorder unless one is explicitly injected.
final class SessionRecording {
    let pilotPet = ReminderController()
    let coordinator: RecordingCoordinator
    let store: RecordingStore
    let desktop: DesktopSignalCollector?
    var activityLists: ActivityLists {
        get { coordinator.activityLists }
        set { coordinator.activityLists = newValue; desktop?.activityLists = newValue }
    }
    private var desktopRound: String?
    var cancelTitleRequests: (() -> Void)?
    private var titleTask: String?
    private var titleProfile: SceneProfile?
    private let writerLock: Int32
    private let onStatus: (String, String) -> Void
    private let clock: () -> Double
    private var lastStatus = ""
    private var shownPilotID: String?
    private var acknowledgedID: String?
    private var timerActivity: NSObjectProtocol?

    init(url: URL, rules: RecordingRules,
         sampleDesktop: @escaping (Double) -> (String?, DesktopFeatures?) = { _ in (ForegroundApplication.bundleID(), nil) },
         desktop: DesktopSignalCollector? = nil, clock: @escaping () -> Double = { Date().timeIntervalSince1970 },
         onStatus: @escaping (String, String) -> Void) throws {
        self.store = try RecordingStore(url: url)
        self.desktop = desktop
        self.clock = clock
        let fd = open(url.path + ".writer", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecordingError("无法锁定监测记录文件") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw RecordingError("另一个 Focus On 实例正在记录")
        }
        writerLock = fd
        self.onStatus = onStatus
        if let desktop {
            coordinator = RecordingCoordinator(store: store, rules: rules, sampleDesktop: { uptime in
                let (appID, features) = desktop.sample(at: uptime)
                return (appID, features)
            })
        } else { coordinator = RecordingCoordinator(store: store, rules: rules, sampleDesktop: sampleDesktop) }
    }

    deinit {
        setTimerActivity(false)
        Darwin.close(writerLock)
    }

    static func rules(environment: [String: String]) -> RecordingRules {
        let target = environment["FOCUS_ON_WATCH_APP"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = target.flatMap { $0.isEmpty ? nil : $0 }
        if let app {
            return RecordingRules(watchedApp: app, strategy: environment["FOCUS_ON_REMINDER_STRATEGY"] == "dwell" ? .dwell : .legacy)
        }
        return RecordingRules()
    }

    private func publish(_ code: String, _ message: String) {
        guard lastStatus != code + message else { return }
        lastStatus = code + message
        onStatus(code, message)
    }

    func update(_ schedule: FocusSchedule, at now: Double, uptime: Double, vision: RecordedVision?,
                classification: RecordedClassification?) -> String? {
        let position = schedule.position(at: now)
        let round = position.flatMap { point -> String? in
            guard schedule.running, schedule.phases[point.index].kind == "focus", let id = schedule.sessionId else { return nil }
            return "\(id)#\(point.index)"
        }
        if round != desktopRound || schedule.taskId != titleTask || schedule.sceneProfile != titleProfile {
            cancelTitleRequests?()
            titleTask = schedule.taskId
            titleProfile = schedule.sceneProfile
        }
        if round != desktopRound {
            hidePilot()
            shownPilotID = nil
            acknowledgedID = nil
            desktop?.stop()
            if round != nil { desktop?.start() }
            desktopRound = round
        }
        setTimerActivity(schedule.running && position != nil && schedule.sessionId != nil)
        do {
            try coordinator.update(schedule: schedule, at: now, uptime: uptime, vision: vision, classification: classification)
            let tracking = round != nil
            publish(tracking ? "recording" : "idle", tracking ? "正按秒在本机记录前台应用标识" : "专注期间在本机记录前台应用标识")
            guard let round, coordinator.strategy != .legacy else {
                hidePilot()
                return nil
            }
            let strong = coordinator.proposedReminderID
            let budget = coordinator.strategy == .desktop ? coordinator.proposedBudgetID : nil
            guard let id = strong ?? budget, id.hasPrefix(round + "/") else {
                if !pilotPet.gentle { hidePilot() }
                return nil
            }
            guard acknowledgedID != id else { return nil }
            let firstShow = shownPilotID != id
            guard firstShow || (strong != nil && !pilotPet.visible) else { return nil }
            let gentle = strong == nil
            if strong != nil && coordinator.strategy == .desktop {
                pilotPet.show(identity: id) { [weak self] value in self?.feedback(id: id, value: value) }
            } else { pilotPet.show(duration: gentle ? 3 : 10, gentle: gentle) }
            guard !pilotPet.panels.isEmpty else { return nil }
            guard firstShow else { return nil }
            shownPilotID = id
            shown(id: id, source: coordinator.ruleVersion + (gentle ? "-budget" : ""), at: now)
            return strong
        } catch {
            hidePilot()
            publish("error", "本机记录暂不可用：\(error.localizedDescription)")
            return nil
        }
    }

    private func feedback(id: String, value: FocusFeedback) {
        guard id == shownPilotID, id != acknowledgedID else { return }
        do {
            if try coordinator.recordFeedback(reminderID: id, value: value, at: clock()) {
                acknowledgedID = id
                hidePilot()
            }
        } catch {
            publish("error", "反馈保存失败，请重试")
            NSSound.beep()
        }
    }

    func shown(id: String, source: String, at now: Double) {
        do { try coordinator.recordReminder(id: id, source: source, at: now) }
        catch { publish("error", "提醒记录写入失败：\(error.localizedDescription)") }
    }

    func suspend(at time: Double) {
        cancelTitleRequests?()
        desktop?.stop(); desktopRound = nil
        setTimerActivity(false)
        hidePilot()
        do {
            try coordinator.suspend(at: time)
            publish("idle", "专注期间在本机记录前台应用标识")
        } catch { publish("error", "本机记录暂不可用：\(error.localizedDescription)") }
    }

    private func hidePilot() {
        if pilotPet.visible { pilotPet.hide(immediate: true) }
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
