import FocusCore
import FocusRecording
import FocusStorage
import Foundation

private let attentionBrowser = "com.apple.Safari"
private let observationStart = 1_800_000_000.0
private let ragProfile = SceneProfile(theme: "学习 RAG", confidence: 0.95,
                                      scenarios: [.preset(.video), .preset(.reading), .preset(.coding)])

private struct DesktopActivity {
    var app: String? = attentionBrowser
    var site: String? = nil
    var title: String? = nil
    var keys: Int? = 0

    func features(at uptime: Double) -> DesktopFeatures {
        var desktop = DesktopFeatures()
        desktop.domainStatus = site == nil ? .unavailable : .available
        desktop.domain = site
        desktop.domainSampleUptime = site.map { _ in uptime }
        desktop.titleStatus = title == nil ? .unavailable : .available
        desktop.windowTitle = title
        desktop.titleSampleUptime = title.map { _ in uptime }
        desktop.inputStatus = keys == nil ? .denied : .available
        if let keys {
            var input = InputActivity()
            input.keys = keys
            desktop.input = input
        }
        return desktop
    }

    func tick(_ second: Int, profile: SceneProfile? = nil, vision: RecordedVision? = nil,
              breakBefore: Bool = false, verdict: TitleVerdict? = nil) -> FeatureTick {
        let uptime = 1_000 + Double(second)
        return FeatureTick(second: second, observedAt: observationStart + Double(second), uptime: uptime,
                           appID: app, breakBefore: breakBefore, vision: vision,
                           desktop: features(at: uptime), taskId: "task", sceneProfile: profile,
                           titleAssessment: verdict.map { TitleAssessment(verdict: $0, effectiveAt: observationStart + Double(second)) })
    }
}

private final class AttentionRecording {
    private final class Source { var activity = DesktopActivity() }
    private let source = Source()
    private let database: URL
    private let phases: [FocusPhase]
    let coordinator: RecordingCoordinator

    init(database: URL, rules: RecordingRules, phases: [FocusPhase]) throws {
        self.database = database
        self.phases = phases
        let store = try RecordingStore(url: database)
        coordinator = RecordingCoordinator(store: store, rules: rules) { [source] uptime in
            (source.activity.app, source.activity.features(at: uptime))
        }
    }

    func schedule(profile: SceneProfile? = nil, start: Int? = 0, elapsed: Int = 0) -> FocusSchedule {
        FocusSchedule(running: start != nil, startedAt: start.map { observationStart + Double($0) },
                      elapsed: Double(elapsed), phases: phases, monitoring: false,
                      sessionId: "attention", taskId: "task", sceneProfile: profile)
    }

    func sample(at wall: Double, activity: DesktopActivity, schedule: FocusSchedule) throws {
        source.activity = activity
        try coordinator.update(schedule: schedule, at: observationStart + wall, uptime: 1_000 + wall)
    }

    func read(phase: Int = 0) throws -> RoundRecording {
        let reader = try RecordingStore(url: database, readOnly: true)
        let recording = try reader.recording("attention#\(phase)")
        try requireLiveReplayAgreement(recording)
        return recording
    }
}

private func checkCandidateTitlesAndMarks(_ rules: RecordingRules) throws {
    try withTemporaryDatabase { database in
        let trace = try AttentionRecording(database: database, rules: rules, phases: [.init(kind: "focus", seconds: 215)])
        let study = trace.schedule(profile: ragProfile)
        var uncertain = ragProfile
        uncertain.confidence = 0.25
        let global = trace.schedule(profile: uncertain)
        let course = DesktopActivity(site: "www.youtube.com", title: "RAG 课程")
        let entertainment = DesktopActivity(site: course.site, title: "公开喜剧节目")
        let docs = DesktopActivity(site: "docs.langchain.com", title: "检索文档")
        var assessment: TitleAssessment?
        trace.coordinator.resolveTitle = { _, _, _, _, _ in assessment }

        for second in 0...215 {
            let activity: DesktopActivity
            assessment = nil
            switch second {
            case 0..<6: activity = course
            case 6..<12, 170..<175, 210...215: activity = docs
            case 12..<18: activity = DesktopActivity(app: "com.microsoft.VSCode", keys: 1)
            case 18..<50, 95..<100, 135..<170:
                activity = course
                assessment = .init(verdict: .related, effectiveAt: observationStart + Double(second))
            case 50..<60: activity = entertainment // Still waiting for the new title result.
            case 60..<95, 100..<135:
                activity = entertainment
                assessment = .init(verdict: .unrelatedEntertainment, effectiveAt: observationStart + 60)
            default: activity = course
            }
            switch second {
            case 100: trace.coordinator.activityLists = ActivityLists(allowed: ["youtube.com"], blocked: [attentionBrowser])
            case 135: trace.coordinator.activityLists = ActivityLists(allowed: [attentionBrowser], blocked: ["youtube.com"])
            case 170: trace.coordinator.activityLists = ActivityLists(allowed: [], blocked: [])
            default: break
            }
            try trace.sample(at: Double(second), activity: activity, schedule: (175..<210).contains(second) ? global : study)
            let expectedStrong = (90..<95).contains(second) || (165..<170).contains(second) || (205..<210).contains(second)
            try require((trace.coordinator.proposedReminderID != nil) == expectedStrong,
                        "Wrong live intent for the title, selected candidates or explicit list at second \(second)")
        }
        let recording = try trace.read()
        try require(recording.segments.compactMap(\.proposedAtSecond) == [90, 165, 205],
                    "A same-site title or explicit mark lost its own dwell interval in SQLite")
        try require(recording.segments.allSatisfy { ($0.budgetWeight ?? 0) == 0 } && recording.reminders.isEmpty,
                    "An allowed or strongly restricted interval consumed weak budget or recorded an unshown reminder")
    }
}

private func checkPaperActivity(_ rules: RecordingRules) throws {
    let dictionary = "com.apple.Dictionary"
    let paper = SceneCandidate(name: "手写译文", focusSurface: .offscreen, allowedApps: [dictionary],
                               allowedSites: [], inputCadence: .low, headDownOK: true, staringOK: false)
    let profile = SceneProfile(theme: paper.name, confidence: 1, scenarios: [paper])
    let headDown = RecordedVision(facePresent: true, pitch: -45)
    let ticks = (0..<200).map { second -> FeatureTick in
        let activity: DesktopActivity
        switch second {
        case 0..<40: activity = DesktopActivity(site: "www.tiktok.com")
        case 40..<80, 155..<200: activity = DesktopActivity(app: dictionary, title: "喜剧演员", keys: 2)
        case 80..<115: activity = DesktopActivity(site: "www.tiktok.com", keys: nil)
        default: activity = DesktopActivity(app: "org.example.UnlistedEditor", title: "手写译文", keys: 1)
        }
        return activity.tick(second, profile: profile, vision: headDown,
                             verdict: activity.app == dictionary ? .unrelatedEntertainment : .related)
    }
    let segments = RecordingReplay.run(features: ticks, rules: rules, coveredSeconds: ticks.count)
    let proposals = segments.compactMap(\.proposedAtSecond)
    try require(proposals == [145],
                "Paper work should only trigger after sustained input in the unlisted editor, saw \(proposals)")
    try require(segments.allSatisfy { ($0.budgetWeight ?? 0) == 0 },
                "A quiet foreground window, head-down posture or allowed dictionary charged the paper task")
    let alternating = (0..<40).map { second in
        DesktopActivity(app: second.isMultiple(of: 2) ? "test.one" : "test.two", keys: 1).tick(second, profile: profile)
    }
    try require(RecordingReplay.run(features: alternating, rules: rules, coveredSeconds: 40).allSatisfy { $0.proposedAtSecond == nil },
                "Alternating ordinary apps bypassed the paper scene's sustained-input requirement")
}

private func checkPendingAndBatchedSwitches() throws {
    func tick(_ second: Int, _ app: String, _ domain: String?, pending: Bool = false, activations: Int = 0,
              blocked: Int = 0, mark: ActivityMark? = nil) -> FeatureTick {
        var desktop = DesktopFeatures(appSwitches: activations)
        desktop.domainStatus = pending ? .pending : .available
        desktop.domain = domain
        desktop.blockedAppSwitches = blocked
        return FeatureTick(second: second, observedAt: Double(second), uptime: Double(second), appID: app,
                           breakBefore: second == 0, desktop: desktop, activityMark: mark)
    }
    let rules = RecordingRules(switchThreshold: 2)
    let chrome = "com.google.Chrome"
    let inputs = [tick(0, attentionBrowser, "reddit.com"), tick(1, chrome, nil, pending: true, activations: 1),
                  tick(2, chrome, "x.com"), tick(3, attentionBrowser, nil, pending: true, activations: 1),
                  tick(4, attentionBrowser, "reddit.com"), tick(5, chrome, nil, pending: true, activations: 1),
                  tick(6, chrome, "x.com"), tick(7, chrome, "work.example")]
    var live = RecordingRuleEngine(rules: rules)
    for sample in inputs {
        _ = live.ingest(sample)
        try require(live.strongSegmentID == ((4...6).contains(sample.second) ? "s4" : nil),
                    "A pending tab ended the strong episode or a confirmed allowed site failed to release it")
    }
    try require(RecordingReplay.run(features: inputs, rules: rules, coveredSeconds: 8).compactMap(\.proposedAtSecond) == [4],
                "An asynchronous domain read lost or duplicated a verified browser transition")
    let intermediateAllowed = [tick(0, attentionBrowser, "reddit.com"), tick(1, chrome, nil, pending: true, activations: 1),
                               tick(2, chrome, "work.example"), tick(3, chrome, "reddit.com"), tick(4, chrome, "x.com")]
    try require(RecordingReplay.run(features: intermediateAllowed, rules: rules, coveredSeconds: 5).allSatisfy { $0.proposedAtSecond == nil },
                "An allowed first tab was counted as a gray-site switch")
    for (browserMark, siteMark) in [(ActivityMark.blocked, ActivityMark.allowed), (.allowed, .blocked)] {
        let conflicting = [tick(0, attentionBrowser, "reddit.com"), tick(1, attentionBrowser, "x.com"),
                           tick(2, chrome, nil, pending: true, activations: 1, mark: browserMark),
                           tick(3, chrome, "marked.example", mark: siteMark)]
        let proposals = RecordingReplay.run(features: conflicting, rules: rules, coveredSeconds: 4).compactMap(\.proposedAtSecond)
        try require(proposals == (siteMark == .allowed ? [] : [3]), "A pending browser mark overruled the specific site's switch decision")
    }
    let batch = [tick(0, "test.blocked", nil, mark: .blocked), tick(1, "test.blocked", nil, activations: 2, blocked: 2, mark: .blocked)]
    try require(RecordingReplay.run(features: batch, rules: rules, coveredSeconds: 2).compactMap(\.proposedAtSecond) == [1],
                "Two verified blocked-app transitions in one sample were lost")
}

private func checkAttentionWindows() throws {
    try withTemporaryDatabase { database in
        let rules = RecordingRules(strongSeconds: 30, switchThreshold: 2, strategy: .desktop)
        let trace = try AttentionRecording(database: database, rules: rules, phases: [.init(kind: "focus", seconds: 160)])
        let schedule = trace.schedule()
        trace.coordinator.activityLists = ActivityLists(allowed: ["work.example"], blocked: [])
        let reddit = DesktopActivity(site: "reddit.com")
        let otherGraySite = DesktopActivity(site: "x.com")
        let allowed = DesktopActivity(site: "work.example")
        for second in 0...160 {
            let activity: DesktopActivity
            switch second {
            case 0: activity = reddit
            case 1...120, 122: activity = otherGraySite
            case 121, 125...157: activity = DesktopActivity(site: "tiktok.com")
            default: activity = allowed
            }
            try trace.sample(at: Double(second), activity: activity, schedule: schedule)
            let windows = trace.coordinator.attentionWindows
            switch second {
            case 120, 121:
                try require(windows?.switches120 == 1 && trace.coordinator.proposedReminderID == nil,
                            "At second \(second), the half-open 120-second window should contain one restricted switch")
            case 122:
                try require(windows?.switches120 == 2 && trace.coordinator.proposedReminderID != nil,
                            "Two restricted-site changes inside 120 seconds failed to trigger at the configured count")
            case 123, 158:
                try require(trace.coordinator.proposedReminderID == nil, "Returning to an allowed site left the strong intent active")
            case 154:
                try require(windows?.restrictedSeconds30 == 29 && trace.coordinator.proposedReminderID == nil,
                            "The 30-second dwell window reached its threshold on the 29-second sample")
            case 155, 157:
                try require(windows?.restrictedSeconds30 == 30 && trace.coordinator.proposedReminderID != nil,
                            "A completed 30-second dwell must stay capped and keep one strong intent")
            default: break
            }
        }
        let recorded = try trace.read()
        try require(recorded.segments.compactMap(\.proposedAtSecond) == [122, 155],
                    "A rolling threshold fired again without a new qualifying episode")
    }
}

private func checkInterruptedAttentionDwell() throws {
    let rules = RecordingRules(strongSeconds: 15, switchThreshold: 4, strategy: .desktop)
    let restricted = DesktopActivity(site: "tiktok.com")
    var ticks = (0..<30).map { restricted.tick($0, breakBefore: $0 == 15) }
    ticks += (33...50).map { restricted.tick($0) }
    let segments = RecordingReplay.run(features: ticks, rules: rules, coveredSeconds: 51)
    try require(segments.compactMap(\.proposedAtSecond) == [48] &&
                segments.contains { $0.kind == .unknown && $0.startSecond == 30 && $0.endSecond == 33 },
                "A pause or missing samples joined two short periods into a strong reminder")
}

private func checkBudgetAcrossPause(_ rules: RecordingRules) throws {
    try withTemporaryDatabase { database in
        let phases = [FocusPhase(kind: "focus", seconds: 190), FocusPhase(kind: "break", seconds: 4),
                      FocusPhase(kind: "focus", seconds: 60)]
        let trace = try AttentionRecording(database: database, rules: rules, phases: phases)
        let running = trace.schedule(profile: ragProfile)
        let paused = trace.schedule(profile: ragProfile, start: nil, elapsed: 101)
        let resumed = trace.schedule(profile: ragProfile, start: 166, elapsed: 101)
        let gray = DesktopActivity(site: "reddit.com")
        let allowed = DesktopActivity(site: "docs.langchain.com")
        // Both the gray-site rule and the title verdict apply to this same second.
        let unrelated = DesktopActivity(site: "x.com", title: "外语书目")
        var assessment: TitleAssessment?
        trace.coordinator.resolveTitle = { _, _, _, _, _ in assessment }

        for wall in 0...319 {
            let schedule = wall < 101 ? running : (wall < 166 ? paused : resumed)
            let activity: DesktopActivity
            switch wall {
            case 0..<81, 235: activity = gray
            case 81..<91: activity = allowed
            default: activity = unrelated
            }
            assessment = activity.title == nil ? nil : .init(verdict: .unrelated, effectiveAt: observationStart + 91)
            try trace.sample(at: Double(wall), activity: activity, schedule: schedule)
            if wall == 80 || wall == 90 {
                let expected = wall == 80 ? 30.0 : 25.0
                try require(trace.coordinator.attentionWindows?.weakBudget60 == expected,
                            "The rolling 60-second total at \(wall) should contain \(expected) weighted seconds")
            }
            if wall == 100 || wall == 175 {
                try trace.sample(at: Double(wall) + 0.25, activity: activity, schedule: schedule)
            }
            try require(trace.coordinator.proposedReminderID == nil,
                        "A weak budget expression was escalated into a strong reminder at wall second \(wall)")
        }

        let first = try trace.read()
        let second = try trace.read(phase: 2)
        try require(first.features.map(\.second) == Array(0..<190) && first.features[101].breakBefore &&
                    first.features[101].observedAt - first.features[100].observedAt == 66 &&
                    second.features.map(\.second) == Array(0..<60), "A repeated tick, pause or break changed active seconds")
        let notices = first.segments.flatMap { $0.budgetNotices ?? [] }
        let nextNotices = second.segments.flatMap { $0.budgetNotices ?? [] }
        try require(notices.map(\.second) == [110, 170] && nextNotices.map(\.second) == [59],
                    "The 60-second budget failed to carry across pause, keep fractional credit or reset for the next phase")
        let byID = Dictionary(uniqueKeysWithValues: first.segments.map { ($0.id, $0) })
        var claimed: [String: Double] = [:]
        for notice in notices {
            let contributions = notice.contributions
            try require(contributions.reduce(0) { $0 + $1.seconds } == 60, "A budget expression should spend 60 weighted seconds")
            for contribution in contributions {
                guard let segment = byID[contribution.segmentID], let weight = segment.budgetWeight else {
                    throw RecordingCheckFailure(description: "A budget contribution lost its weak segment")
                }
                let covered = min(segment.endSecond, notice.second + 1) - segment.startSecond
                claimed[segment.id, default: 0] += contribution.seconds
                try require(contribution.seconds > 0 && claimed[segment.id, default: 0] <= Double(covered) * weight,
                            "The expression at \(notice.second) spent more than segment \(segment.id) had earned")
            }
        }
        let halfRateSeconds = notices.map { notice in
            notice.contributions.filter { byID[$0.segmentID]?.budgetWeight == 0.5 }.reduce(0) { $0 + $1.seconds }
        }
        try require(halfRateSeconds == [40.5, 0.5],
                    "The expression linked actual gray-site duration instead of its weighted contribution, or reused it")
    }
}

func checkDesktopAttention() throws {
    let rules = RecordingRules(strongSeconds: 30, switchThreshold: 4, strategy: .desktop)
    try checkCandidateTitlesAndMarks(rules)
    try checkPaperActivity(rules)
    try checkAttentionWindows()
    try checkPendingAndBatchedSwitches()
    try checkInterruptedAttentionDwell()
    try checkBudgetAcrossPause(rules)
}
