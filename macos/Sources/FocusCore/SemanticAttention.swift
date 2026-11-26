import Foundation

/// Images stay in a bounded memory window. Times are monotonic capture times, not API completion times.
public struct CameraFrame: Sendable {
    public let jpeg: Data
    public let signature: [UInt8]
    public let capturedAt: Double
    public let width: Int
    public let height: Int
    public init(jpeg: Data, signature: [UInt8], capturedAt: Double, width: Int, height: Int) {
        self.jpeg = jpeg; self.signature = signature; self.capturedAt = capturedAt
        self.width = width; self.height = height
    }
}

/// Change detection reduces duplicates; a heartbeat must bypass it so still phone use remains visible.
public struct FrameWindow {
    public private(set) var frames: [CameraFrame] = []
    public let minimumInterval: Double
    public let heartbeat: Double
    public let maximumAge: Double
    public let capacity: Int
    public let changeThreshold: Double
    public init(minimumInterval: Double = 0.5, heartbeat: Double = 2,
                maximumAge: Double = 6, capacity: Int = 4, changeThreshold: Double = 8) {
        self.minimumInterval = minimumInterval; self.heartbeat = heartbeat
        self.maximumAge = maximumAge; self.capacity = max(2, min(4, capacity))
        self.changeThreshold = changeThreshold
    }
    @discardableResult public mutating func offer(_ frame: CameraFrame) -> Bool {
        guard frame.capturedAt.isFinite, !frame.jpeg.isEmpty, frame.width > 0, frame.height > 0 else { return false }
        if let last = frames.last {
            let gap = frame.capturedAt - last.capturedAt
            guard gap >= minimumInterval else { return false }
            if gap < heartbeat && Self.difference(last.signature, frame.signature) < changeThreshold { return false }
        }
        frames.removeAll { frame.capturedAt - $0.capturedAt > maximumAge }
        frames.append(frame)
        if frames.count > capacity { frames.removeFirst(frames.count - capacity) }
        return true
    }
    public func recent(at now: Double) -> [CameraFrame] {
        frames.filter { now >= $0.capturedAt && now - $0.capturedAt <= maximumAge }
    }
    public mutating func reset() { frames.removeAll() }
    public static func difference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 255 }
        return zip(lhs, rhs).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(lhs.count)
    }
}

public enum SemanticAction: String, Codable, Sendable {
    case screenWork = "screen_work", readingWriting = "reading_writing", phoneUse = "phone_use", away, other, unknown
}
public enum SemanticConfidence: String, Codable, Sendable { case high, medium, low }
public enum SemanticFocus: String, Codable, Sendable { case focused, distracted, away, uncertain }
public enum SemanticTaskRelation: String, Codable, Sendable { case related, unrelated, unclear }

public struct SemanticObservation: Codable, Sendable {
    public let action: SemanticAction
    public let personPresent: Bool?
    public let phoneVisible: Bool?
    public let confidence: SemanticConfidence
    public let evidenceFrames: [Int]
    public let reason: String
    public let attention: SemanticFocus
    public let taskRelation: SemanticTaskRelation
    public let attentionReason: String
    public init(action: SemanticAction, personPresent: Bool?, phoneVisible: Bool?, confidence: SemanticConfidence,
                evidenceFrames: [Int], reason: String, attention: SemanticFocus? = nil,
                taskRelation: SemanticTaskRelation? = nil, attentionReason: String? = nil) {
        self.action = action; self.personPresent = personPresent; self.phoneVisible = phoneVisible
        self.confidence = confidence; self.evidenceFrames = evidenceFrames; self.reason = reason
        // Swift callers from the original local checks remain source-compatible. The synthesized
        // JSON decoder still REQUIRES all three new fields from a real model response.
        self.attention = attention ?? (action == .phoneUse ? .distracted : action == .away ? .away :
            (action == .screenWork || action == .readingWriting) ? .focused : .uncertain)
        self.taskRelation = taskRelation ?? (action == .phoneUse ? .unrelated :
            (action == .screenWork || action == .readingWriting) ? .related : .unclear)
        self.attentionReason = attentionReason ?? reason
    }
    enum CodingKeys: String, CodingKey {
        case action, confidence, reason, attention
        case personPresent = "person_present", phoneVisible = "phone_visible", evidenceFrames = "evidence_frames"
        case taskRelation = "task_relation", attentionReason = "attention_reason"
    }
    public func validated(frameCount: Int) -> Bool {
        guard (1...4).contains(frameCount), reason.count <= 240, attentionReason.count <= 240,
              Set(evidenceFrames).count == evidenceFrames.count,
              evidenceFrames.allSatisfy({ (1...frameCount).contains($0) }) else { return false }
        if action == .unknown {
            guard attention == .uncertain else { return false }
        } else {
            guard evidenceFrames.contains(frameCount) else { return false }
            switch action {
            case .phoneUse: guard personPresent == true && phoneVisible == true && evidenceFrames.count >= 2 else { return false }
            case .screenWork, .readingWriting, .other: guard personPresent == true else { return false }
            case .away: guard personPresent == false else { return false }
            case .unknown: break
            }
        }
        if attention != .uncertain {
            guard !attentionReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  evidenceFrames.contains(frameCount) else { return false }
        }
        switch attention {
        case .distracted: return personPresent == true && evidenceFrames.count >= 2 && taskRelation != .related
        case .focused: return personPresent == true && taskRelation == .related
        case .away: return personPresent == false && action == .away
        case .uncertain: return true
        }
    }
}

/// Bounded text memory, never a growing image conversation. Previous assessments are
/// explicitly supplied as fallible hypotheses, not additional visual evidence.
public struct SemanticContextEntry: Sendable {
    public let observation: SemanticObservation
    public let capturedAt: Double
    public init(observation: SemanticObservation, capturedAt: Double) {
        self.observation = observation; self.capturedAt = capturedAt
    }
}

/// Semantic observations have their own time scale; they must never be fed as 7.5 FPS FaceState samples.
public struct SemanticAttention {
    public private(set) var latest: SemanticObservation?
    public private(set) var observedAt: Double?
    public private(set) var alertVisible = false
    public private(set) var distractionElapsed = 0.0
    public var phoneDuration: Double { distractionElapsed }
    public let distractionDuration: Double
    public let maximumGap: Double
    public let maximumAge: Double
    public let cooldown: Double
    private var distractedSince: Double?
    private var returnSince: Double?
    private var lastProcessedCaptureTime: Double?
    private var cooldownUntil = -Double.infinity
    public init(distractionDuration: Double = 7, maximumGap: Double = 8, maximumAge: Double = 12, cooldown: Double = 25) {
        self.distractionDuration = distractionDuration; self.maximumGap = maximumGap
        self.maximumAge = maximumAge; self.cooldown = cooldown
    }
    public mutating func reset() { self = Self(distractionDuration: distractionDuration, maximumGap: maximumGap, maximumAge: maximumAge, cooldown: cooldown) }
    public mutating func invalidate() {
        latest = nil; observedAt = nil; alertVisible = false; distractedSince = nil; returnSince = nil; distractionElapsed = 0
    }
    public mutating func expire(at now: Double) {
        if let observedAt, !now.isFinite || now - observedAt > maximumAge { invalidate() }
    }
    public mutating func update(_ observation: SemanticObservation, capturedAt: Double, now: Double) {
        guard capturedAt.isFinite, now.isFinite else { invalidate(); return }
        // Unknown/error clears continuity, but cannot erase the ordering watermark and
        // allow an earlier phone observation to revive evidence after a newer unknown.
        if let processed = lastProcessedCaptureTime, capturedAt <= processed { return }
        guard capturedAt.isFinite, now.isFinite, now >= capturedAt, now - capturedAt <= maximumAge else { invalidate(); return }
        lastProcessedCaptureTime = capturedAt
        if let previous = observedAt {
            guard capturedAt > previous else { return }
            if capturedAt - previous > maximumGap { invalidate() }
        }
        guard observation.confidence == .high, observation.attention != .uncertain,
              observation.attention != .distracted || observation.taskRelation == .unrelated else { invalidate(); return }
        latest = observation; observedAt = capturedAt
        if observation.attention == .distracted && observation.personPresent == true {
            returnSince = nil
            distractedSince = distractedSince ?? capturedAt
            distractionElapsed = capturedAt - distractedSince!
            if distractionElapsed >= distractionDuration && now >= cooldownUntil { alertVisible = true }
        } else {
            distractedSince = nil; distractionElapsed = 0
            if alertVisible {
                returnSince = returnSince ?? capturedAt
                if capturedAt - returnSince! >= 1.5 {
                    alertVisible = false; cooldownUntil = now + cooldown; returnSince = nil
                }
            }
        }
    }
    public func suppressesPoseReminder(at now: Double) -> Bool {
        guard let latest, let observedAt, now >= observedAt, now - observedAt <= min(6, maximumAge) else { return false }
        return latest.attention == .focused && latest.taskRelation == .related && latest.confidence == .high && latest.personPresent == true
    }
}
