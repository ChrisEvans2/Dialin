import FocusCore
import FocusRecording
import FocusStorage
import Foundation

struct RecordingCheckFailure: Error, CustomStringConvertible {
    let description: String
}

func require(_ condition: @autoclosure () throws -> Bool, _ message: String,
             file: StaticString = #fileID, line: UInt = #line) throws {
    guard try condition() else {
        throw RecordingCheckFailure(description: "\(file):\(line): \(message)")
    }
}

func withTemporaryDatabase(_ body: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("focus-recording-checks-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: directory) }
    try body(directory.appendingPathComponent("checks.sqlite"))
}

let watchedApp = "org.example.Watched"
let workApp = "org.example.Work"

private final class TestDesktop {
    var appID: String? = workApp
    var time = 0.0
    var reads: [Double] = []

    func capture() -> String? {
        reads.append(time)
        return appID
    }
}

final class RecordingFixture {
    let store: RecordingStore
    let coordinator: RecordingCoordinator
    let epoch: Double
    private let desktop: TestDesktop

    init(database: URL, epoch: Double = Date().timeIntervalSince1970,
         rules: RecordingRules = .init(watchedApp: watchedApp)) throws {
        self.epoch = epoch
        let source = TestDesktop()
        desktop = source
        store = try RecordingStore(url: database)
        coordinator = RecordingCoordinator(store: store, rules: rules, foregroundApp: source.capture)
    }

    var app: String? {
        get { desktop.appID }
        set { desktop.appID = newValue }
    }

    var sourceReads: [Double] { desktop.reads }

    func schedule(id: String = "test-session", taskID: String? = "test-task", start: Double? = 0,
                  elapsed: Double = 0, phases: [FocusPhase]) -> FocusSchedule {
        FocusSchedule(running: start != nil, startedAt: start.map { epoch + $0 }, elapsed: elapsed,
                      phases: phases, monitoring: false, sessionId: id, taskId: taskID)
    }

    func tick(_ schedule: FocusSchedule, at second: Double, wallOffset: Double? = nil, vision: RecordedVision? = nil,
              classification: RecordedClassification? = nil) throws {
        desktop.time = second
        _ = try coordinator.update(schedule: schedule, at: epoch + (wallOffset ?? second), uptime: 12_345 + second,
                                   vision: vision, classification: classification)
    }

    func tick(_ schedule: FocusSchedule, seconds: ClosedRange<Int>) throws {
        for second in seconds { try tick(schedule, at: Double(second)) }
    }

    func onlyRound() throws -> RoundRecording {
        let rounds = try store.rounds()
        try require(rounds.count == 1, "Expected one focus round, found \(rounds.count)")
        return try store.recording(rounds[0].id)
    }
}

func requireLiveReplayAgreement(_ recording: RoundRecording) throws {
    let replay = RecordingReplay.run(features: recording.features, rules: recording.round.rules,
                                     coveredSeconds: recording.round.coveredSeconds)
    try require(replay == recording.segments, "Replay disagrees with the stored live segments for \(recording.round.id)")
}
