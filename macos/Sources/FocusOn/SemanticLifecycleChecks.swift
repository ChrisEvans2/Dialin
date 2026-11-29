import Foundation
import AVFoundation
import FocusCore
import FocusVision

/// Invoked only by --smoke-test. No camera device or network transport is created here.
private final class SemanticTestCamera: CameraFrameProviding {
    var starts = 0
    var stops = 0
    var sampleHandler: ((FaceState, Double) -> Void)?
    var frameHandler: ((CameraFrame) -> Void)?
    var samples: [(FaceState, Double) -> Void] = []
    func setFrameHandler(_ handler: ((CameraFrame) -> Void)?) { frameHandler = handler }
    func setSampleHandler(_ handler: ((FaceState, Double) -> Void)?) {
        sampleHandler = handler
        if let handler { samples.append(handler) }
    }
    func start(onFailure: @escaping (String) -> Void) {
        starts += 1
    }
    func stop() { stops += 1; sampleHandler = nil; frameHandler = nil }
    func stop(completion: @escaping () -> Void) { stop(); completion() }
    func emit(at time: Double, yaw: Double = 0, image: Bool = false, valid: Bool = true) {
        sampleHandler?(FaceState(faceDetected: true, pitch: 0, yaw: yaw, valid: valid), time)
        if image { frameHandler?(Self.frame(at: time)) }
    }
    static func frame(at time: Double) -> CameraFrame {
        CameraFrame(jpeg: Data([0xff, 0xd8, 0xff, 0xd9]), signature: Array(repeating: UInt8(Int(time * 20) % 255), count: 64),
                    capturedAt: time, width: 640, height: 360)
    }
}

private actor LifecycleAnalyzer: SemanticAnalyzing {
    var action: SemanticAction = .phoneUse
    var attention: SemanticFocus?
    var relation: SemanticTaskRelation?
    var confidence: SemanticConfidence = .high
    var inferenceReason = "活动与本轮任务的关系由测试显式指定"
    var hold = false
    var count = 0
    var pending: [(CheckedContinuation<SemanticObservation, Error>, Int)] = []
    func setAction(_ value: SemanticAction) { action = value; attention = nil; relation = nil }
    func setAssessment(action: SemanticAction, attention: SemanticFocus, relation: SemanticTaskRelation,
                       confidence: SemanticConfidence = .high, attentionReason: String = "活动与本轮任务的关系由测试显式指定") {
        self.action = action; self.attention = attention; self.relation = relation
        self.confidence = confidence; inferenceReason = attentionReason
    }
    func setHold(_ value: Bool) { hold = value }
    func calls() -> Int { count }
    func analyze(frames: [CameraFrame], taskTitle: String) async throws -> SemanticObservation {
        count += 1
        if hold { return try await withCheckedThrowingContinuation { pending.append(($0, frames.count)) } }
        return result(frameCount: frames.count)
    }
    private func result(frameCount: Int) -> SemanticObservation {
        SemanticObservation(action: action, personPresent: action == .away ? false : true,
                            phoneVisible: action == .phoneUse, confidence: confidence,
                            evidenceFrames: action == .unknown ? [] : Array(1...frameCount), reason: "合成测试证据",
                            attention: attention, taskRelation: relation, attentionReason: inferenceReason)
    }
    func completePending() {
        let completions = pending; pending.removeAll()
        for (continuation, count) in completions { continuation.resume(returning: result(frameCount: count)) }
    }
}

@MainActor
func checkSemanticCameraLifecycle(require: (Bool, String) throws -> Void) async throws {
    let settle = { try await Task.sleep(nanoseconds: 20_000_000) }
    let phases = [FocusPhase(kind: "focus", seconds: 600)]
    func schedule(_ running: Bool, id: String = "semantic-check") -> FocusSchedule {
        FocusSchedule(running: running, startedAt: running ? 0 : nil, elapsed: 0, phases: phases, monitoring: true, sessionId: id)
    }

    // Opt-in, capture generation, late network completion and short capture interruption.
    let camera = SemanticTestCamera(), analyzer = LifecycleAnalyzer()
    var time = 0.0
    let monitor = SemanticMonitor(analyzer: analyzer, clock: { time })
    let manager = FocusSessionManager(camera: camera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: monitor, automaticTicks: false)
    manager.synchronize(schedule(true), semanticEnabled: false)
    camera.emit(at: 0, image: true); time = 2; camera.emit(at: 2, image: true)
    try await settle()
    let disabledCalls = await analyzer.calls()
    try require(camera.frameHandler == nil && !monitor.active && disabledCalls == 0,
                "AI opt-in defaults off: local monitoring never sends images")
    manager.synchronize(schedule(true), semanticEnabled: true, taskTitle: "Read a paper")
    await analyzer.setHold(true)
    time = 3; camera.emit(at: time, image: true)
    time = 5; camera.emit(at: time, image: true)
    try await settle()
    let calls = await analyzer.calls()
    try require(monitor.active && monitor.inFlight && calls == 1,
                "Opting in routes the existing camera's memory frames to one semantic request")
    let oldFrameHandler = camera.frameHandler, oldSample = camera.samples.last!
    manager.synchronize(schedule(false), semanticEnabled: true, taskTitle: "Read a paper")
    await analyzer.completePending()
    oldFrameHandler?(SemanticTestCamera.frame(at: 5.5)); oldSample(FaceState(faceDetected: true, pitch: 0, yaw: 0), 5.5)
    try await settle()
    try require(!monitor.active && camera.frameHandler == nil && manager.semanticAttention.latest == nil && !manager.reminder.visible,
                "Pausing closes frame delivery and rejects late inference and queued camera callbacks")
    manager.synchronize(schedule(true, id: "next-semantic-task"), semanticEnabled: true, taskTitle: "New task")
    oldFrameHandler?(SemanticTestCamera.frame(at: 6)); oldSample(FaceState(faceDetected: true, pitch: 0, yaw: 0), 6)
    try await settle()
    let afterOldFrames = await analyzer.calls()
    try require(afterOldFrames == 1 && manager.semanticAttention.latest == nil,
                "Old task frames cannot be submitted into the next task")
    time = 7; camera.emit(at: time)
    try await settle()
    time = 8.3; manager.tick()
    try require(!monitor.active && manager.status == "unknown", "A camera interruption stops semantic inference before hardware retry")
    time = 8.4; camera.emit(at: time, image: true)
    try await settle()
    try require(monitor.active, "Fresh camera images recover semantic observation after a brief interruption")
    manager.shutdown(); await analyzer.completePending()

    // Native focus deadlines terminate semantic work even when WebKit is throttled.
    let phaseCamera = SemanticTestCamera(), phaseAnalyzer = LifecycleAnalyzer()
    time = 0
    let phaseMonitor = SemanticMonitor(analyzer: phaseAnalyzer, clock: { time })
    let phaseManager = FocusSessionManager(camera: phaseCamera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: phaseMonitor, automaticTicks: false)
    phaseManager.synchronize(FocusSchedule(running: true, startedAt: 0, elapsed: 0,
        phases: [FocusPhase(kind: "focus", seconds: 2), FocusPhase(kind: "break", seconds: 2), FocusPhase(kind: "focus", seconds: 2)],
        monitoring: false, sessionId: "semantic-phases"), semanticEnabled: true)
    time = 2; phaseManager.tick()
    try require(!phaseMonitor.active && phaseCamera.frameHandler == nil && phaseCamera.sampleHandler == nil && phaseCamera.stops == 1,
                "Native break deadline closes an AI-only camera without a web update")
    time = 4; phaseManager.tick()
    try require(phaseMonitor.active && phaseCamera.starts == 2 && phaseCamera.sampleHandler == nil,
                "The next focus phase starts a fresh AI-only generation")
    time = 6; phaseManager.tick()
    try require(!phaseMonitor.active && phaseCamera.frameHandler == nil && phaseCamera.stops == 2,
                "Native session completion closes AI-only capture")
    phaseManager.shutdown()

    // AI-only inference must work without creating or receiving a local FaceState.
    let phoneCamera = SemanticTestCamera(), phoneAnalyzer = LifecycleAnalyzer()
    time = 0
    let phoneMonitor = SemanticMonitor(analyzer: phoneAnalyzer, clock: { time })
    let phoneManager = FocusSessionManager(camera: phoneCamera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: phoneMonitor, automaticTicks: false)
    var phoneEpisodes = 0
    phoneManager.onDistraction = { _, _, _ in phoneEpisodes += 1 }
    await phoneAnalyzer.setAssessment(action: .readingWriting, attention: .distracted, relation: .unrelated)
    phoneManager.synchronize(FocusSchedule(running: true, startedAt: 0, elapsed: 0, phases: phases,
        monitoring: false, sessionId: "semantic-ai-only"), semanticEnabled: true, taskTitle: "只修改代码，当前不需要纸面资料")
    time = 7; phoneCamera.emit(at: time, image: true)
    for at in [9.0, 12.0, 15.0, 18.0, 21.0] {
        time = at; phoneCamera.emit(at: time, image: true); try await settle()
    }
    try require(phoneManager.semanticAttention.alertVisible && phoneManager.reminder.visible && phoneEpisodes == 1 &&
                phoneCamera.sampleHandler == nil && phoneCamera.samples.isEmpty && phoneManager.engine.baselinePitch == nil,
                "AI-only task-unrelated reading triggers one reminder without any local FaceState")
    await phoneAnalyzer.setAssessment(action: .screenWork, attention: .focused, relation: .related)
    for at in [24.0, 27.0] { time = at; phoneCamera.emit(at: time, image: true); try await settle() }
    try require(!phoneManager.reminder.visible && phoneEpisodes == 1 && phoneManager.status == "ai",
                "Confirmed task-related work clears an AI-only reminder and returns to AI status without recounting it")
    await phoneAnalyzer.setAssessment(action: .other, attention: .focused, relation: .related,
                                      confidence: .medium, attentionReason: "外观上稳定朝向电脑，可能在继续当前工作")
    time = 30; phoneCamera.emit(at: time, image: true)
    try await settle()
    try require(phoneManager.semanticMessage.contains("可能专注") && phoneManager.semanticMessage.contains("中等") &&
                !phoneManager.semanticMessage.contains("证据不足") && !phoneManager.reminder.visible &&
                phoneManager.semanticAttention.distractionElapsed == 0 && phoneEpisodes == 1,
                "Medium-confidence focus is displayed as a tendency without becoming a reminder or generic insufficient-evidence label")
    let pausedAIFrame = phoneCamera.frameHandler
    phoneManager.synchronize(FocusSchedule(running: false, startedAt: nil, elapsed: time, phases: phases,
        monitoring: false, sessionId: "semantic-ai-only"), semanticEnabled: true, taskTitle: "只修改代码，当前不需要纸面资料")
    pausedAIFrame?(SemanticTestCamera.frame(at: time))
    try await settle()
    try require(!phoneMonitor.active && phoneCamera.frameHandler == nil && phoneCamera.stops == 1 &&
                phoneManager.status == "idle" && !phoneManager.reminder.visible,
                "Pausing AI-only focus closes its camera and rejects a queued image")
    phoneManager.shutdown()

    // A focused phone task can hide a pose reminder without creating another history event.
    let readingCamera = SemanticTestCamera(), readingAnalyzer = LifecycleAnalyzer()
    time = 0
    let readingMonitor = SemanticMonitor(analyzer: readingAnalyzer, clock: { time })
    let readingManager = FocusSessionManager(camera: readingCamera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: readingMonitor, automaticTicks: false)
    var readingEpisodes = 0
    readingManager.onDistraction = { _, _, _ in readingEpisodes += 1 }
    readingManager.synchronize(schedule(true), semanticEnabled: true, taskTitle: "使用手机确认本轮验证码")
    for sample in 0...65 { time = Double(sample) / 10; readingCamera.emit(at: time) }
    for sample in 66...160 { time = Double(sample) / 10; readingCamera.emit(at: time, yaw: 55) }
    try await settle()
    try require(readingManager.engine.alertVisible && readingManager.reminder.visible && readingEpisodes == 1,
                "Precondition: sustained head deviation has one local reminder episode")
    await readingAnalyzer.setAssessment(action: .phoneUse, attention: .focused, relation: .related)
    time = 16; readingCamera.emit(at: time, yaw: 55, image: true)
    for sample in 161...180 { time = Double(sample) / 10; readingCamera.emit(at: time, yaw: 55) }
    readingCamera.emit(at: time, yaw: 55, image: true)
    try await settle()
    try require(!readingManager.reminder.visible && readingManager.semanticAttention.suppressesPoseReminder(at: time),
                "Fresh high-confidence task-related phone use suppresses a pose-only reminder")
    let uncertainReason = "当前连续画面不足以确认任务相关性_测试"
    await readingAnalyzer.setAssessment(action: .other, attention: .uncertain, relation: .unclear,
                                        confidence: .low, attentionReason: uncertainReason)
    for sample in 181...210 { time = Double(sample) / 10; readingCamera.emit(at: time, yaw: 55) }
    readingCamera.emit(at: time, yaw: 55, image: true)
    try await settle()
    try require(readingManager.reminder.visible && readingEpisodes == 1,
                "When task-aware focus becomes unknown the same pose episode reappears without double-counting history")
    try require(readingManager.diagnosticText.contains(uncertainReason) && readingManager.semanticAttention.latest == nil &&
                readingManager.semanticAttention.distractionElapsed == 0,
                "Uncertain low-confidence reasons remain visible without becoming actionable attention evidence")
    await readingAnalyzer.setHold(true)
    for sample in 211...240 { time = Double(sample) / 10; readingCamera.emit(at: time, yaw: 55) }
    readingCamera.emit(at: time, yaw: 55, image: true)
    try await settle()
    try require(readingMonitor.inFlight && readingManager.diagnosticText.contains(uncertainReason) && readingEpisodes == 1,
                "A pending request preserves the previous diagnostic assessment without recounting its local episode")
    readingManager.shutdown(); await readingAnalyzer.completePending()
    try require(!readingManager.diagnosticText.contains(uncertainReason) && readingManager.semanticAttention.latest == nil,
                "Stopping removes retained task assessments as well as actionable evidence")

    try await checkIndependentCameraRoutes(require: require)
}

@MainActor
private func checkIndependentCameraRoutes(require: (Bool, String) throws -> Void) async throws {
    let settle = { try await Task.sleep(nanoseconds: 20_000_000) }
    var time = 0.0
    func schedule(local: Bool) -> FocusSchedule {
        FocusSchedule(running: true, startedAt: 0, elapsed: 0,
                      phases: [FocusPhase(kind: "focus", seconds: 600)], monitoring: local, sessionId: "route-switches")
    }
    let camera = SemanticTestCamera(), analyzer = LifecycleAnalyzer()
    let monitor = SemanticMonitor(analyzer: analyzer, clock: { time })
    let manager = FocusSessionManager(camera: camera, authorization: { .authorized }, epochTime: { time }, uptime: { time },
                                      semantic: monitor, automaticTicks: false)
    let task = "两路开关测试"
    manager.synchronize(schedule(local: false), semanticEnabled: false, taskTitle: task)
    try require(camera.starts == 0 && camera.sampleHandler == nil && camera.frameHandler == nil && manager.status == "idle",
                "Both routes disabled leave the running timer without camera capture")
    manager.synchronize(schedule(local: true), semanticEnabled: false, taskTitle: task)
    for sample in 0...65 { time = Double(sample) / 10; camera.emit(at: time) }
    try await settle()
    let originalSample = camera.samples.last!
    await analyzer.setAssessment(action: .other, attention: .uncertain, relation: .unclear)
    await analyzer.setHold(true)
    manager.synchronize(schedule(local: true), semanticEnabled: true, taskTitle: task)
    camera.emit(at: time, image: true)
    time = 8.5; camera.emit(at: time, image: true)
    try await settle()
    try require(camera.starts == 1 && camera.stops == 0 && camera.samples.count == 1 &&
                manager.engine.baselinePitch != nil && monitor.inFlight,
                "Enabling AI preserves local calibration, its callback and the running hardware")
    manager.synchronize(schedule(local: false), semanticEnabled: true, taskTitle: task)
    try require(camera.starts == 1 && camera.stops == 0 && camera.sampleHandler == nil && camera.frameHandler != nil &&
                monitor.active && monitor.inFlight && monitor.requestCount == 1,
                "Disabling local analysis preserves the AI request and hardware")
    await analyzer.completePending()
    try await settle()
    manager.synchronize(schedule(local: true), semanticEnabled: true, taskTitle: task)
    for sample in 85...150 {
        time = Double(sample) / 10
        originalSample(FaceState(faceDetected: true, pitch: 0, yaw: 55), time)
    }
    try await settle()
    try require(manager.engine.baselinePitch == nil && camera.starts == 1 && monitor.active,
                "A previous local callback cannot calibrate the re-enabled local route or disturb AI")
    for sample in 85...150 { time = Double(sample) / 10; camera.emit(at: time) }
    try await settle()
    time = 15; camera.emit(at: time, image: true)
    time = 17; camera.emit(at: time, image: true)
    try await settle()
    let staleFrame = camera.frameHandler, staleUpdate = monitor.onUpdate
    let callsBeforeDisable = await analyzer.calls()
    let localInstallCount = camera.samples.count
    manager.synchronize(schedule(local: true), semanticEnabled: false, taskTitle: task)
    try require(callsBeforeDisable == 2 && !monitor.active && camera.frameHandler == nil && camera.sampleHandler != nil &&
                camera.samples.count == localInstallCount && manager.engine.baselinePitch != nil && camera.starts == 1 && camera.stops == 0,
                "Disabling AI cancels its request while preserving local calibration, callback and hardware")
    manager.synchronize(schedule(local: true), semanticEnabled: true, taskTitle: task)
    time = 17.1
    staleFrame?(SemanticTestCamera.frame(at: time))
    staleUpdate?(.observation(SemanticObservation(action: .phoneUse, personPresent: true, phoneVisible: true,
        confidence: .high, evidenceFrames: [1, 2], reason: "旧一轮结果"), capturedAt: time, latency: 0))
    await analyzer.completePending()
    await analyzer.setHold(false)
    await analyzer.setAssessment(action: .screenWork, attention: .focused, relation: .related)
    time = 18; camera.emit(at: time, image: true)
    try await settle()
    let callsAfterStale = await analyzer.calls()
    try require(callsAfterStale == callsBeforeDisable && monitor.requestCount == 0 && manager.semanticAttention.latest == nil,
                "Re-enabling AI rejects the prior route's frame, callback and pending response")
    time = 20; camera.emit(at: time, image: true)
    try await settle()
    try require(monitor.requestCount == 1 && manager.semanticAttention.latest?.attention == .focused && camera.starts == 1,
                "Only fresh frames submit a new AI request after its route is re-enabled")
    let independentReason = "本地无效时AI仍取得新的图像结果"
    await analyzer.setAssessment(action: .other, attention: .focused, relation: .related, attentionReason: independentReason)
    for at in [20.5, 22.0, 23.0] {
        time = at; camera.emit(at: time, image: true, valid: false); try await settle()
    }
    try require(manager.engine.state == .unknown && monitor.active && monitor.requestCount == 2 &&
                manager.semanticAttention.latest?.attentionReason == independentReason,
                "Invalid local Vision samples do not stop independent AI image inference")
    time = 24.3; camera.emit(at: time)
    try await settle()
    manager.tick()
    try require(!monitor.active && manager.engine.baselinePitch != nil && camera.sampleHandler != nil && camera.starts == 1 && camera.stops == 0,
                "An AI image interruption preserves healthy local capture and calibration")
    time = 24.4; camera.emit(at: time, image: true)
    try await settle()
    try require(monitor.active && camera.starts == 1,
                "A fresh AI frame recovers its route without restarting shared camera hardware")
    manager.synchronize(schedule(local: false), semanticEnabled: true, taskTitle: task)
    try require(camera.sampleHandler == nil && camera.frameHandler != nil && monitor.active && camera.starts == 1 && camera.stops == 0,
                "AI-only capture continues after the local route is switched off again")
    manager.synchronize(schedule(local: false), semanticEnabled: false, taskTitle: task)
    try require(camera.sampleHandler == nil && camera.frameHandler == nil && !monitor.active && camera.stops == 1 &&
                manager.status == "idle" && !manager.reminder.visible,
                "Turning both routes off closes hardware and removes both callbacks")
    manager.shutdown(); await analyzer.completePending()
}
