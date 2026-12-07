import Foundation

public enum ActivityMark: String, Codable { case allowed, blocked }

public struct ActivityLists: Codable, Equatable {
    public let allowed, blocked: [String]

    public init(allowed: [String] = [], blocked: [String] = []) {
        func normalized(_ entries: [String]) -> [String] {
            Array(Set(entries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter(SceneProfile.isDomain))).sorted()
        }
        self.allowed = normalized(allowed)
        self.blocked = normalized(blocked)
    }

    public func mark(appID: String?, domain: String?) -> ActivityMark? {
        func exact(_ key: String) -> ActivityMark? {
            if blocked.contains(key) { return .blocked }
            return allowed.contains(key) ? .allowed : nil
        }
        if let match = Self.domainMatch(domain, matching: exact) { return match }
        return appID.flatMap { exact($0.lowercased()) }
    }

    fileprivate static func domainMatch<T>(_ domain: String?, matching: (String) -> T?) -> T? {
        guard let domain else { return nil }
        var host = domain.lowercased()[...]
        while !host.isEmpty {
            if let match = matching(String(host)) { return match }
            guard let dot = host.firstIndex(of: ".") else { break }
            host = host[host.index(after: dot)...]
        }
        return nil
    }
}

public enum TitleVerdict: String, Codable, Sendable {
    case related, unrelatedEntertainment, unrelated, uncertain
}

public struct TitleAssessment: Codable, Equatable {
    public let verdict: TitleVerdict
    public let effectiveAt: Double
    public init(verdict: TitleVerdict, effectiveAt: Double) {
        self.verdict = verdict
        self.effectiveAt = effectiveAt
    }
}

public struct BudgetContribution: Codable, Equatable {
    public let segmentID: String
    public var seconds: Double
}

public struct BudgetNotice: Codable, Equatable {
    public let id: String
    public let second: Int
    public let contributions: [BudgetContribution]
    init(second: Int, contributions: [BudgetContribution]) {
        id = "budget-\(second)"
        self.second = second
        self.contributions = contributions
    }
}

public struct AttentionWindows: Encodable, Equatable {
    public fileprivate(set) var restrictedSeconds30 = 0.0
    public fileprivate(set) var weakBudget60 = 0.0
    public fileprivate(set) var switches120 = 0
}

/// Old rounds retain their original engine in both the native timer and the CLI.
public struct RecordingRuleEngine {
    private var dwell: DwellRule
    private var desktop: DesktopAttentionRule?
    public init(rules: RecordingRules) {
        dwell = DwellRule(rules: rules)
        if rules.version == RecordingRules.currentVersion { desktop = DesktopAttentionRule(rules: rules) }
    }

    public var current: RecordingSegment? { desktop?.current ?? dwell.current }
    public var windows: AttentionWindows? { desktop?.windows }
    public var strongSegmentID: String? {
        if let desktop { return desktop.strongSegmentID }
        guard let segment = dwell.current, segment.proposedAtSecond != nil else { return nil }
        return segment.id
    }

    public func gap(until second: Int) -> RecordingSegment? { RecordingSegment.gap(after: current, until: second) }

    public mutating func ingest(_ tick: FeatureTick) -> [RecordingSegment] {
        desktop?.ingest(tick) ?? dwell.ingest(tick)
    }
}

private struct DesktopActivity: Equatable {
    let app: String
    let domain: String?
    init?(_ tick: FeatureTick) {
        guard let app = tick.appID else { return nil }
        self.app = app.lowercased()
        domain = tick.desktop?.availableDomain?.lowercased()
    }
}

private enum DesktopEvidence {
    case allowed(String), weak(String, Double), restricted(String), unknown
    var reason: String {
        switch self {
        case .allowed(let reason), .weak(let reason, _), .restricted(let reason): return reason
        case .unknown: return "foreground-unavailable"
        }
    }
    var isRisk: Bool {
        switch self {
        case .restricted, .weak: return true
        default: return false
        }
    }
    var isRestricted: Bool {
        if case .restricted = self { return true }
        return false
    }
}

/// Only this value type changes evidence, segment identity and half-second budget credits.
private struct DesktopAttentionRule {
    let rules: RecordingRules
    var current: RecordingSegment?
    var windows = AttentionWindows()
    var strongSegmentID: String?
    private var lastUptime: Double?
    private var lastActivity: DesktopActivity?
    private var lastProfile: SceneProfile?
    private var lastTask: String?
    private var lastInput: Double?
    private var lastSwitchEligible = false
    private var awaitingDomain: (app: String, uptime: Double)?
    private var restrictedSince: Double?
    private var recentSwitches: [(uptime: Double, count: Int)] = []
    private var recentWeak: [(uptime: Double, weight: Double)] = []
    private var unspent = 0.0
    private var contributions: [BudgetContribution] = []
    private var strongReason: String?

    init(rules: RecordingRules) { self.rules = rules }

    private static let restrictedSites: Set<String> = ["youtube.com", "bilibili.com", "douyin.com", "tiktok.com"]
    private static let graySites: Set<String> = ["reddit.com", "x.com", "weibo.com"]

    private mutating func evidence(for tick: FeatureTick, activity: DesktopActivity?) -> DesktopEvidence {
        guard let activity else { return .unknown }
        let profile = tick.sceneProfile
        let confident = (profile?.confidence ?? 0) >= SceneProfile.minimumConfidence
        let paper = profile?.offscreenOnly == true
        if lastActivity != activity || (tick.desktop?.appSwitches ?? 0) > 0 || tick.desktop?.inputStatus != .available { lastInput = nil }
        if tick.desktop?.inputStatus == .available, let input = tick.desktop?.input,
           input.keys > 0 || input.clicks > 0 || input.scrolls > 0 { lastInput = tick.uptime }
        // An old foreground window is not evidence of computer use during paper work.
        if paper, lastInput.map({ tick.uptime - $0 <= 3 }) != true { return .allowed("offscreen-idle") }
        switch tick.activityMark {
        case .allowed: return .allowed("user-allowed")
        case .blocked: return .restricted("user-blocked")
        case nil: break
        }
        let matches = profile?.matches(appID: tick.appID, appName: tick.desktop?.appName, domain: activity.domain) == true
        if paper { return matches ? .allowed("task-scenario") : .restricted("offscreen-active") }
        var verdict: TitleVerdict?
        if confident, tick.desktop?.titleStatus == .available, let assessment = tick.titleAssessment,
           assessment.effectiveAt <= tick.observedAt { verdict = assessment.verdict }
        if verdict == .related { return .allowed("related-title") }
        if verdict == .unrelatedEntertainment { return .restricted("unrelated-entertainment") }
        if matches { return .allowed("task-scenario") }
        let listed: DesktopEvidence? = ActivityLists.domainMatch(activity.domain) { host in
            if Self.restrictedSites.contains(host) { return .restricted("restricted-site") }
            if Self.graySites.contains(host) { return .weak("gray-site", 0.5) }
            return nil
        }
        if let listed, listed.isRestricted { return listed }
        if verdict == .unrelated { return .weak("unrelated-title", 1) }
        return listed ?? .allowed("foreground-app")
    }

    private mutating func resetContinuity() {
        lastActivity = nil
        lastSwitchEligible = false
        awaitingDomain = nil
        restrictedSince = nil
        lastInput = nil
        strongSegmentID = nil
        strongReason = nil
        recentSwitches.removeAll()
        recentWeak.removeAll()
        windows = AttentionWindows()
    }

    private mutating func updateSwitches(_ tick: FeatureTick, activity: DesktopActivity?, evidence: DesktopEvidence,
                                         activations: Int, confirmed: Int) -> Bool {
        let eligible: Bool
        switch evidence {
        case .restricted(let reason): eligible = reason != "offscreen-active" && tick.sceneProfile?.offscreenOnly != true
        case .weak:
            eligible = ActivityLists.domainMatch(activity?.domain) { Self.graySites.contains($0) ? true : nil } == true
        default: eligible = false
        }
        let changedApp = lastActivity?.app != activity?.app
        let changedSite = lastActivity?.domain != nil && activity?.domain != nil && lastActivity?.domain != activity?.domain
        let adjacent = activations == 0 || (activations == 1 && changedApp)
        let pendingBrowser = tick.desktop?.domainStatus == .pending
        let observed = adjacent && !pendingBrowser && eligible && lastSwitchEligible && (changedApp || changedSite)
        var count = max(confirmed, observed ? 1 : 0)
        var at = tick.uptime
        // A browser-wide mark can be overridden by the first resolved tab. Preserve this activation until then.
        let prior = awaitingDomain
        awaitingDomain = nil
        if let prior, prior.app == activity?.app, activations == 0, tick.uptime - prior.uptime <= 2.5 {
            if pendingBrowser { awaitingDomain = prior }
            else if eligible { count = max(count, 1); at = prior.uptime }
        }
        if adjacent, changedApp, lastSwitchEligible, let activity, pendingBrowser {
            awaitingDomain = (activity.app, tick.uptime)
        }
        recentSwitches.removeAll { tick.uptime - $0.uptime >= 120 }
        if count > 0 { recentSwitches.append((at, count)) }
        windows.switches120 = recentSwitches.reduce(0) { $0 + $1.count }
        lastSwitchEligible = eligible && !pendingBrowser
        return count > 0 && lastSwitchEligible
    }

    mutating func ingest(_ tick: FeatureTick) -> [RecordingSegment] {
        guard tick.second >= (current?.endSecond ?? 0) else { return [] }
        let gap = RecordingSegment.gap(after: current, until: tick.second)
        let interval = lastUptime.map { tick.uptime - $0 } ?? 0
        let continuous = gap == nil && !tick.breakBefore && interval > 0 && interval <= 1.75 &&
            lastTask == tick.taskId && lastProfile == tick.sceneProfile
        if !continuous || tick.appID == nil { resetContinuity() }
        let activity = DesktopActivity(tick)
        let evidence = evidence(for: tick, activity: activity)
        let activations = tick.desktop?.appSwitches ?? 0
        let confirmed = continuous && tick.sceneProfile?.offscreenOnly != true ? min(activations, tick.desktop?.blockedAppSwitches ?? 0) : 0
        let switched = updateSwitches(tick, activity: activity, evidence: evidence, activations: activations, confirmed: confirmed)
        if evidence.isRestricted {
            if restrictedSince == nil || activity != lastActivity || activations > 0 { restrictedSince = tick.uptime }
        } else { restrictedSince = nil }
        windows.restrictedSeconds30 = min(30, tick.uptime - (restrictedSince ?? tick.uptime))

        if (!evidence.isRisk && awaitingDomain == nil) || (activations > 1 && confirmed < activations) {
            strongSegmentID = nil
            strongReason = nil
        }
        let wasStrong = strongSegmentID != nil
        if !wasStrong {
            if evidence.isRestricted && windows.restrictedSeconds30 >= rules.dwellSeconds { strongReason = evidence.reason }
            else if switched && windows.switches120 >= (rules.switchThreshold ?? 4) {
                strongReason = "frequent-switches"
            }
        }
        let reason = strongReason.map { "strong-" + $0 } ?? evidence.reason
        var weight = 0.0
        if strongReason == nil, case .weak(_, let credit) = evidence { weight = credit }

        var segment: RecordingSegment
        if continuous, activations == 0, var existing = current, existing.reason == reason, activity == lastActivity,
           existing.appID == tick.appID, (existing.budgetWeight ?? 0) == weight {
            existing.endSecond = tick.second + 1
            segment = existing
        } else {
            segment = RecordingSegment(startSecond: tick.second, endSecond: tick.second + 1,
                                       kind: activity == nil ? .unknown : .app, appID: tick.appID, reason: reason)
            if weight > 0 { segment.budgetWeight = weight }
        }
        if strongReason != nil && !wasStrong {
            strongSegmentID = segment.id
            segment.proposedAtSecond = tick.second
        }
        recentWeak.removeAll { tick.uptime - $0.uptime >= 60 }
        if weight > 0 {
            recentWeak.append((tick.uptime, weight))
            credit(weight, second: tick.second, segment: &segment)
        }
        windows.weakBudget60 = recentWeak.reduce(0) { $0 + $1.weight }
        lastTask = tick.taskId
        lastProfile = tick.sceneProfile
        lastActivity = activity
        lastUptime = tick.uptime
        current = segment
        return (gap.map { [$0] } ?? []) + [segment]
    }

    private mutating func credit(_ weight: Double, second: Int, segment: inout RecordingSegment) {
        let used = min(weight, 60 - unspent)
        if contributions.last?.segmentID == segment.id { contributions[contributions.count - 1].seconds += used }
        else { contributions.append(BudgetContribution(segmentID: segment.id, seconds: used)) }
        unspent += used
        guard unspent == 60 else { return }
        let notice = BudgetNotice(second: second, contributions: contributions)
        segment.budgetNotices = (segment.budgetNotices ?? []) + [notice]
        unspent = weight - used
        contributions = unspent > 0 ? [BudgetContribution(segmentID: segment.id, seconds: unspent)] : []
    }
}
