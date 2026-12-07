import Foundation

public enum ReminderStrategy: String, Codable {
    case legacy, dwell, desktop
}

/// Thresholds and the one presenting strategy are fixed when the native phase opens.
public struct RecordingRules: Codable, Equatable {
    public static let currentVersion = "desktop-attention-v1"
    public static let dwellVersion = "app-dwell-v2"
    public static let supportedVersions = ["app-dwell-v1", dwellVersion, currentVersion]
    public let version: String
    public let scene: String
    public let watchedApp: String
    public let dwellSeconds: Double
    public let strategy: ReminderStrategy
    public let switchThreshold: Int?

    public init(watchedApp: String, dwellSeconds: Double = 30,
                strategy: ReminderStrategy = .legacy, version: String = Self.dwellVersion) {
        self.version = version
        scene = "global"
        self.watchedApp = watchedApp
        self.dwellSeconds = dwellSeconds
        self.strategy = strategy
        self.switchThreshold = nil
    }

    public init(strongSeconds: Int = 30, switchThreshold: Int = 4, strategy: ReminderStrategy = .legacy) {
        version = Self.currentVersion
        scene = "task"
        watchedApp = ""
        dwellSeconds = Double(min(30, max(15, strongSeconds)))
        self.switchThreshold = min(20, max(2, switchThreshold))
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

// A v1 recording describes the single mode that actually applied at that time.
private struct LegacySceneSnapshot: Codable, Equatable {
    let theme, mode, screen, inputRhythm: String
    let allowedApps, allowedDomains: [String]
    let allowsLookingDown, allowsFixedGaze: Bool
    let confidence: Double
}
private enum RecordedProfile: Codable, Equatable {
    case task(SceneProfile), legacy(LegacySceneSnapshot)
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let profile = try? container.decode(SceneProfile.self) { self = .task(profile) }
        else { self = .legacy(try container.decode(LegacySceneSnapshot.self)) }
    }
    func encode(to encoder: Encoder) throws {
        switch self {
        case .task(let profile): try profile.encode(to: encoder)
        case .legacy(let profile): try profile.encode(to: encoder)
        }
    }
}
public struct FeatureTick: Codable, Equatable {
    public let second: Int
    public let observedAt, uptime: Double
    public let appID: String?
    public let breakBefore: Bool
    public let vision: RecordedVision?
    public let classification: RecordedClassification?
    public let activityMark: ActivityMark?
    public let titleAssessment: TitleAssessment?
    public let desktop: DesktopFeatures?
    public let taskId: String?
    public let subtaskId: String?
    private let snapshot: RecordedProfile?
    public var sceneProfile: SceneProfile? {
        if case .task(let profile) = snapshot { return profile }
        return nil
    }
    private enum CodingKeys: String, CodingKey {
        case second, observedAt, uptime, appID, breakBefore, vision, classification, activityMark, titleAssessment, desktop, taskId, subtaskId
        case snapshot = "sceneProfile"
    }

    public init(second: Int, observedAt: Double, uptime: Double, appID: String?, breakBefore: Bool,
                vision: RecordedVision? = nil, classification: RecordedClassification? = nil,
                desktop: DesktopFeatures? = nil, taskId: String? = nil, subtaskId: String? = nil, sceneProfile: SceneProfile? = nil,
                activityMark: ActivityMark? = nil, titleAssessment: TitleAssessment? = nil) {
        self.second = second
        self.observedAt = observedAt
        self.uptime = uptime
        self.appID = appID
        self.breakBefore = breakBefore
        self.vision = vision
        self.classification = classification
        self.activityMark = activityMark
        self.titleAssessment = titleAssessment
        self.desktop = desktop; self.taskId = taskId; self.subtaskId = subtaskId; self.snapshot = sceneProfile.map(RecordedProfile.task)
    }
}

/// Half-open bounds in active seconds of the focus phase.
public struct RecordingSegment: Codable, Equatable {
    public enum Kind: String, Codable { case app, unknown, away }
    public let startSecond: Int
    public var endSecond: Int
    public let kind: Kind
    public let appID: String?
    public let reason: String
    public var proposedAtSecond: Int?
    public var budgetWeight: Double?
    public var budgetNotices: [BudgetNotice]?
    public let id: String

    public var budgetSeconds: Double { Double(endSecond - startSecond) * (budgetWeight ?? 0) }

    static func gap(after current: Self?, until second: Int) -> Self? {
        let start = current?.endSecond ?? 0
        guard start < second else { return nil }
        return Self(startSecond: start, endSecond: second, kind: .unknown, appID: nil, reason: "missing-samples")
    }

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
        RecordingSegment.gap(after: current, until: second)
    }

    /// Returns only the segments to upsert. Wall time never establishes continuity.
    public mutating func ingest(_ tick: FeatureTick) -> [RecordingSegment] {
        guard tick.second >= (current?.endSecond ?? 0) else { return [] }
        let gap = gap(until: tick.second)
        let interval = lastUptime.map { tick.uptime - $0 } ?? 0
        let domain = tick.desktop?.domainStatus == .available ? tick.desktop?.domain : nil
        let allowed = rules.version == RecordingRules.dwellVersion &&
            tick.sceneProfile?.matches(appID: tick.appID, appName: tick.desktop?.appName, domain: domain) == true
        let reason: String
        if tick.appID == nil { reason = "foreground-unavailable" }
        else if allowed { reason = "task-scenario" }
        else { reason = tick.appID == rules.watchedApp ? "watched-app" : "foreground-app" }
        var segment: RecordingSegment
        if let existing = current, gap == nil, !tick.breakBefore, interval > 0, interval <= 1.75,
           existing.appID == tick.appID, existing.reason == reason {
            segment = existing
            segment.endSecond = tick.second + 1
        } else {
            startedAtUptime = tick.uptime
            segment = RecordingSegment(startSecond: tick.second, endSecond: tick.second + 1,
                                       kind: tick.appID == nil ? .unknown : .app, appID: tick.appID, reason: reason)
        }
        if !allowed, tick.appID == rules.watchedApp, segment.proposedAtSecond == nil,
           tick.uptime - startedAtUptime >= rules.dwellSeconds {
            segment.proposedAtSecond = tick.second
        }
        current = segment
        lastUptime = tick.uptime
        return (gap.map { [$0] } ?? []) + [segment]
    }
}

public enum RecordingReplay {
    public static func run(features: [FeatureTick], rules: RecordingRules, coveredSeconds: Int,
                           onTick: ((FeatureTick, AttentionWindows?) -> Void)? = nil) -> [RecordingSegment] {
        var engine = RecordingRuleEngine(rules: rules)
        var timeline: [RecordingSegment] = []
        for feature in features {
            for segment in engine.ingest(feature) {
                if timeline.last?.id == segment.id { timeline[timeline.count - 1] = segment }
                else { timeline.append(segment) }
            }
            onTick?(feature, engine.windows)
        }
        if let gap = engine.gap(until: coveredSeconds) { timeline.append(gap) }
        return timeline
    }
}
