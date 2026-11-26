import Foundation
import FocusCore
import FocusVision

@MainActor
enum ContextScenarios {
    static func run() async {
        await SemanticChecks.check("API memory is bounded recent text and contains only the current image packet") {
            let configuration = try SemanticConfiguration(apiKey: "unit-test-dummy", baseURL: "https://example.test")
            let assessment = taskObservation(action: .other, attention: .focused, relation: .related,
                                             attentionReason: String(repeating: "旧推断", count: 80))
            let times = [2.0, 8, 10, 12, 14, 40, .nan]
            let context = times.map { SemanticContextEntry(observation: assessment, capturedAt: $0) }
            let request = try DeepSeekVisionClient.makeRequest(configuration: configuration,
                frames: [testFrame(20), testFrame(22)], taskTitle: "本轮核对手机验证码", context: context)
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let messages = body["messages"] as! [[String: Any]]
            try require(messages.count == 2, "A growing conversation history was serialized")
            let blocks = messages[1]["content"] as! [[String: Any]]
            try require(blocks.filter { $0["type"] as? String == "image_url" }.count == 2, "Historical images were replayed")
            let payloadText = (blocks[0]["text"] as! String).components(separatedBy: "\n")[0]
            let payload = try JSONSerialization.jsonObject(with: Data(payloadText.utf8)) as! [String: Any]
            try require(payload["task_title"] as? String == "本轮核对手机验证码", "The current task was not supplied to the model")
            let history = payload["recent_assessments"] as! [[String: Any]]
            try require(history.count == 3, "The recent text memory exceeded three assessments")
            let ages = history.compactMap { ($0["seconds_before_current"] as? NSNumber)?.doubleValue }
            try require(ages == [12, 10, 8], "Expired or future assessments entered the memory")
            for entry in history {
                try require((entry["attention_reason"] as? String)?.count == 60, "Historical inference text was not bounded")
                try require(entry["jpeg"] == nil && entry["image_url"] == nil, "Image bytes entered text memory")
            }
        }
        await SemanticChecks.check("Modern task judgement survives the API decoding boundary") {
            let original = taskObservation(action: .phoneUse, attention: .focused, relation: .related,
                                           attentionReason: "任务要求在手机上核对验证码")
            let decoded = try DeepSeekVisionClient.decodeResponse(responseData(original), frameCount: 2)
            try require(decoded.action == .phoneUse && decoded.attention == .focused && decoded.taskRelation == .related,
                        "The action label overwrote a task-aware API judgement")
            try require(decoded.attentionReason == original.attentionReason, "The inference explanation was lost")
        }
        await SemanticChecks.check("The monitor carries at most three completed assessments into the next request") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.start(taskTitle: "Task"); monitor.offer(testFrame(0))
            for (index, at) in [2.0, 5, 8, 11, 14].enumerated() {
                now = at; monitor.offer(testFrame(at))
                try await eventuallyAsync("The next memory-carrying request did not start") { await analyzer.count() == index + 1 }
                let call = await analyzer.call(index)
                let expected = Array([2.0, 5, 8, 11].prefix(index).suffix(3))
                try require(call?.context.map(\.capturedAt) == expected, "Completed assessment memory was lost or grew without bound")
                let frameCount = call!.frames.count
                await analyzer.succeed(index, taskObservation(action: .screenWork, attention: .focused, relation: .related,
                                                               evidence: Array(1...frameCount)))
                try await eventually("The completed judgement did not release its request") { !monitor.inFlight }
            }
        }
        await SemanticChecks.check("Old assessments expire before reaching a replacement analyzer") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.start(taskTitle: "Task"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Initial request did not start") { await analyzer.count() == 1 }
            await analyzer.succeed(0)
            try await eventually("Initial request did not finish") { !monitor.inFlight }
            now = 20; monitor.offer(testFrame(20)); now = 22; monitor.offer(testFrame(22))
            try await eventuallyAsync("The fresh request did not start") { await analyzer.count() == 2 }
            let call = await analyzer.call(1)
            try require(call?.context.isEmpty == true, "Expired judgements reached the analyzer before request serialization")
            await analyzer.succeed(1)
        }
        await SemanticChecks.check("A failed request clears prior judgement memory before retry") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.start(taskTitle: "Task"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Initial request did not start") { await analyzer.count() == 1 }
            await analyzer.succeed(0)
            try await eventually("Initial request did not finish") { !monitor.inFlight }
            now = 5; monitor.offer(testFrame(5))
            try await eventuallyAsync("Second request did not start") { await analyzer.count() == 2 }
            let second = await analyzer.call(1)
            try require(second?.context.count == 1, "Precondition: successful history was not retained")
            await analyzer.fail(1)
            try await eventually("Failure did not finish") { !monitor.inFlight }
            now = 8; monitor.offer(testFrame(8))
            try await eventuallyAsync("Retry did not start") { await analyzer.count() == 3 }
            let retry = await analyzer.call(2)
            try require(retry?.context.isEmpty == true, "A failed episode retained stale context")
            await analyzer.succeed(2)
        }
        await SemanticChecks.check("Invalid or expired responses clear history without becoming new context") {
            for expired in [false, true] {
                let analyzer = ControlledAnalyzer()
                var now = 0.0
                let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
                defer { monitor.stop(); Task { await analyzer.finishAll() } }
                monitor.start(taskTitle: "Task"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
                try await eventuallyAsync("Initial request did not start") { await analyzer.count() == 1 }
                await analyzer.succeed(0)
                try await eventually("Initial request did not finish") { !monitor.inFlight }
                now = 5; monitor.offer(testFrame(5))
                try await eventuallyAsync("Second request did not start") { await analyzer.count() == 2 }
                if expired { now = 18 }
                if expired { await analyzer.succeed(1) }
                else { await analyzer.succeed(1, observation(evidence: [1, 99])) }
                try await eventually("Rejected response did not finish") { !monitor.inFlight }
                now = 20; monitor.offer(testFrame(20)); now = 22; monitor.offer(testFrame(22))
                try await eventuallyAsync("Fresh request did not start") { await analyzer.count() == 3 }
                let current = await analyzer.call(2)
                try require(current?.context.isEmpty == true, "Rejected inference remained in context")
                await analyzer.succeed(2)
            }
        }
        await SemanticChecks.check("Restarting a task clears both observation memory and previous images") {
            let analyzer = ControlledAnalyzer()
            var now = 0.0
            let monitor = SemanticMonitor(analyzer: analyzer, clock: { now })
            defer { monitor.stop(); Task { await analyzer.finishAll() } }
            monitor.start(taskTitle: "Old task"); monitor.offer(testFrame(0)); now = 2; monitor.offer(testFrame(2))
            try await eventuallyAsync("Old request did not start") { await analyzer.count() == 1 }
            await analyzer.succeed(0)
            try await eventually("Old request did not finish") { !monitor.inFlight }
            monitor.stop(); now = 3; monitor.start(taskTitle: "New task"); monitor.offer(testFrame(3))
            now = 5; monitor.offer(testFrame(5))
            try await eventuallyAsync("New task request did not start") { await analyzer.count() == 2 }
            let current = await analyzer.call(1)
            try require(current?.title == "New task" && current?.context.isEmpty == true && current?.frames.first?.capturedAt == 3,
                        "The new task inherited an old activity hypothesis or frame")
            await analyzer.succeed(1)
        }
    }
}
