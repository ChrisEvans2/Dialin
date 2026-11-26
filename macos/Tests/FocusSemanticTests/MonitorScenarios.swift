import Foundation
import FocusCore
import FocusVision

actor ControlledAnalyzer: SemanticAnalyzing {
    struct Call: Sendable { let frames: [CameraFrame]; let title: String; let context: [SemanticContextEntry] }
    private var calls: [Call] = []
    private var pending: [Int: CheckedContinuation<SemanticObservation, Error>] = [:]
    func analyze(frames: [CameraFrame], taskTitle: String) async throws -> SemanticObservation {
        try await analyze(frames: frames, taskTitle: taskTitle, context: [])
    }
    func analyze(frames: [CameraFrame], taskTitle: String, context: [SemanticContextEntry]) async throws -> SemanticObservation {
        let index = calls.count
        calls.append(Call(frames: frames, title: taskTitle, context: context))
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }
    func count() -> Int { calls.count }
    func call(_ index: Int) -> Call? { calls.indices.contains(index) ? calls[index] : nil }
    func succeed(_ index: Int, _ result: SemanticObservation? = nil) {
        let value = result ?? observation(evidence: Array(1...calls[index].frames.count))
        pending.removeValue(forKey: index)?.resume(returning: value)
    }
    func fail(_ index: Int) {
        pending.removeValue(forKey: index)?.resume(throwing: NSError(domain: "UNIT_TEST_RAW_PROVIDER_SECRET", code: 1))
    }
    func finishAll() {
        for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
        pending.removeAll()
    }
}

@MainActor
enum MonitorScenarios {
    static func run() async {
        await SemanticChecks.check("Inactive monitors cannot submit camera images") {
            let analyzer = ControlledAnalyzer()
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { 2 })
            monitor.offer(testFrame(0)); monitor.offer(testFrame(2)); monitor.tick()
            try await Task.sleep(nanoseconds: 20_000_000)
            let count = await analyzer.count()
            try require(count == 0 && monitor.requestCount == 0 && !monitor.active, "Images were sent before start")
        }
        await SemanticChecks.check("One request stays in flight while pending evidence advances to the newest window") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.start(taskTitle: "Current task")
            monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("First request did not start") { await analyzer.count() == 1 }
            for at in [4.0, 6.0, 8.0] { now = at; monitor.offer(testFrame(at)); monitor.tick() }
            let busyCount = await analyzer.count()
            try require(busyCount == 1 && monitor.inFlight, "Frames created concurrent requests")
            await analyzer.succeed(0)
            try await eventuallyAsync("The latest pending window was not submitted") { await analyzer.count() == 2 }
            let next = await analyzer.call(1)
            try require(next?.frames.map(\.capturedAt) == [2, 4, 6, 8], "Queued old batches were replayed instead of latest evidence")
            try require(next?.title == "Current task", "Task context was lost")
            await analyzer.succeed(1)
            try await eventually("The second request did not finish") { !monitor.inFlight }
            monitor.tick(); monitor.tick()
            let finalCount = await analyzer.count()
            try require(finalCount == 2, "The same newest frame was submitted repeatedly")
        }
        await SemanticChecks.check("Results from a stopped generation cannot enter a resumed task") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            var received = 0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.onUpdate = { if case .observation = $0 { received += 1 } }
            monitor.start(taskTitle: "Old")
            monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Old request did not start") { await analyzer.count() == 1 }
            monitor.stop()
            try require(!monitor.active && !monitor.inFlight, "Stop retained active inference")
            now = 3; monitor.start(taskTitle: "New"); monitor.offer(testFrame(3))
            now = 5; monitor.offer(testFrame(5))
            try await eventuallyAsync("New request did not start") { await analyzer.count() == 2 }
            await analyzer.succeed(0)
            try await Task.sleep(nanoseconds: 20_000_000)
            try require(received == 0 && monitor.inFlight, "Old completion changed the new generation")
            await analyzer.succeed(1)
            try await eventually("Current result did not arrive") { received == 1 }
            let call = await analyzer.call(1)
            try require(call?.title == "New" && call?.frames.first?.capturedAt == 3, "Old images leaked into a new task")
            try require(call?.context.isEmpty == true, "Old task judgements leaked into the new task")
        }
        await SemanticChecks.check("Slow results older than the acceptance window are not delivered as observations") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            var received = 0, failures = 0
            let monitor = SemanticMonitor(analyzer: analyzer, maximumResultAge: 4, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.onUpdate = {
                if case .observation = $0 { received += 1 }
                if case .failure = $0 { failures += 1 }
            }
            monitor.start(taskTitle: "Test"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Request did not start") { await analyzer.count() == 1 }
            now = 7; await analyzer.succeed(0)
            try await eventually("Stale completion did not clear in-flight state") { !monitor.inFlight }
            try require(received == 0 && failures == 1, "An old image was treated as current evidence")
        }
        await SemanticChecks.check("Invalid evidence from a pluggable analyzer is revalidated") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0, received = 0, failures = 0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.onUpdate = {
                if case .observation = $0 { received += 1 }
                if case .failure = $0 { failures += 1 }
            }
            monitor.start(taskTitle: "Test"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Request did not start") { await analyzer.count() == 1 }
            await analyzer.succeed(0, observation(evidence: [1, 99]))
            try await eventually("Invalid completion did not finish") { !monitor.inFlight }
            try require(received == 0 && failures == 1, "A custom analyzer bypassed evidence validation")
        }
        await SemanticChecks.check("Failures back off without leaking implementation errors or retrying stale frames") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            var messages: [String] = []
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.onUpdate = { if case .failure(let message) = $0 { messages.append(message) } }
            monitor.start(taskTitle: "Test"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Request did not start") { await analyzer.count() == 1 }
            now = 3; await analyzer.fail(0)
            try await eventually("Failure did not release the request") { !monitor.inFlight }
            now = 4; monitor.offer(testFrame(4)); monitor.tick()
            now = 5.9; monitor.tick()
            let before = await analyzer.count()
            try require(before == 1, "Failure caused an immediate retry loop")
            try require(messages.count == 1 && !messages[0].contains("UNIT_TEST_RAW_PROVIDER_SECRET"), "Raw analyzer error reached diagnostics")
            now = 6; monitor.offer(testFrame(6))
            try await eventuallyAsync("A fresh frame did not retry after backoff") { await analyzer.count() == 2 }
            await analyzer.succeed(1)
        }
        await SemanticChecks.check("Future and expired captures are rejected before a request starts") {
            let analyzer = ControlledAnalyzer()
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { 10 })
            defer { monitor.stop() }
            monitor.start(taskTitle: "Test")
            monitor.offer(testFrame(11)); monitor.offer(testFrame(0)); monitor.offer(testFrame(1)); monitor.tick()
            try await Task.sleep(nanoseconds: 20_000_000)
            let count = await analyzer.count()
            try require(count == 0, "Unavailable captures were uploaded")
        }
    }
}
