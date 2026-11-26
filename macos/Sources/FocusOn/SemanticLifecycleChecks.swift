import Foundation
import AVFoundation
import FocusCore
import FocusVision

/// Invoked only by --smoke-test. No camera device or network transport is created here.
private final class SemanticTestCamera: CameraFrameProviding {
    var starts = 0
    var stops = 0
    var frameHandler: ((CameraFrame) -> Void)?
    var samples: [(FaceState, Double) -> Void] = []
    func setFrameHandler(_ handler: ((CameraFrame) -> Void)?) { frameHandler = handler }
    func start(onSample: @escaping (FaceState, Double) -> Void, onFailure: @escaping (String) -> Void) {
        starts += 1; samples.append(onSample)
    }
    func stop() { stops += 1 }
    func stop(completion: @escaping () -> Void) { stop(); completion() }
    func emit(at time: Double, yaw: Double = 0, image: Bool = false, valid: Bool = true) {
        samples.last?(FaceState(faceDetected: true, pitch: 0, yaw: yaw, valid: valid), time)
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
    time = 8.4; camera.emit(at: time)
    try await settle()
    try require(monitor.active, "Fresh valid camera samples recover semantic observation after a brief interruption")
    manager.shutdown(); await analyzer.completePending()

    // Native focus deadlines terminate semantic work even when WebKit is throttled.
    let phaseCamera = SemanticTestCamera(), phaseAnalyzer = LifecycleAnalyzer()
    time = 0
    let phaseMonitor = SemanticMonitor(analyzer: phaseAnalyzer, clock: { time })
    let phaseManager = FocusSessionManager(camera: phaseCamera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: phaseMonitor, automaticTicks: false)
    phaseManager.synchronize(FocusSchedule(running: true, startedAt: 0, elapsed: 0,
        phases: [FocusPhase(kind: "focus", seconds: 2), FocusPhase(kind: "break", seconds: 2), FocusPhase(kind: "focus", seconds: 2)],
        monitoring: true, sessionId: "semantic-phases"), semanticEnabled: true)
    time = 2; phaseManager.tick()
    try require(!phaseMonitor.active && phaseCamera.frameHandler == nil,
                "Native break deadline stops semantic sampling without a web update")
    time = 4; phaseManager.tick()
    try require(phaseMonitor.active && phaseCamera.starts == 2, "The next focus phase starts a fresh semantic generation")
    time = 6; phaseManager.tick()
    try require(!phaseMonitor.active && phaseCamera.frameHandler == nil, "Native session completion stops semantic sampling")
    phaseManager.shutdown()

    // Off-task reading can trigger a semantic reminder with the user's head still centered.
    let phoneCamera = SemanticTestCamera(), phoneAnalyzer = LifecycleAnalyzer()
    time = 0
    let phoneMonitor = SemanticMonitor(analyzer: phoneAnalyzer, clock: { time })
    let phoneManager = FocusSessionManager(camera: phoneCamera, authorization: { .authorized }, epochTime: { time }, uptime: { time }, semantic: phoneMonitor, automaticTicks: false)
    var phoneEpisodes = 0
    phoneManager.onDistraction = { _, _, _ in phoneEpisodes += 1 }
    await phoneAnalyzer.setAssessment(action: .readingWriting, attention: .distracted, relation: .unrelated)
    phoneManager.synchronize(schedule(true), semanticEnabled: true, taskTitle: "只修改代码，当前不需要纸面资料")
    for sample in 0...65 { time = Double(sample) / 10; phoneCamera.emit(at: time) }
    try await settle()
    time = 7; phoneCamera.emit(at: time, image: true)
    for at in [9.0, 12.0, 15.0, 18.0, 21.0] {
        time = at; phoneCamera.emit(at: time, image: true); try await settle()
    }
    try require(phoneManager.semanticAttention.alertVisible && phoneManager.reminder.visible && phoneEpisodes == 1,
                "Sustained task-unrelated reading triggers one real pet episode without head deviation")
    await phoneAnalyzer.setAssessment(action: .screenWork, attention: .focused, relation: .related)
    for at in [24.0, 27.0] { time = at; phoneCamera.emit(at: time, image: true); try await settle() }
    try require(!phoneManager.reminder.visible && phoneEpisodes == 1,
                "Confirmed task-related computer work clears the semantic reminder without recounting it")
    await phoneAnalyzer.setAssessment(action: .other, attention: .focused, relation: .related,
                                      confidence: .medium, attentionReason: "外观上稳定朝向电脑，可能在继续当前工作")
    time = 30; phoneCamera.emit(at: time, image: true)
    try await settle()
    try require(phoneManager.semanticMessage.contains("可能专注") && phoneManager.semanticMessage.contains("中等") &&
                !phoneManager.semanticMessage.contains("证据不足") && !phoneManager.reminder.visible &&
                phoneManager.semanticAttention.distractionElapsed == 0 && phoneEpisodes == 1,
                "Medium-confidence focus is displayed as a tendency without becoming a reminder or generic insufficient-evidence label")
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
}
