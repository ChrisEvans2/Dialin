import FocusCore
import FocusStorage
import Foundation

private struct CLIReport: Decodable {
    let roundID: String
    let rules: RecordingRules
    let coveredSeconds, sampleCount, budgetSeconds: Int
    let matchesLive: Bool?
    let segments: [RecordingSegment]
    let shownReminders: [ShownReminder]
    let labels: [SegmentLabel]
    let features: [FeatureTick]?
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
        let report = try decoder.decode(CLIReport.self, from: invokeReplay(["replay", id, "--rule", RecordingRules.currentVersion, "--features"], database: database))
        try require(report.roundID == id && report.rules == saved.round.rules && report.matchesLive == true,
                    "CLI replay did not match the stored rule version")
        try require(report.sampleCount == 35 && report.coveredSeconds == 35 && report.budgetSeconds == 0,
                    "CLI sample count, phase coverage, or phase-0 budget differs from the fixture")
        try require(report.segments == saved.segments && report.features == saved.features && report.labels == saved.labels,
                    "CLI replay lost segment bounds, reasons, features, or sample labels")
        try require(report.segments.compactMap(\.proposedAtSecond) == [30] && report.shownReminders == saved.reminders &&
                    report.shownReminders.map(\.second) == [32], "The CLI mixed up the proposed and actually displayed times")

        let alternate = try decoder.decode(CLIReport.self, from: invokeReplay(["replay", id, "--app", watchedApp, "--seconds", "3"], database: database))
        try require(alternate.segments.compactMap(\.proposedAtSecond) == [3] && alternate.features == nil && alternate.matchesLive == nil,
                    "CLI overrides did not perform an independent replay or unexpectedly exported features")
        try require(try fixture.onlyRound().segments == saved.segments, "An offline rule comparison changed the live archive")
    }
}
