import Foundation
import FocusCore

public enum SemanticUpdate: Sendable {
    case requesting(frameCount: Int)
    case observation(SemanticObservation, capturedAt: Double, latency: Double)
    case failure(String)
}

/// All public methods and callbacks run on the main queue, like FocusSessionManager.
/// There is at most one request; incoming frames replace the bounded pending window.
public final class SemanticMonitor: @unchecked Sendable {
    public var onUpdate: ((SemanticUpdate) -> Void)?
    public private(set) var active = false
    public private(set) var requestCount = 0
    public private(set) var inFlight = false
    private let analyzer: any SemanticAnalyzing
    private let clock: () -> Double
    private let requestInterval: Double
    private let maximumResultAge: Double
    private var window = FrameWindow()
    private var request: Task<Void, Never>?
    private var generation = 0
    private var taskTitle = ""
    private var lastSubmitted = -Double.infinity
    private var nextAllowed = -Double.infinity
    private var failures = 0
    private var context: [SemanticContextEntry] = []

    public init(analyzer: any SemanticAnalyzing, requestInterval: Double = 3, maximumResultAge: Double = 12,
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.analyzer = analyzer; self.requestInterval = requestInterval
        self.maximumResultAge = maximumResultAge; self.clock = clock
    }
    public func start(taskTitle: String) {
        stop(); self.taskTitle = taskTitle; active = true; failures = 0; requestCount = 0
    }
    public func stop() {
        generation += 1; active = false; request?.cancel(); request = nil; inFlight = false
        window.reset(); lastSubmitted = -.infinity; nextAllowed = -.infinity
        context.removeAll()
    }
    public func offer(_ frame: CameraFrame) {
        guard active, frame.capturedAt <= clock(), clock() - frame.capturedAt <= window.maximumAge else { return }
        if window.offer(frame) { tick() }
    }
    public func tick() {
        guard active, !inFlight, clock() >= nextAllowed else { return }
        let frames = window.recent(at: clock())
        guard frames.count >= 2, let newest = frames.last, newest.capturedAt > lastSubmitted,
              newest.capturedAt - frames[0].capturedAt >= 0.5 else { return }
        context.removeAll { !$0.capturedAt.isFinite || $0.capturedAt > newest.capturedAt || newest.capturedAt - $0.capturedAt > 15 }
        let token = generation, started = clock(), title = taskTitle, analyzer = analyzer, recentContext = context
        lastSubmitted = newest.capturedAt; nextAllowed = started + requestInterval
        inFlight = true; requestCount += 1
        onUpdate?(.requesting(frameCount: frames.count))
        request = Task { [weak self] in
            do {
                let result = try await analyzer.analyze(frames: frames, taskTitle: title, context: recentContext)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    self?.complete(result: .success(result), token: token, capturedAt: newest.capturedAt, started: started, frameCount: frames.count)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? SemanticAPIError)?.errorDescription ?? "AI 暂不可用，继续本地监测"
                await MainActor.run { [weak self] in
                    self?.complete(result: .failure(message), token: token, capturedAt: newest.capturedAt, started: started, frameCount: frames.count)
                }
            }
        }
    }
    private enum Outcome { case success(SemanticObservation), failure(String) }
    private func complete(result: Outcome, token: Int, capturedAt: Double, started: Double, frameCount: Int) {
        guard active, generation == token else { return }
        request = nil; inFlight = false
        switch result {
        case .success(let observation):
            guard clock() >= capturedAt, clock() - capturedAt <= maximumResultAge,
                  observation.validated(frameCount: frameCount) else {
                context.removeAll()
                onUpdate?(.failure("AI 结果已过期或无法核验，等待新画面")); tick(); return
            }
            failures = 0
            context.removeAll { capturedAt - $0.capturedAt > 15 }
            context.append(SemanticContextEntry(observation: observation, capturedAt: capturedAt))
            if context.count > 3 { context.removeFirst(context.count - 3) }
            onUpdate?(.observation(observation, capturedAt: capturedAt, latency: max(0, clock() - started)))
        case .failure(let message):
            context.removeAll()
            failures += 1
            nextAllowed = max(nextAllowed, clock() + min(30, requestInterval * pow(2, Double(min(3, failures - 1)))))
            onUpdate?(.failure(message))
        }
        tick()
    }
}
