import Foundation
import FocusCore

func testFrame(_ at: Double, value: UInt8 = 0) -> CameraFrame {
    CameraFrame(jpeg: Data([0xff, 0xd8, value, 0xff, 0xd9]),
                signature: Array(repeating: value, count: 64), capturedAt: at, width: 640, height: 360)
}

func observation(_ action: SemanticAction = .phoneUse, confidence: SemanticConfidence = .high,
                 present: Bool? = true, phone: Bool? = true, evidence: [Int] = [1, 2],
                 reason: String = "两帧均可见持握并操作手机") -> SemanticObservation {
    SemanticObservation(action: action, personPresent: present, phoneVisible: phone,
                        confidence: confidence, evidenceFrames: evidence, reason: reason)
}

@MainActor
enum CoreScenarios {
    static func run() async {
        await SemanticChecks.check("Static frames still enter the window every two seconds") {
            var window = FrameWindow()
            try require(window.offer(testFrame(0)), "First frame was rejected")
            for at in [0.1, 0.5, 1.0, 1.9] {
                try require(!window.offer(testFrame(at)), "An unchanged frame bypassed deduplication")
            }
            try require(window.offer(testFrame(2)), "Heartbeat did not bypass deduplication")
            try require(window.frames.map(\.capturedAt) == [0, 2], "Unexpected heartbeat timestamps")
        }
        await SemanticChecks.check("A changed frame is sampled promptly without exceeding the minimum interval") {
            var window = FrameWindow()
            _ = window.offer(testFrame(0))
            try require(!window.offer(testFrame(0.1, value: 60)), "Change detection bypassed rate limiting")
            try require(window.offer(testFrame(0.5, value: 60)), "Meaningful change was delayed to the heartbeat")
            try require(!window.offer(testFrame(0.9, value: 0)), "A second change bypassed rate limiting")
        }
        await SemanticChecks.check("The bounded window keeps current evidence and rejects reversed time") {
            var window = FrameWindow()
            for index in 0...7 {
                _ = window.offer(testFrame(Double(index) / 2, value: index.isMultiple(of: 2) ? 0 : 40))
            }
            try require(window.frames.count == 4, "The buffer is not bounded")
            try require(window.frames.map(\.capturedAt) == [2, 2.5, 3, 3.5], "Old frames displaced newer evidence")
            try require(!window.offer(testFrame(3.4, value: 90)), "An out-of-order frame was accepted")
            try require(window.frames.last?.capturedAt == 3.5, "A stale frame changed the window")
        }
        await SemanticChecks.check("No expired or future frame is offered as current evidence") {
            var window = FrameWindow()
            for at in [0.0, 2.0, 4.0, 6.0, 8.0] { _ = window.offer(testFrame(at)) }
            try require(window.frames.first?.capturedAt == 2, "Expired frame remained after a new arrival")
            try require(window.recent(at: 10.01).map(\.capturedAt) == [6, 8], "Expired capture timestamps were returned")
            try require(window.recent(at: 1).isEmpty, "Future frames were returned")
            try require(window.recent(at: .nan).isEmpty, "Nonfinite now exposed stale frames")
            window.reset()
            try require(window.frames.isEmpty, "Reset retained image bytes")
        }
        await SemanticChecks.check("Invalid image envelopes never enter the sampling window") {
            var window = FrameWindow()
            _ = window.offer(testFrame(0))
            let invalid = [
                CameraFrame(jpeg: Data(), signature: [0], capturedAt: 2, width: 640, height: 360),
                CameraFrame(jpeg: Data([1]), signature: [0], capturedAt: .nan, width: 640, height: 360),
                CameraFrame(jpeg: Data([1]), signature: [0], capturedAt: 2, width: 0, height: 360),
            ]
            for frame in invalid { try require(!window.offer(frame), "An invalid frame entered the window") }
            try require(window.frames.count == 1, "An invalid frame modified existing evidence")
        }
        await SemanticChecks.check("Signature differences handle unknown geometry without division errors") {
            try require(FrameWindow.difference([0, 100], [20, 80]) == 20, "Signature difference is incorrect")
            try require(FrameWindow.difference([], []) == 255, "Unknown signatures were treated as duplicates")
            try require(FrameWindow.difference([1], [1, 2]) == 255, "Different signature sizes were treated as comparable")
        }
        await SemanticChecks.check("Structured observations round-trip their explicit JSON field names") {
            let encoded = try JSONEncoder().encode(observation())
            let object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            try require(object["action"] as? String == "phone_use", "Unexpected action wire value")
            try require(object["person_present"] as? Bool == true, "person_present was not encoded")
            try require(object["phone_visible"] as? Bool == true, "phone_visible was not encoded")
            try require(object["evidence_frames"] as? [Int] == [1, 2], "Evidence indices were not encoded")
            let decoded = try JSONDecoder().decode(SemanticObservation.self, from: encoded)
            try require(decoded.validated(frameCount: 2), "A valid observation was rejected after decoding")
        }
        await SemanticChecks.check("Phone use requires a visible person, visible phone and two evidenced frames") {
            try require(observation().validated(frameCount: 2), "Valid phone operation evidence was rejected")
            for invalid in [
                observation(present: false), observation(present: nil), observation(phone: false),
                observation(phone: nil), observation(evidence: [2]), observation(evidence: [1]),
            ] {
                try require(!invalid.validated(frameCount: 2), "Unsupported phone-use classification was accepted")
            }
        }
        await SemanticChecks.check("Evidence cannot cite nonexistent, duplicate or only old frames") {
            for evidence in [[0, 2], [1, 3], [1, 1, 2], []] {
                try require(!observation(evidence: evidence).validated(frameCount: 2), "Invalid evidence index was accepted")
            }
            try require(!observation(evidence: [1, 2]).validated(frameCount: 3), "Only old frames were accepted as the current action")
            try require(!observation().validated(frameCount: 0), "A zero-frame answer was accepted")
            try require(!observation().validated(frameCount: 5), "An oversized frame count was accepted")
            try require(!observation(reason: String(repeating: "x", count: 241)).validated(frameCount: 2), "Oversized model reason was accepted")
        }
        await SemanticChecks.check("Reading, away and unknown have distinct evidence requirements") {
            try require(observation(.readingWriting, phone: false, evidence: [1]).validated(frameCount: 1), "Single-frame reading evidence was rejected")
            try require(!observation(.readingWriting, present: false, evidence: [1]).validated(frameCount: 1), "Reading without a person was accepted")
            try require(observation(.away, present: false, phone: nil, evidence: [1]).validated(frameCount: 1), "Away evidence was rejected")
            try require(!observation(.away, present: true, evidence: [1]).validated(frameCount: 1), "Away contradicted a visible person")
            try require(observation(.unknown, present: nil, phone: nil, evidence: []).validated(frameCount: 1), "Uncertainty required invented evidence")
        }
        await SemanticChecks.check("Short phone operations do not trigger, but sustained fresh evidence does") {
            var attention = SemanticAttention()
            for at in [0.0, 3.0, 6.0] { attention.update(observation(), capturedAt: at, now: at + 0.2) }
            try require(!attention.alertVisible && attention.phoneDuration == 6, "A short episode triggered")
            attention.update(observation(), capturedAt: 9, now: 9.2)
            try require(attention.alertVisible && attention.phoneDuration == 9, "Sustained phone evidence did not trigger")
        }
        await SemanticChecks.check("Repeated or reordered capture timestamps cannot lengthen an episode") {
            var attention = SemanticAttention()
            attention.update(observation(), capturedAt: 2, now: 2.1)
            attention.update(observation(), capturedAt: 5, now: 5.1)
            attention.update(observation(), capturedAt: 5, now: 7)
            attention.update(observation(), capturedAt: 4, now: 7)
            try require(attention.phoneDuration == 3 && attention.observedAt == 5, "Duplicate results accumulated time")
            try require(!attention.alertVisible, "Duplicate observations triggered a reminder")
        }
        await SemanticChecks.check("Unknown and low-confidence observations break continuity") {
            for interrupt in [observation(.unknown), observation(confidence: .medium), observation(confidence: .low)] {
                var attention = SemanticAttention()
                attention.update(observation(), capturedAt: 0, now: 0)
                attention.update(observation(), capturedAt: 6, now: 6)
                attention.update(interrupt, capturedAt: 7, now: 7)
                attention.update(observation(), capturedAt: 8, now: 8)
                try require(attention.phoneDuration == 0 && !attention.alertVisible, "Uncertain time joined two episodes")
            }
        }
        await SemanticChecks.check("Long gaps cannot borrow old phone evidence") {
            var attention = SemanticAttention()
            attention.update(observation(), capturedAt: 0, now: 0)
            attention.update(observation(), capturedAt: 6, now: 6)
            attention.update(observation(), capturedAt: 14.1, now: 14.2)
            try require(attention.phoneDuration == 0 && !attention.alertVisible, "A data gap counted as observed distraction")
        }
        await SemanticChecks.check("Unknown observations cannot be replaced by an older capture after invalidation") {
            var attention = SemanticAttention()
            attention.update(observation(), capturedAt: 3, now: 3)
            attention.update(observation(.unknown), capturedAt: 6, now: 6)
            attention.update(observation(), capturedAt: 5, now: 7)
            try require(attention.latest == nil && attention.observedAt == nil && attention.phoneDuration == 0,
                        "A capture older than the uncertainty boundary revived discarded evidence")
        }
        await SemanticChecks.check("Unknown observations do not erase reminder cooldown") {
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(observation(), capturedAt: at, now: at) }
            let work = observation(.screenWork, phone: false)
            attention.update(work, capturedAt: 9, now: 9)
            attention.update(work, capturedAt: 11, now: 11)
            attention.update(observation(.unknown), capturedAt: 12, now: 12)
            for at in [13.0, 17.0, 21.0, 25.0, 29.0, 33.0] {
                attention.update(observation(), capturedAt: at, now: at)
                try require(!attention.alertVisible, "Unknown evidence cleared the cooldown")
            }
            attention.update(observation(), capturedAt: 37, now: 37)
            try require(attention.alertVisible, "Cooldown never finished after uncertain evidence")
        }
        await SemanticChecks.check("Stale, future and nonfinite observations cannot produce a reminder") {
            for clocks in [(0.0, 13.0), (10.0, 9.0), (.nan, 10.0), (0.0, .infinity)] {
                var attention = SemanticAttention()
                attention.update(observation(), capturedAt: clocks.0, now: clocks.1)
                try require(attention.latest == nil && !attention.alertVisible, "An invalid clock pair entered semantic state")
            }
        }
        await SemanticChecks.check("Reading suppresses pose reminders only while fresh and high confidence") {
            var attention = SemanticAttention()
            attention.update(observation(.readingWriting, phone: false), capturedAt: 1, now: 1.2)
            try require(attention.suppressesPoseReminder(at: 7), "Fresh reading evidence did not suppress a pose-only reminder")
            try require(!attention.suppressesPoseReminder(at: 7.01), "Stale reading evidence still suppressed a reminder")
            try require(!attention.suppressesPoseReminder(at: 0), "Future reading evidence suppressed a reminder")
            attention.update(observation(.readingWriting, confidence: .medium, phone: false), capturedAt: 8, now: 8)
            try require(!attention.suppressesPoseReminder(at: 8), "Uncertain reading evidence suppressed a reminder")
        }
        await SemanticChecks.check("Expired semantic evidence clears a visible phone reminder") {
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(observation(), capturedAt: at, now: at) }
            try require(attention.alertVisible, "Precondition: a sustained episode should be visible")
            attention.expire(at: 20.01)
            try require(!attention.alertVisible && attention.latest == nil && attention.phoneDuration == 0, "Expired evidence remained actionable")
        }
        await SemanticChecks.check("Recovery needs fresh confirmation and subsequent reminders honor cooldown") {
            var attention = SemanticAttention()
            for at in [0.0, 4.0, 8.0] { attention.update(observation(), capturedAt: at, now: at) }
            let work = observation(.screenWork, phone: false)
            attention.update(work, capturedAt: 9, now: 9)
            try require(attention.alertVisible, "A single recovery result immediately cleared the episode")
            attention.update(work, capturedAt: 11, now: 11)
            try require(!attention.alertVisible, "Confirmed recovery did not clear the episode")
            for at in [12.0, 16.0, 20.0, 24.0, 28.0, 32.0] {
                attention.update(observation(), capturedAt: at, now: at)
                try require(!attention.alertVisible, "The same user was reminded again during cooldown")
            }
            attention.update(observation(), capturedAt: 36, now: 36)
            try require(attention.alertVisible, "A sustained episode after cooldown did not remind")
            attention.reset()
            try require(attention.latest == nil && !attention.alertVisible && attention.phoneDuration == 0, "Session reset retained semantic evidence")
        }
    }
}
