import Foundation
import FocusCore
import FocusVision

func taskObservation(action: SemanticAction, attention: SemanticFocus, relation: SemanticTaskRelation,
                     confidence: SemanticConfidence = .high, evidence: [Int] = [1, 2],
                     attentionReason: String = "连续画面中的活动与本轮任务一致") -> SemanticObservation {
    SemanticObservation(action: action, personPresent: action == .away ? false : true,
                        phoneVisible: action == .phoneUse, confidence: confidence,
                        evidenceFrames: evidence, reason: "合成的可见活动证据",
                        attention: attention, taskRelation: relation, attentionReason: attentionReason)
}

@MainActor
enum TaskAttentionScenarios {
    static func run() async {
        await SemanticChecks.check("Task-related phone use stays focused and does not accrue distraction") {
            let assessment = taskObservation(action: .phoneUse, attention: .focused, relation: .related,
                                             attentionReason: "正在使用手机完成任务要求的验证")
            try require(assessment.validated(frameCount: 2), "Task-related phone use was rejected")
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0, 12.0] { attention.update(assessment, capturedAt: at, now: at) }
            try require(!attention.alertVisible && attention.distractionElapsed == 0, "Phone action overrode the task-aware focused assessment")
            try require(attention.suppressesPoseReminder(at: 12), "Task-related focus did not suppress a pose-only reminder")
        }
        await SemanticChecks.check("Task-unrelated reading can accrue distraction instead of automatically vetoing reminders") {
            let assessment = taskObservation(action: .readingWriting, attention: .distracted, relation: .unrelated,
                                             attentionReason: "当前任务明确不涉及纸面资料，连续在做另一件事")
            try require(assessment.validated(frameCount: 2), "Unrelated reading was not a supported assessment")
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(assessment, capturedAt: at, now: at) }
            try require(attention.alertVisible && attention.distractionElapsed == 8, "Reading action blocked task-aware distraction")
            try require(!attention.suppressesPoseReminder(at: 8), "Unrelated reading vetoed a reminder")
        }
        await SemanticChecks.check("Computer activity can be task-unrelated despite a screen-work action label") {
            let assessment = taskObservation(action: .screenWork, attention: .distracted, relation: .unrelated)
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(assessment, capturedAt: at, now: at) }
            try require(assessment.validated(frameCount: 2) && attention.alertVisible, "Screen activity was automatically treated as productive")
        }
        await SemanticChecks.check("Other visible activities support task-aware focus without requiring reading or phone labels") {
            let assessment = taskObservation(action: .other, attention: .focused, relation: .related,
                                             attentionReason: "当前任务是思考方案，连续姿态与任务相符")
            var attention = SemanticAttention()
            attention.update(assessment, capturedAt: 1, now: 1)
            try require(assessment.validated(frameCount: 2) && attention.suppressesPoseReminder(at: 1),
                        "Focused assessment was limited to the old reading label")
        }
        await SemanticChecks.check("A still or downward-looking person with uncertain attention does not accrue distraction") {
            for action in [SemanticAction.other, .readingWriting, .phoneUse] {
                let assessment = taskObservation(action: action, attention: .uncertain, relation: .unclear)
                var attention = SemanticAttention()
                for at in [0.0, 4.0, 8.0, 12.0] { attention.update(assessment, capturedAt: at, now: at) }
                try require(!attention.alertVisible && attention.distractionElapsed == 0, "Action or posture replaced an uncertain focus judgement")
                try require(!attention.suppressesPoseReminder(at: 12), "An uncertain assessment overrode local fallback")
            }
        }
        await SemanticChecks.check("Weak confidence or unclear task relevance cannot accrue AI distraction") {
            let cases = [
                taskObservation(action: .other, attention: .distracted, relation: .unrelated, confidence: .medium),
                taskObservation(action: .other, attention: .distracted, relation: .unrelated, confidence: .low),
                taskObservation(action: .other, attention: .distracted, relation: .unclear),
            ]
            for assessment in cases {
                var attention = SemanticAttention()
                for at in [0.0, 4.0, 8.0] { attention.update(assessment, capturedAt: at, now: at) }
                try require(!attention.alertVisible && attention.distractionElapsed == 0, "Uncertain task evidence was counted as distraction")
            }
        }
        await SemanticChecks.check("Definite distraction requires multiple current frames and a nonempty explanation") {
            let invalid = [
                taskObservation(action: .readingWriting, attention: .distracted, relation: .unrelated, evidence: [2]),
                taskObservation(action: .other, attention: .distracted, relation: .unrelated, evidence: [1, 2]),
                taskObservation(action: .other, attention: .distracted, relation: .unrelated, attentionReason: " \n "),
                taskObservation(action: .other, attention: .distracted, relation: .unrelated, attentionReason: String(repeating: "x", count: 241)),
            ]
            for (index, assessment) in invalid.enumerated() {
                try require(!assessment.validated(frameCount: index == 1 ? 3 : 2), "Unsupported attention evidence passed validation")
            }
        }
        await SemanticChecks.check("Contradictory task-relation and focus combinations are rejected") {
            let distractedButRelated = taskObservation(action: .other, attention: .distracted, relation: .related)
            let focusedButUnrelated = taskObservation(action: .other, attention: .focused, relation: .unrelated)
            try require(!distractedButRelated.validated(frameCount: 2), "Task-related behavior was accepted as clear off-task distraction")
            try require(!focusedButUnrelated.validated(frameCount: 2), "Unrelated activity was accepted as task focus")
            try require(!taskObservation(action: .unknown, attention: .focused, relation: .related).validated(frameCount: 2),
                        "An unknown action invented definite focus")
        }
        await SemanticChecks.check("Unknown task-aware judgement breaks a continuing off-task episode") {
            let distracted = taskObservation(action: .readingWriting, attention: .distracted, relation: .unrelated)
            var attention = SemanticAttention()
            attention.update(distracted, capturedAt: 0, now: 0)
            attention.update(distracted, capturedAt: 6, now: 6)
            attention.update(taskObservation(action: .readingWriting, attention: .uncertain, relation: .unclear), capturedAt: 7, now: 7)
            attention.update(distracted, capturedAt: 8, now: 8)
            try require(attention.distractionElapsed == 0 && !attention.alertVisible, "Unknown task relevance joined separate episodes")
        }
        await SemanticChecks.check("Task-aware focus clears a distraction episode with the existing recovery confirmation") {
            let distracted = taskObservation(action: .other, attention: .distracted, relation: .unrelated)
            let focusedPhone = taskObservation(action: .phoneUse, attention: .focused, relation: .related)
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(distracted, capturedAt: at, now: at) }
            attention.update(focusedPhone, capturedAt: 9, now: 9)
            try require(attention.alertVisible, "One focused response bypassed recovery confirmation")
            attention.update(focusedPhone, capturedAt: 11, now: 11)
            try require(!attention.alertVisible && attention.distractionElapsed == 0, "Task-related phone activity could not end distraction")
        }
        await SemanticChecks.check("API JSON cannot silently fall back from missing task judgement to old action rules") {
            let modern = taskObservation(action: .phoneUse, attention: .focused, relation: .related)
            let data = try JSONEncoder().encode(modern)
            let original = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            for missing in ["attention", "task_relation", "attention_reason"] {
                var object = original; object.removeValue(forKey: missing)
                let content = String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
                try requireThrows("A model response without task judgement used legacy action defaults") {
                    _ = try DeepSeekVisionClient.decodeResponse(responseContent(content), frameCount: 2)
                }
            }
        }
    }
}
