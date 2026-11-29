import Foundation
import FocusCore
import FocusVision

@MainActor
enum BaselineScenarios {
    private static func body(taskTitle: String, frameCount: Int = 2) throws -> [String: Any] {
        let configuration = try SemanticConfiguration(apiKey: "unit-test-dummy", baseURL: "https://example.test")
        let request = try DeepSeekVisionClient.makeRequest(configuration: configuration,
            frames: (0..<frameCount).map { testFrame(Double($0) * 2) }, taskTitle: taskTitle)
        return try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    }

    private static func taskPayload(_ body: [String: Any]) throws -> [String: Any] {
        let blocks = try userMessageContent(in: body)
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
        await SemanticChecks.check("The user message asks for judgement without a system prompt or worked behavior examples") {
            for frameCount in [2, 4] {
                let blocks = try userMessageContent(in: body(taskTitle: "", frameCount: frameCount))
                let text = blocks[0]["text"] as! String
                let question = text.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
                try require(question.contains("分神") && question.contains("？"), "The request lost the user's attention question")
                try require(question.contains("JSON"), "The model was not told to return a structured result")
                for field in ["attention", "confidence", "task_relation", "action", "person_present", "phone_visible", "evidence_frames", "reason", "attention_reason"] {
                    try require(question.contains(field), "A required output field was omitted from the response contract")
                }
                let latest = try NSRegularExpression(pattern: "第\\s*\(frameCount)\\s*帧")
                try require(latest.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)) != nil,
                            "The evidence contract points to a fixed or outdated last-frame number")
                try require(blocks.filter { $0["type"] as? String == "image_url" }.count == frameCount, "The direct question lost its camera images")
                try require(!question.contains("示例") && question.range(of: "example", options: .caseInsensitive) == nil,
                            "Worked examples were reintroduced into the judgement question")
                let objects = try NSRegularExpression(pattern: "\\{[^{}]*\\}")
                let examples = objects.matches(in: question, range: NSRange(question.startIndex..., in: question)).compactMap { match -> SemanticObservation? in
                    guard let range = Range(match.range, in: question) else { return nil }
                    return try? JSONDecoder().decode(SemanticObservation.self, from: Data(question[range].utf8))
                }
                try require(examples.isEmpty, "The request supplies a prefilled behavior judgement")
            }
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
