import FocusVision
import Foundation
import AVFoundation
import FocusCore

final class FocusSessionManager {
    let camera: CameraCapturing
    let engine = AttentionEngine()
    let reminder = ReminderController()
    let phaseReminder = ReminderController(isPhaseReminder: true)
    private var lastPhase: (sessionId: String, snapshot: MenuBarSnapshot)?
    var onStatus: ((String, String) -> Void)?
    var onDiagnostics: ((String) -> Void)?
    var onDistraction: ((_ id: String, _ sessionId: String, _ at: Double) -> Void)?
    var onSemanticStatus: ((String) -> Void)?
    private(set) var semantic: SemanticMonitor?
    private(set) var semanticAttention = SemanticAttention()
    private(set) var semanticMessage = "AI 识别未启用"
    private var semanticRequested = false
    private var taskTitle = ""
    private var lastFace: FaceState?
    private var localState: AttentionState = .unknown
    private var configurationMessage = "未找到 config.yaml，当前使用本地监测"
    private var lastAssessment: SemanticObservation?
    private var lastAssessmentAt: Double?
    private var localEpisode = 0
    private var semanticEpisode = 0
    private var countedLocalEpisode = -1
    private var countedSemanticEpisode = -1
    private(set) var diagnosticText = "尚未开始专注监测。"
    private(set) var schedule: FocusSchedule?
    private(set) var status = "idle"
    private var timer: Timer?
    private var monitoring = false
    private var failed = false
    private var terminated = false
    private var awaitingPauseAcknowledgement = false
    private let authorization: () -> AVAuthorizationStatus
    private let requestAccess: (@escaping (Bool) -> Void) -> Void
    private let epochTime: () -> Double
    private let uptime: () -> Double
    private var generation = 0
    private var lastSample = 0.0
    private var startedMonitoring = 0.0
    private var lastMessage = ""

    init(camera: CameraCapturing = CameraMonitor(includeEyes: true),
         authorization: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) },
         requestAccess: @escaping (@escaping (Bool) -> Void) -> Void = { AVCaptureDevice.requestAccess(for: .video, completionHandler: $0) },
         epochTime: @escaping () -> Double = { Date().timeIntervalSince1970 },
         uptime: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         semantic: SemanticMonitor? = nil,
         automaticTicks: Bool = true) {
        self.camera = camera; self.authorization = authorization; self.requestAccess = requestAccess
        self.epochTime = epochTime; self.uptime = uptime
        self.semantic = semantic
        if automaticTicks {
            timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer!, forMode: .common)
        }
    }

    func configureSemantic(_ monitor: SemanticMonitor?, message: String = "AI 接口已配置") {
        semantic?.stop(); semantic = monitor; configurationMessage = message
        semanticAttention.reset(); lastAssessment = nil; lastAssessmentAt = nil
        if monitoring && semanticRequested { beginSemantic(token: generation) }
        else { publishSemantic(semanticRequested ? message : "AI 识别未启用") }
    }

    func synchronize(_ schedule: FocusSchedule, semanticEnabled: Bool = false, taskTitle: String = "") {
        guard !terminated else { return }
        guard schedule.isValid else { stop(); return }
        // A native pause (close/sleep/menu) wins over in-flight running web snapshots.
        if awaitingPauseAcknowledgement {
            guard !schedule.running else { return }
            awaitingPauseAcknowledgement = false
        }
        if self.schedule?.sessionId != schedule.sessionId || semanticRequested != semanticEnabled || self.taskTitle != taskTitle { stopMonitoring() }
        semanticRequested = semanticEnabled; self.taskTitle = taskTitle
        self.schedule = schedule
        if !schedule.running || !schedule.monitoring { failed = false }
        tick()
    }
    func retry() { guard !terminated else { return }; failed = false; stopMonitoring(); tick() }
    func recalibrate() {
        guard !terminated else { return }
        guard monitoring else { retry(); return }
        engine.reset(); reminder.hide(immediate: true)
        semanticAttention.reset(); semantic?.stop(); lastAssessment = nil; lastAssessmentAt = nil
        if semanticRequested { beginSemantic(token: generation) }
        startedMonitoring = uptime()
        publish("calibrating", "正在重新适应坐姿，继续正常使用即可")
    }
    func stop() {
        awaitingPauseAcknowledgement = awaitingPauseAcknowledgement || schedule?.running == true
        schedule = nil; failed = false; stopMonitoring()
        lastPhase = nil; phaseReminder.hide(immediate: true)
        publish("idle", "摄像头已关闭")
    }
    func shutdown(completion: @escaping () -> Void = {}) {
        terminated = true; stop(); timer?.invalidate(); camera.stop(completion: completion)
    }

    func tick() {
        guard !terminated else { return }
        let now = epochTime()
        updatePhaseReminder(at: now)
        guard let schedule, schedule.shouldMonitor(at: now) else {
            stopMonitoring()
            if schedule?.phase(at: now) == "break" { publish("idle", "休息中 · 摄像头已关闭") }
            else { publish("idle", "摄像头已关闭") }
            return
        }
        if !monitoring && !failed { startMonitoring() }
        guard monitoring, status != "permission" else { return }
        let uptime = uptime()
        semanticAttention.expire(at: uptime)
        if uptime - lastSample <= 1.2 { semantic?.tick() }
        if uptime - lastSample > 1.2 {
            engine.update(.unavailable, at: uptime)
            semantic?.stop(); semanticAttention.invalidate(); lastFace = nil
            reminder.hide(immediate: true)
            updateDiagnostics("暂无新画面，连续判断已重置；计时继续。")
            publish("unknown", "等待摄像头画面，计时继续")
        }
        if uptime - lastSample > 8 {
            fail("摄像头未提供画面，请检查连接后重试")
        }
    }

    private func updatePhaseReminder(at now: Double) {
        guard let schedule, let sessionId = schedule.sessionId else {
            lastPhase = nil; phaseReminder.hide(immediate: true); return
        }
        let state = MenuBarSnapshot.make(schedule: schedule, taskTitle: "", at: now)
        defer { lastPhase = (sessionId, state) }
        guard let previous = lastPhase, previous.sessionId == sessionId else {
            phaseReminder.hide(immediate: true); return
        }
        if previous.snapshot.running && (state.finished || state.running) &&
            (state.finished != previous.snapshot.finished || state.isBreak != previous.snapshot.isBreak || state.round != previous.snapshot.round) {
            let message = state.finished ? "本次专注完成啦，辛苦了。" : state.isBreak ? "专注结束啦，休息 5 分钟。" : "休息结束啦，继续专注吧。"
            phaseReminder.show(message: message)
        } else if !state.running && !state.finished {
            phaseReminder.hide(immediate: true)
        }
    }

    private func startMonitoring() {
        monitoring = true; generation += 1
        let token = generation
        engine.reset(); startedMonitoring = uptime(); lastSample = startedMonitoring
        switch authorization() {
        case .authorized: beginCapture(token: token)
        case .notDetermined:
            publish("permission", semanticRequested ? "请允许摄像头；AI 模式会发送抽样画面至配置的接口" : "请允许使用摄像头；画面只在本机处理")
            requestAccess { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.monitoring, self.generation == token else { return }
                    if granted { self.beginCapture(token: token) }
                    else { self.fail("未获摄像头权限，仍可继续计时", code: "denied") }
                }
            }
        default: fail("未获摄像头权限，仍可继续计时", code: "denied")
        }
    }

    private func beginCapture(token: Int) {
        guard schedule?.shouldMonitor(at: epochTime()) == true else { stopMonitoring(); return }
        lastSample = uptime()
        publish("calibrating", "正在自动适应坐姿，计时正常进行")
        if semanticRequested { beginSemantic(token: token) }
        (camera as? CameraFrameProviding)?.setFrameHandler(semanticRequested && semantic != nil ? { [weak self] frame in
            DispatchQueue.main.async {
                guard let self, self.monitoring, self.generation == token, self.semanticRequested,
                      self.schedule?.shouldMonitor(at: self.epochTime()) == true else { return }
                self.semantic?.offer(frame)
            }
        } : nil)
        camera.start(onSample: { [weak self] sample, time in
            DispatchQueue.main.async {
                guard let self, self.monitoring, self.generation == token else { return }
                // A queued result cannot re-show the pet after the phase has ended.
                guard self.schedule?.shouldMonitor(at: self.epochTime()) == true else { self.tick(); return }
                self.lastSample = time
                self.consume(sample, at: time)
            }
        }, onFailure: { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.monitoring, self.generation == token else { return }
                self.fail(message)
            }
        })
    }

    /// Also used by the native integration smoke test; production samples only come from Vision.
    func consume(_ sample: FaceState, at time: Double) {
        let wasLocalAlerting = engine.alertVisible
        localState = engine.update(sample, at: time); lastFace = sample
        if engine.alertVisible && !wasLocalAlerting { localEpisode += 1 }
        if !sample.valid {
            semanticAttention.invalidate(); semantic?.stop()
        } else if semanticRequested, semantic?.active == false { beginSemantic(token: generation) }
        renderAttention(at: time)
    }

    private func beginSemantic(token: Int) {
        guard semanticRequested, let semantic else { publishSemantic(configurationMessage); return }
        guard camera is CameraFrameProviding else { publishSemantic("当前摄像头来源不提供 AI 画面"); return }
        semantic.onUpdate = { [weak self] update in
            guard let self, self.monitoring, self.generation == token, self.semanticRequested,
                  self.schedule?.shouldMonitor(at: self.epochTime()) == true else { return }
            switch update {
            case .requesting(let count): self.publishSemantic("AI 正在分析最近 \(count) 帧")
            case .failure(let message):
                self.semanticAttention.invalidate(); self.publishSemantic(message)
            case .observation(let observation, let capturedAt, let latency):
                guard self.uptime() - self.lastSample <= 1.2, self.lastFace?.valid == true else { return }
                self.lastAssessment = observation; self.lastAssessmentAt = capturedAt
                let wasSemanticAlerting = self.semanticAttention.alertVisible
                self.semanticAttention.update(observation, capturedAt: capturedAt, now: self.uptime())
                if self.semanticAttention.alertVisible && !wasSemanticAlerting { self.semanticEpisode += 1 }
                let behavior: String
                switch observation.action {
                case .phoneUse: behavior = "手机操作"
                case .readingWriting: behavior = "纸面读写"
                case .screenWork: behavior = "使用电脑"
                case .away: behavior = "无人"
                case .other: behavior = "其他活动"
                case .unknown: behavior = "行为不明"
                }
                let focus: String
                switch observation.attention {
                case .focused: focus = "可能专注"
                case .distracted: focus = "可能分神"
                case .away: focus = "离席"
                case .uncertain: focus = "不确定"
                }
                let confidence: String
                switch observation.confidence {
                case .high: confidence = "置信较高"
                case .medium: confidence = "中等把握"
                case .low: confidence = "把握较低"
                }
                self.publishSemantic("AI 推断：\(focus) · \(confidence) · \(String(format: "%.1f", latency)) 秒\n画面：\(behavior)，\(observation.reason)\n依据：\(observation.attentionReason)")
            }
            self.renderAttention(at: self.uptime())
        }
        semantic.start(taskTitle: taskTitle)
        publishSemantic("AI 采样已开启，等待至少两帧")
    }

    private func renderAttention(at time: Double) {
        guard let sample = lastFace else { return }
        semanticAttention.expire(at: time)
        let wasAlerting = reminder.visible
        let taskAligned = sample.faceDetected && semanticAttention.suppressesPoseReminder(at: time)
        let semanticAlert = sample.valid && semanticAttention.alertVisible
        let semanticSuspected = semanticAttention.latest?.attention == .distracted && semanticAttention.distractionElapsed > 0
        let shouldAlert = semanticAlert || (engine.alertVisible && !taskAligned)
        let state: AttentionState = semanticAlert ? .distracted : taskAligned ? .focused :
            semanticSuspected && !engine.alertVisible ? .suspected : localState
        if shouldAlert && !reminder.visible { reminder.show() }
        else if !shouldAlert && reminder.visible { reminder.hide(immediate: state == .unknown || taskAligned) }
        // A task-aligned inference may hide/re-show one local episode. Count its evidence identity,
        // rather than counting every visibility transition. Overlapping sources share a reminder.
        let localVisible = engine.alertVisible && !taskAligned
        let newEpisode = (localVisible && localEpisode != countedLocalEpisode) ||
            (semanticAlert && semanticEpisode != countedSemanticEpisode)
        if localVisible { countedLocalEpisode = localEpisode }
        if semanticAlert { countedSemanticEpisode = semanticEpisode }
        if shouldAlert && !wasAlerting && newEpisode, let schedule, let sessionId = schedule.sessionId,
           schedule.shouldMonitor(at: epochTime()) {
            onDistraction?(UUID().uuidString, sessionId, epochTime() * 1000)
        }
        let message: String
        switch state {
        case .calibrating:
            message = time - startedMonitoring > 15 ? "仍在等待稳定画面，计时正常进行；可检查光线和摄像头位置" : "正在自动适应坐姿，计时正常进行"
        case .focused: message = taskAligned ? "AI 推断当前行为与任务一致，暂缓头部与视线提醒" : engine.gaze.calibrated && engine.gaze.direction != .unavailable ? "头部与视线监测中" : "头部监测中 · 眼部信号不足"
        case .suspected: message = semanticSuspected ? "AI 推断可能分神，正在确认持续状态" : sample.faceDetected ? "正在确认持续偏离" : "暂未看到你，正在确认"
        case .distracted: message = semanticAlert ? "AI 推断持续分神，回到当前任务后提醒会收起" : "看回工作屏幕，宠物会自动离开"
        case .away: message = "暂时没看到你，回来后提醒会自动消失"
        case .returning: message = "欢迎回来"
        case .unknown: message = sample.issue?.rawValue ?? "信号暂不可靠，已暂停提醒"
        }
        publish(state.rawValue, message)
        updateDiagnostics(engine.diagnosticText(for: sample))
    }

    private func fail(_ message: String, code: String = "unavailable") {
        stopMonitoring(); failed = true; publish(code, message)
    }
    private func stopMonitoring() {
        if monitoring || semantic?.active == true {
            semantic?.stop(); (camera as? CameraFrameProviding)?.setFrameHandler(nil)
        }
        semanticAttention.reset(); lastFace = nil; lastAssessment = nil; lastAssessmentAt = nil
        localEpisode = 0; semanticEpisode = 0; countedLocalEpisode = -1; countedSemanticEpisode = -1
        publishSemantic(semanticRequested ? "AI 采样已停止" : "AI 识别未启用")
        if monitoring { monitoring = false; generation += 1; camera.stop(); engine.reset() }
        if reminder.visible || !reminder.panels.isEmpty { reminder.hide(immediate: true) }
    }
    private func publish(_ code: String, _ message: String) {
        if ["idle", "permission", "denied", "unavailable", "calibrating"].contains(code) {
            if code != "calibrating" || engine.baselinePitch == nil { updateDiagnostics(message) }
        }
        guard status != code || lastMessage != message else { return }
        status = code; lastMessage = message; onStatus?(code, message)
    }
    private func updateDiagnostics(_ text: String) {
        let age = lastAssessmentAt.map { String(format: "%.1f 秒", max(0, uptime() - $0)) } ?? "—"
        let evidence = lastAssessment.map { "\($0.action.rawValue) · \($0.reason)" } ?? "暂无判断"
        let inference = lastAssessment.map { "\($0.attention.rawValue) / \($0.taskRelation.rawValue) / \($0.confidence.rawValue)\n\($0.attentionReason)" } ?? "等待画面与任务依据"
        diagnosticText = text + (semanticRequested ? "\n\n\(semanticMessage)\n最近画面：\(evidence)\n最近推断：\(inference)\n距拍摄：\(age) · 请求 \(semantic?.requestCount ?? 0) 次\n分神推断有效持续 \(String(format: "%.1f", semanticAttention.distractionElapsed)) 秒 / 7 秒" : "")
        onDiagnostics?(diagnosticText)
    }
    private func publishSemantic(_ message: String) {
        guard semanticMessage != message else { return }
        semanticMessage = message; onSemanticStatus?(message)
    }
}
