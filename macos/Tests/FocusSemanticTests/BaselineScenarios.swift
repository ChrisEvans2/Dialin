import Foundation
import FocusCore
import FocusVision

@MainActor
enum BaselineScenarios {
    private static func body(taskTitle: String) throws -> [String: Any] {
        let configuration = try SemanticConfiguration(apiKey: "unit-test-dummy", baseURL: "https://example.test")
        let request = try DeepSeekVisionClient.makeRequest(configuration: configuration,
            frames: [testFrame(0), testFrame(2)], taskTitle: taskTitle)
        return try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    }

    private static func taskPayload(_ body: [String: Any]) throws -> [String: Any] {
        let messages = body["messages"] as! [[String: Any]]
        let blocks = messages[1]["content"] as! [[String: Any]]
        let text = (blocks[0]["text"] as! String).components(separatedBy: "\n")[0]
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
    }

    static func run() async {
        await SemanticChecks.check("An empty task keeps its original title and supplies an explicit general-work baseline") {
            let payload = try taskPayload(body(taskTitle: ""))
            try require(payload["task_title"] as? String == "", "The request invented a user-entered task")
            try require(payload["task_explicit"] as? Bool == false, "The general baseline was presented as an explicit task")
            try require(payload["attention_baseline"] as? String == "电脑前工作或学习", "An empty task had no usable attention baseline")
        }
        await SemanticChecks.check("An explicit task replaces the general-work baseline") {
            let title = "用手机核对验证码并登录当前账户"
            let payload = try taskPayload(body(taskTitle: title))
            try require(payload["task_title"] as? String == title, "The explicit task title changed")
            try require(payload["task_explicit"] as? Bool == true, "An explicit task was marked as a default")
            try require(payload["attention_baseline"] as? String == title, "The general baseline overrode the user's task")
        }
        await SemanticChecks.check("Prompt examples include focused appearance and genuine uncertainty without inventing computer use") {
            let request = try body(taskTitle: "")
            let messages = request["messages"] as! [[String: Any]]
            let prompt = messages[0]["content"] as! String
            let expression = try NSRegularExpression(pattern: "\\{[^{}]*\\}")
            let examples = expression.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)).compactMap { match -> SemanticObservation? in
                guard let range = Range(match.range, in: prompt) else { return nil }
                return try? JSONDecoder().decode(SemanticObservation.self, from: Data(prompt[range].utf8))
            }
            try require(examples.contains { $0.attention == .uncertain }, "The uncertainty example disappeared")
            guard let focused = examples.first(where: { $0.attention == .focused }) else {
                throw SemanticTestFailure(description: "The prompt still provides uncertainty as its only worked example")
            }
            try require(focused.action == .other && focused.confidence == .medium && focused.taskRelation == .related,
                        "The appearance example invented definite screen activity or overstated confidence")
            try require(focused.validated(frameCount: 2), "The worked focused example violates the response contract")
        }
        await SemanticChecks.check("Medium-confidence appearance can be decoded without relaxing distraction decisions") {
            let focused = taskObservation(action: .other, attention: .focused, relation: .related, confidence: .medium,
                                           attentionReason: "多帧稳定朝向电脑，外观上倾向于继续工作")
            let decoded = try DeepSeekVisionClient.decodeResponse(responseData(focused), frameCount: 2)
            try require(decoded.attention == .focused && decoded.confidence == .medium,
                        "The API result erased a medium-confidence focus tendency")
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(decoded, capturedAt: at, now: at) }
            try require(!attention.alertVisible && attention.distractionElapsed == 0, "A medium focus estimate changed reminder evidence")
            let distracted = taskObservation(action: .other, attention: .distracted, relation: .unrelated, confidence: .medium)
            for at in [9.0, 13.0, 17.0] { attention.update(distracted, capturedAt: at, now: at) }
            try require(!attention.alertVisible && attention.distractionElapsed == 0, "Medium-confidence distraction entered the reminder timer")
        }
    }
}
