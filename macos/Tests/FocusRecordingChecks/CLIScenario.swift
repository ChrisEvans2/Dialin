import FocusCore
import FocusRecording
import FocusStorage
import Foundation
import SQLite3

private struct CLIReport: Decodable {
    let roundID: String
    let rules: RecordingRules
    let coveredSeconds, sampleCount, budgetSeconds: Int
    let matchesLive: Bool?
    let segments: [RecordingSegment]
    let shownReminders: [ShownReminder]
    let labels: [SegmentLabel]
    let features: [FeatureTick]?
    let sceneChanges: [SceneChange]?
}

private func invokeReplay(_ arguments: [String], database: URL, expectingSuccess: Bool = true) throws -> Data {
    let process = Process()
    let binDirectory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    process.executableURL = binDirectory.appendingPathComponent("FocusReplay")
    process.arguments = ["--db", database.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try require((process.terminationStatus == 0) == expectingSuccess,
                "Unexpected CLI exit \(process.terminationStatus) for \(arguments): \(String(decoding: data, as: UTF8.self))")
    return data
}

func checkReplayCLI() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        fixture.app = watchedApp
        let schedule = fixture.schedule(phases: [FocusPhase(kind: "focus", seconds: 35)])
        try fixture.tick(schedule, seconds: 0...32)
        try fixture.coordinator.recordReminder(id: "legacy-show", source: "legacy", at: fixture.epoch + 32)
        fixture.app = workApp
        try fixture.tick(schedule, seconds: 33...35)

        let recording = try fixture.onlyRound()
        let id = recording.round.id
        let decoder = JSONDecoder()
        let list = try decoder.decode([RecordedRound].self, from: invokeReplay(["list"], database: database))
        try require(list == [recording.round], "CLI list lost the native round, status, or rule snapshot")
        guard let segment = recording.segments.first(where: { $0.proposedAtSecond != nil }) else {
            throw RecordingCheckFailure(description: "Expected a sample segment to label from the CLI")
        }
        for _ in 0..<2 {
            _ = try invokeReplay(["label", id, segment.id, "focused"], database: database)
        }
        _ = try invokeReplay(["label", id, "missing-segment", "focused"], database: database, expectingSuccess: false)
        _ = try invokeReplay(["label", id, segment.id, "invalid-value"], database: database, expectingSuccess: false)
        _ = try invokeReplay(["replay", id, "--rule", "unavailable-rule"], database: database, expectingSuccess: false)

        let saved = try fixture.onlyRound()
        try require(saved.labels.count == 1 && saved.labels[0].segmentID == segment.id && saved.labels[0].value == "focused",
                    "Manual CLI labels did not persist against the selected segment")
        let report = try decoder.decode(CLIReport.self, from: invokeReplay(["replay", id, "--rule", saved.round.rules.version, "--features"], database: database))
        try require(report.roundID == id && report.rules == saved.round.rules && report.matchesLive == true,
                    "CLI replay did not match the stored rule version")
        try require(report.sampleCount == 35 && report.coveredSeconds == 35 && report.budgetSeconds == 0,
                    "CLI sample count, phase coverage, or phase-0 budget differs from the fixture")
        try require(report.segments == saved.segments && report.features == saved.features && report.labels == saved.labels,
                    "CLI replay lost segment bounds, reasons, features, or sample labels")
        try require(report.segments.compactMap(\.proposedAtSecond) == [30] && report.shownReminders == saved.reminders &&
                    report.shownReminders.map(\.second) == [32], "The CLI mixed up the proposed and actually displayed times")

        let alternate = try decoder.decode(CLIReport.self, from: invokeReplay(["replay", id, "--app", watchedApp, "--seconds", "3"], database: database))
        try require(alternate.segments.compactMap(\.proposedAtSecond) == [3] && alternate.features == nil &&
                    alternate.sceneChanges == nil && alternate.matchesLive == nil,
                    "CLI overrides did not perform an independent replay or unexpectedly exported features")
        try require(try fixture.onlyRound().segments == saved.segments, "An offline rule comparison changed the live archive")
    }
}

func checkDesktopReplayCLI() throws {
    try withTemporaryDatabase { database in
        let store = try RecordingStore(url: database)
        let rules = RecordingRules(strongSeconds: 20, switchThreshold: 3)
        let coordinator = RecordingCoordinator(store: store, rules: rules) { _ in
            var desktop = DesktopFeatures()
            desktop.domain = "reddit.com"
            desktop.domainStatus = .available
            return ("com.apple.Safari", desktop)
        }
        let schedule = FocusSchedule(running: true, startedAt: 0, elapsed: 0, phases: [.init(kind: "focus", seconds: 121)],
                                     monitoring: false, sessionId: "budget-cli")
        for second in 0...121 { try coordinator.update(schedule: schedule, at: Double(second), uptime: Double(second)) }
        let report = try invokeReplay(["replay", "budget-cli#0", "--features"], database: database)
        let json = try JSONSerialization.jsonObject(with: report) as? [String: Any]
        let features = json?["features"] as? [[String: Any]]
        let segment = (json?["segments"] as? [[String: Any]])?.first
        let notice = (segment?["budgetNotices"] as? [[String: Any]])?.first
        let contributions = notice?["contributions"] as? [[String: Any]]
        try require(json?["matchesLive"] as? Bool == true && json?["budgetSeconds"] as? Double == 60.5 &&
                    (features?.last?["windows"] as? [String: Any])?["weakBudget60"] as? Double == 30 &&
                    notice?["id"] as? String == "budget-119" && contributions?.first?["segmentID"] as? String == "s0" &&
                    contributions?.first?["seconds"] as? Double == 60, "CLI lost fractional credits, rolling windows or contributing segments")
    }
}

func requireCLIProfileHistory(_ recording: RoundRecording, database: URL) throws {
    let raw = try invokeReplay(["replay", recording.round.id, "--features"], database: database)
    let report = try JSONDecoder().decode(CLIReport.self, from: raw)
    try require(report.roundID == recording.round.id && report.sceneChanges == recording.sceneChanges &&
                report.features == recording.features && report.segments == recording.segments && report.matchesLive == true,
                "The standalone replay lost a between-sample profile change, rewrote a sample or selected another round")
}

func requireRAGReplay(_ recording: RoundRecording, database: URL) throws {
    try requireCLIProfileHistory(recording, database: database)
    let oldRule = try invokeReplay(["replay", recording.round.id, "--rule", "app-dwell-v1"], database: database)
    let alternate = try JSONDecoder().decode(CLIReport.self, from: oldRule)
    try require(alternate.rules.version == "app-dwell-v1" && alternate.segments.compactMap(\.proposedAtSecond) == [2, 15] &&
                alternate.matchesLive == nil, "An explicit old-rule comparison incorrectly used the candidate exemptions")
}

func checkLegacySceneReplayCLI() throws {
    try withTemporaryDatabase { database in
        let browser = "com.apple.Safari"
        let fixture = try RecordingFixture(database: database)
        let running = fixture.schedule(phases: [FocusPhase(kind: "focus", seconds: 3)])
        fixture.app = browser
        try fixture.tick(running, seconds: 0...3)
        let id = try fixture.onlyRound().round.id

        // These literals are how the single-mode release stored each step. Decoding and
        // re-encoding with today's schema to construct the fixture would hide data loss.
        let reading = #"{"theme":"阅读讲义","mode":"reading","screen":"screen","allowedApps":["com.apple.Safari"],"allowedDomains":["example.test"],"inputRhythm":"quiet","allowsLookingDown":false,"allowsFixedGaze":true,"confidence":0.8}"#
        let video = #"{"theme":"复习录像","mode":"video","screen":"screen","allowedApps":["com.apple.Safari"],"allowedDomains":["youtube.com"],"inputRhythm":"quiet","allowsLookingDown":false,"allowsFixedGaze":true,"confidence":0.9}"#
        let sql = """
            DROP TABLE round_scene_changes;
            DROP TABLE scene_preferences;
            PRAGMA user_version=2;
            UPDATE sessions SET rules='{"version":"app-dwell-v1","scene":"global","watchedApp":"com.apple.Safari","dwellSeconds":1,"strategy":"dwell"}';
            UPDATE features_1hz SET feature=json_set(feature,
              '$.sceneProfile',json(CASE WHEN second=0 THEN '\(reading)' ELSE '\(video)' END),
              '$.subtaskId',CASE WHEN second=0 THEN 'old-reading-step' ELSE 'old-video-step' END);
            DELETE FROM segments;
            INSERT INTO segments VALUES('\(id)','s0',0,
              '{"id":"s0","startSecond":0,"endSecond":3,"kind":"app","appID":"com.apple.Safari","reason":"watched-app","proposedAtSecond":1}');
            """
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK, sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw RecordingCheckFailure(description: "Legacy replay fixture failed: \(String(cString: sqlite3_errmsg(connection)))")
        }

        let reader = try RecordingStore(url: database, readOnly: true)
        let saved = try reader.recording(id)
        try require(saved.sceneChanges.isEmpty && saved.features.count == 3 && saved.features.allSatisfy { $0.sceneProfile == nil },
                    "An old single-mode snapshot was silently turned into current model candidates")
        let raw = try invokeReplay(["replay", id, "--features"], database: database)
        let report = try JSONDecoder().decode(CLIReport.self, from: raw)
        try require(report.matchesLive == true && report.rules.version == "app-dwell-v1" && report.sceneChanges?.isEmpty == true &&
                    report.segments.compactMap(\.proposedAtSecond) == [1], "A historical dwell decision changed under the new profile rules")
        guard let result = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let ticks = result["features"] as? [[String: Any]] else {
            throw RecordingCheckFailure(description: "Legacy CLI output lost its feature timeline")
        }
        let profiles: [NSDictionary] = try [reading, video, video].map {
            guard let profile = try JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary else {
                throw RecordingCheckFailure(description: "The original profile fixture is malformed")
            }
            return profile
        }
        try require(ticks.compactMap { $0["sceneProfile"] as? NSDictionary } == profiles &&
                    ticks.compactMap { $0["subtaskId"] as? String } == ["old-reading-step", "old-video-step", "old-video-step"],
                    "Standalone replay did not preserve the original single-mode profiles and generated step IDs")
    }
}
