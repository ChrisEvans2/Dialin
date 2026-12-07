import FocusVision
import Foundation
import AVFoundation
import FocusCore

final class FocusSessionManager {
    private enum CaptureState { case stopped, authorizing, capturing }

    let camera: CameraCapturing
    let engine = AttentionEngine()
    let reminder = ReminderController()
    let phaseReminder = ReminderController(isPhaseReminder: true)
    var recording: SessionRecording?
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
    private var configurationMessage = "未找到 config.yaml，请配置 AI 接口"
    private var lastAssessment: SemanticObservation?
    private var lastAssessmentAt: Double?
    private var assessmentEffectiveAt: Double?
    private var localEpisode = 0
    private var semanticEpisode = 0
    private var countedLocalEpisode = -1
    private var countedSemanticEpisode = -1
    private(set) var diagnosticText = "尚未开始专注监测。"
    private(set) var schedule: FocusSchedule?
    private(set) var status = "idle"
    private var timer: Timer?
    private var captureState = CaptureState.stopped
    private var failed = false
    private var terminated = false
    private var awaitingPauseAcknowledgement = false
    private var bridgeSessionID: String?
    private var retiredSessionIDs: Set<String> = []
    private var capturePhaseIndex: Int?
    private let authorization: () -> AVAuthorizationStatus
    private let requestAccess: (@escaping (Bool) -> Void) -> Void
    private let epochTime: () -> Double
    private let uptime: () -> Double
    private var generation = 0
    private var localGeneration = 0
    private var semanticGeneration = 0
    private var lastCaptureAt = 0.0
    private var lastLocalSampleAt: Double?
    private var lastAIFrameAt: Double?
    private let frameGapTolerance = 1.2
    private var startedMonitoring = 0.0
    private var lastMessage = ""

    private var localEnabled: Bool { schedule?.monitoring == true }

    private var semanticUnavailable: String? {
        if semantic == nil { return configurationMessage }
        if !(camera is CameraFrameProviding) { return "当前摄像头来源不提供 AI 画面" }
        return nil
    }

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
        stopSemanticCapture()
        semantic = monitor; configurationMessage = message
        if captureState == .capturing && shouldCapture(at: epochTime()) {
            startSemanticCapture()
            renderAttention(at: uptime())
        }
        tick()
    }

    @discardableResult
    func synchronize(_ schedule: FocusSchedule, semanticEnabled: Bool = false, taskTitle: String = "") -> Bool {
        guard !terminated else { return false }
        if let id = schedule.sessionId, retiredSessionIDs.contains(id) { return false }
        guard schedule.isValid else { stop(); return false }
        // A native pause (close/sleep/menu) wins over in-flight running web snapshots.
        if awaitingPauseAcknowledgement {
            guard !schedule.running else { return false }
            awaitingPauseAcknowledgement = false
        }
        if bridgeSessionID != schedule.sessionId {
            if let previous = bridgeSessionID { retiredSessionIDs.insert(previous) }
            bridgeSessionID = schedule.sessionId
        }
        let localChanged = localEnabled != schedule.monitoring
        let semanticChanged = semanticRequested != semanticEnabled
        if self.schedule?.sessionId != schedule.sessionId || self.taskTitle != taskTitle { stopMonitoring() }
        semanticRequested = semanticEnabled; self.taskTitle = taskTitle
        self.schedule = schedule
        if !schedule.running || localChanged || semanticChanged { failed = false }
        if captureState == .capturing && shouldCapture(at: epochTime()) {
            if localChanged { configureLocalCapture() }
            if semanticChanged {
                stopSemanticCapture()
                startSemanticCapture()
            }
            if localChanged || semanticChanged { renderAttention(at: uptime()) }
        }
        tick()
        return true
    }
    func disableSemantic() {
        semanticRequested = false
        stopSemanticCapture()
        tick()
    }

    func retry() { guard !terminated else { return }; failed = false; stopMonitoring(); tick() }
    func recalibrate() {
        guard !terminated, localEnabled else { return }
        guard captureState == .capturing else { return }
        configureLocalCapture()
        renderAttention(at: uptime())
    }
    func stop() {
        recording?.suspend(at: epochTime())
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
        let phaseIndex = schedule?.position(at: now)?.index
        if capturePhaseIndex != phaseIndex && captureState != .stopped { stopMonitoring() }
        capturePhaseIndex = phaseIndex
        if let schedule, let recording {
            let time = uptime()
            let pilotID = recording.update(schedule, at: now, uptime: time, vision: recordedVision(at: time),
                                           classification: recordedClassification(at: time))
            if let pilotID, let sessionID = schedule.sessionId {
                onDistraction?(pilotID, sessionID, now * 1000)
            }
        }
        updatePhaseReminder(at: now)
        guard shouldCapture(at: now) else {
            stopMonitoring()
            if schedule?.phase(at: now) == "break" { publish("idle", "休息中 · 摄像头已关闭") }
            else { publish("idle", "摄像头已关闭") }
            return
        }
        if captureState == .stopped && !failed { startMonitoring() }
        guard captureState == .capturing else { return }
        let time = uptime()
        if time - lastCaptureAt > 8 {
            fail("摄像头未提供画面，请检查连接后重试")
            return
        }
        if time - lastCaptureAt > frameGapTolerance {
            invalidateLocalSample(at: time)
            suspendSemanticForMissingFrames()
            reminder.hide(immediate: true)
            updateDiagnostics("暂无新画面，连续判断已重置；计时继续。")
            publish("unknown", "等待摄像头画面，计时继续")
            return
        }
        var evidenceChanged = false
        if let lastLocalSampleAt, time - lastLocalSampleAt > frameGapTolerance {
            invalidateLocalSample(at: time)
            evidenceChanged = true
        }
        if semantic?.active == true, let lastAIFrameAt, time - lastAIFrameAt > frameGapTolerance {
            suspendSemanticForMissingFrames()
            evidenceChanged = true
        }
        if evidenceChanged { renderAttention(at: time) }
        semantic?.tick()
    }

    private func shouldCapture(at time: Double) -> Bool {
        schedule?.phase(at: time) == "focus" && (localEnabled || (semanticRequested && semanticUnavailable == nil))
    }

    private func recordedVision(at time: Double) -> RecordedVision? {
        guard let sample = lastFace, sample.valid, let lastLocalSampleAt,
              (0...frameGapTolerance).contains(time - lastLocalSampleAt) else { return nil }
        return RecordedVision(facePresent: sample.faceDetected, pitch: sample.pitch, yaw: sample.yaw, roll: sample.roll)
    }

    private func recordedClassification(at time: Double) -> RecordedClassification? {
        guard let latest = semanticAttention.latest, let captured = semanticAttention.observedAt,
              let lastAIFrameAt, (0...frameGapTolerance).contains(time - lastAIFrameAt),
              (0...semanticAttention.maximumAge).contains(time - captured), let assessmentEffectiveAt else { return nil }
        return RecordedClassification(value: latest.attention.rawValue, effectiveAt: assessmentEffectiveAt)
    }

    private func isCurrentCapture(_ token: Int) -> Bool {
        captureState == .capturing && generation == token && shouldCapture(at: epochTime())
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
        captureState = .authorizing; generation += 1
        let token = generation
        switch authorization() {
        case .authorized: beginCapture(token: token)
        case .notDetermined:
            publish("permission", semanticRequested ? "请允许摄像头；AI 模式会发送抽样画面至配置的接口" : "请允许使用摄像头；画面只在本机处理")
            requestAccess { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.captureState == .authorizing, self.generation == token else { return }
                    if granted { self.beginCapture(token: token) }
                    else { self.fail("未获摄像头权限，仍可继续计时", code: "denied") }
                }
            }
        default: fail("未获摄像头权限，仍可继续计时", code: "denied")
        }
    }

    private func beginCapture(token: Int) {
        guard shouldCapture(at: epochTime()) else { stopMonitoring(); return }
        captureState = .capturing
        lastCaptureAt = uptime()
        configureLocalCapture()
        startSemanticCapture()
        renderAttention(at: uptime())
        camera.start(onFailure: { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.isCurrentCapture(token) else { return }
                self.fail(message)
            }
        })
    }

    private func configureLocalCapture() {
        localGeneration += 1
        engine.reset()
        lastFace = nil; lastLocalSampleAt = nil
        localState = localEnabled ? .calibrating : .unknown
        startedMonitoring = uptime()
        guard localEnabled else { camera.setSampleHandler(nil); return }

        let token = generation, route = localGeneration
        camera.setSampleHandler { [weak self] sample, time in
            DispatchQueue.main.async {
                guard let self, self.isCurrentCapture(token), self.localGeneration == route else { return }
                self.lastCaptureAt = max(self.lastCaptureAt, time)
                self.consume(sample, at: time)
            }
        }
    }

    private func invalidateLocalSample(at time: Double) {
        guard lastLocalSampleAt != nil else { return }
        localState = engine.update(.unavailable, at: time)
        lastFace = nil; lastLocalSampleAt = nil
    }

    /// Also used by the native integration smoke test; production samples only come from Vision.
    func consume(_ sample: FaceState, at time: Double) {
        let wasLocalAlerting = engine.alertVisible
        localState = engine.update(sample, at: time); lastFace = sample; lastLocalSampleAt = time
        if engine.alertVisible && !wasLocalAlerting { localEpisode += 1 }
        renderAttention(at: time)
    }

    private func startSemanticCapture() {
        guard semanticRequested, let semantic, let source = camera as? CameraFrameProviding else {
            publishInactiveSemantic()
            return
        }
        let token = generation, route = semanticGeneration
        semantic.onUpdate = { [weak self] update in
            guard let self, self.isCurrentCapture(token), self.semanticGeneration == route,
                  self.semantic?.active == true else { return }
            switch update {
            case .requesting(let count): self.publishSemantic("AI 正在分析最近 \(count) 帧")
            case .failure(let message):
                self.semanticAttention.invalidate(); self.publishSemantic(message)
            case .observation(let observation, let capturedAt, let latency):
                guard let lastFrame = self.lastAIFrameAt, self.uptime() - lastFrame <= self.frameGapTolerance else { return }
                self.lastAssessment = observation; self.lastAssessmentAt = capturedAt
                let wasSemanticAlerting = self.semanticAttention.alertVisible
                self.semanticAttention.update(observation, capturedAt: capturedAt, now: self.uptime())
                if self.semanticAttention.observedAt == capturedAt { self.assessmentEffectiveAt = self.epochTime() }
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
        source.setFrameHandler { [weak self, weak semantic] frame in
            DispatchQueue.main.async {
                guard let self, let semantic, self.isCurrentCapture(token), self.semanticGeneration == route else { return }
                self.lastCaptureAt = max(self.lastCaptureAt, frame.capturedAt)
                self.lastAIFrameAt = frame.capturedAt
                if !semantic.active { self.resumeSemantic(semantic) }
                semantic.offer(frame)
                if !self.localEnabled { self.renderAttention(at: self.uptime()) }
            }
        }
        lastAIFrameAt = uptime()
        resumeSemantic(semantic)
    }

    private func resumeSemantic(_ semantic: SemanticMonitor) {
        semantic.start(taskTitle: taskTitle)
        publishSemantic("AI 采样已开启，等待至少两帧")
    }

    private func suspendSemanticForMissingFrames() {
        guard semantic?.active == true else { return }
        semantic?.stop()
        semanticAttention.invalidate()
        publishSemantic("AI 等待新的摄像头画面")
    }

    private func stopSemanticCapture() {
        semanticGeneration += 1
        semantic?.stop(); semantic?.onUpdate = nil
        (camera as? CameraFrameProviding)?.setFrameHandler(nil)
        semanticAttention.reset(); lastAssessment = nil; lastAssessmentAt = nil; lastAIFrameAt = nil
        assessmentEffectiveAt = nil
    }

    private func publishInactiveSemantic() {
        if semanticRequested { publishSemantic(semanticUnavailable ?? "AI 将在专注时开始识别") }
        else { publishSemantic("AI 识别未启用") }
    }

    private func renderAttention(at time: Double) {
        let sample = lastFace
        semanticAttention.expire(at: time)
        let wasAlerting = reminder.visible
        let taskAligned = sample?.valid == true && sample?.faceDetected == true && semanticAttention.suppressesPoseReminder(at: time)
        let semanticAlert = semanticAttention.alertVisible
        let semanticSuspected = semanticAttention.latest?.attention == .distracted && semanticAttention.distractionElapsed > 0
        let localVisible = engine.alertVisible && !taskAligned
        let shouldAlert = (recording?.coordinator.strategy ?? .legacy) == .legacy && (semanticAlert || localVisible)
        let state: AttentionState = semanticAlert ? .distracted : taskAligned ? .focused :
            semanticSuspected && !engine.alertVisible ? .suspected : localState
        if shouldAlert && !reminder.visible { reminder.show() }
        else if !shouldAlert && reminder.visible { reminder.hide(immediate: state == .unknown || taskAligned) }
        // A task-aligned inference may hide/re-show one local episode. Count its evidence identity,
        // rather than counting every visibility transition. Overlapping sources share a reminder.
        let newEpisode = (localVisible && localEpisode != countedLocalEpisode) ||
            (semanticAlert && semanticEpisode != countedSemanticEpisode)
        if localVisible { countedLocalEpisode = localEpisode }
        if semanticAlert { countedSemanticEpisode = semanticEpisode }
        if shouldAlert && !wasAlerting, let sessionId = schedule?.sessionId,
           shouldCapture(at: epochTime()) {
            let id = UUID().uuidString, now = epochTime()
            if !reminder.panels.isEmpty {
                let source = semanticAlert ? "semantic" : engine.reminderSource?.rawValue ?? "pose"
                recording?.shown(id: id, source: "legacy-" + source, at: now)
            }
            if newEpisode { onDistraction?(id, sessionId, now * 1000) }
        }
        if !localEnabled && sample == nil && state == .unknown {
            let message = "AI 摄像头识别中"
            publish("ai", message)
            updateDiagnostics(message)
            return
        }
        let message: String
        switch state {
        case .calibrating:
            message = time - startedMonitoring > 15 ? "仍在等待稳定画面，计时正常进行；可检查光线和摄像头位置" : "正在自动适应坐姿，计时正常进行"
        case .focused: message = taskAligned ? "AI 推断当前行为与任务一致，暂缓头部与视线提醒" : engine.gaze.calibrated && engine.gaze.direction != .unavailable ? "头部与视线监测中" : "头部监测中 · 眼部信号不足"
        case .suspected: message = semanticSuspected ? "AI 推断可能分神，正在确认持续状态" : sample?.faceDetected == true ? "正在确认持续偏离" : "暂未看到你，正在确认"
        case .distracted: message = semanticAlert ? "AI 推断持续分神，回到当前任务后提醒会收起" : "看回工作屏幕，宠物会自动离开"
        case .away: message = "暂时没看到你，回来后提醒会自动消失"
        case .returning: message = "欢迎回来"
        case .unknown: message = sample?.issue?.rawValue ?? "信号暂不可靠，已暂停提醒"
        }
        publish(state.rawValue, message)
        updateDiagnostics(sample.map { engine.diagnosticText(for: $0) } ?? message)
    }

    private func fail(_ message: String, code: String = "unavailable") {
        stopMonitoring(); failed = true; publish(code, message)
    }
    private func stopMonitoring() {
        if captureState != .stopped {
            let wasCapturing = captureState == .capturing
            captureState = .stopped
            generation += 1
            stopSemanticCapture()
            engine.reset()
            if wasCapturing { camera.stop() }
        }
        localState = .unknown; lastFace = nil; lastLocalSampleAt = nil
        localEpisode = 0; semanticEpisode = 0; countedLocalEpisode = -1; countedSemanticEpisode = -1
        publishInactiveSemantic()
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
