import Foundation

public enum ReminderStrategy: String, Codable {
    case legacy, dwell
}

/// Immutable inputs to a single phase. Phase 0 only uses the global scene.
public struct RecordingRules: Codable, Equatable {
    public static let currentVersion = "app-dwell-v1"
    public let version: String
    public let scene: String
    public let watchedApp: String
    public let dwellSeconds: Double
    public let strategy: ReminderStrategy

    public init(watchedApp: String = "com.apple.finder", dwellSeconds: Double = 30,
                strategy: ReminderStrategy = .legacy) {
        version = Self.currentVersion
        scene = "global"
        self.watchedApp = watchedApp
        self.dwellSeconds = dwellSeconds
        self.strategy = strategy
    }
}

public struct RecordedVision: Codable, Equatable {
    public let facePresent: Bool
    public let pitch, yaw, roll: Double?
    public init(facePresent: Bool, pitch: Double? = nil, yaw: Double? = nil, roll: Double? = nil) {
        self.facePresent = facePresent
        self.pitch = pitch.flatMap { $0.isFinite ? $0 : nil }
        self.yaw = yaw.flatMap { $0.isFinite ? $0 : nil }
        self.roll = roll.flatMap { $0.isFinite ? $0 : nil }
    }
}

public struct RecordedClassification: Codable, Equatable {
    public let value: String
    public let effectiveAt: Double
    public init(value: String, effectiveAt: Double) {
        self.value = value
        self.effectiveAt = effectiveAt
    }
}

public struct FeatureTick: Codable, Equatable {
    public let second: Int
    public let observedAt, uptime: Double
    public let appID: String?
    public let breakBefore: Bool
    public let vision: RecordedVision?
    public let classification: RecordedClassification?

    public init(second: Int, observedAt: Double, uptime: Double, appID: String?, breakBefore: Bool,
                vision: RecordedVision? = nil, classification: RecordedClassification? = nil) {
        self.second = second
        self.observedAt = observedAt
        self.uptime = uptime
        self.appID = appID
        self.breakBefore = breakBefore
        self.vision = vision
        self.classification = classification
    }
}

/// Half-open bounds in active seconds of the focus phase.
public struct RecordingSegment: Codable, Equatable {
    public enum Kind: String, Codable { case app, unknown }
    public let startSecond: Int
    public var endSecond: Int
    public let kind: Kind
    public let appID: String?
    public let reason: String
    public var proposedAtSecond: Int?
    public let id: String

    init(startSecond: Int, endSecond: Int, kind: Kind, appID: String?, reason: String) {
        self.startSecond = startSecond
        self.endSecond = endSecond
        self.kind = kind
        self.appID = appID
        self.reason = reason
        self.id = "s\(startSecond)"
    }
}

public struct DwellRule {
    private let rules: RecordingRules
    private var startedAtUptime = 0.0
    private var lastUptime: Double?
    public private(set) var current: RecordingSegment?
    public init(rules: RecordingRules) { self.rules = rules }

    public func gap(until second: Int) -> RecordingSegment? {
        let start = current?.endSecond ?? 0
        guard start < second else { return nil }
        return RecordingSegment(startSecond: start, endSecond: second, kind: .unknown, appID: nil,
                                reason: "missing-samples")
    }

    /// Returns only the segments to upsert. Wall time never establishes continuity.
    public mutating func ingest(_ tick: FeatureTick) -> [RecordingSegment] {
        guard tick.second >= (current?.endSecond ?? 0) else { return [] }
        let gap = gap(until: tick.second)
        let interval = lastUptime.map { tick.uptime - $0 } ?? 0
        var segment: RecordingSegment
        if let existing = current, gap == nil, !tick.breakBefore, interval > 0, interval <= 1.75,
           existing.appID == tick.appID {
            segment = existing
            segment.endSecond = tick.second + 1
        } else {
            startedAtUptime = tick.uptime
            let reason: String
            if tick.appID == nil { reason = "foreground-unavailable" }
            else { reason = tick.appID == rules.watchedApp ? "watched-app" : "foreground-app" }
            segment = RecordingSegment(startSecond: tick.second, endSecond: tick.second + 1,
                                       kind: tick.appID == nil ? .unknown : .app, appID: tick.appID, reason: reason)
        }
        if tick.appID == rules.watchedApp, segment.proposedAtSecond == nil,
           tick.uptime - startedAtUptime >= rules.dwellSeconds {
            segment.proposedAtSecond = tick.second
        }
        current = segment
        lastUptime = tick.uptime
        return (gap.map { [$0] } ?? []) + [segment]
    }
}

public enum RecordingReplay {
    public static func run(features: [FeatureTick], rules: RecordingRules, coveredSeconds: Int) -> [RecordingSegment] {
        var engine = DwellRule(rules: rules)
        var timeline: [RecordingSegment] = []
        for feature in features {
            for segment in engine.ingest(feature) {
                if timeline.last?.id == segment.id { timeline[timeline.count - 1] = segment }
                else { timeline.append(segment) }
            }
        }
        if let gap = engine.gap(until: coveredSeconds) { timeline.append(gap) }
        return timeline
    }
}
