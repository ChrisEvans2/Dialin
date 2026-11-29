import FocusCore
import Foundation

func checkMonotonicDwell() throws {
    let rules = RecordingRules(watchedApp: watchedApp)
    func replay(up: (Int) -> Double, wall: (Int) -> Double) -> [RecordingSegment] {
        let ticks = (0..<45).map { second in
            FeatureTick(second: second, observedAt: wall(second), uptime: up(second), appID: watchedApp, breakBefore: false)
        }
        return RecordingReplay.run(features: ticks, rules: rules, coveredSeconds: 45)
    }

    // A wall-clock correction and ordinary sampling jitter must not change the duration threshold.
    let monotonic = { (second: Int) in 200 + 0.99 * Double(second) }
    let baseline = replay(up: monotonic, wall: { 500 + Double($0) })
    let wallClockChanged = replay(up: monotonic, wall: { ($0 < 10 ? 1_000 : -1_000) + Double($0) })
    try require(wallClockChanged == baseline, "Changing only the wall clock altered the decision")
    try require(baseline.compactMap(\.proposedAtSecond) == [31], "The threshold must use elapsed monotonic seconds")

    let missing = replay(up: { ($0 < 12 ? 0 : 50) + Double($0) }, wall: Double.init)
    try require(missing.compactMap(\.proposedAtSecond) == [42], "A monotonic sampling gap joined two unrelated dwell periods")
}

func checkLiveWallClockRollback(switchApp: Bool) throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        let phases = [FocusPhase(kind: "focus", seconds: 55), FocusPhase(kind: "break", seconds: 3),
                      FocusPhase(kind: "focus", seconds: 5)]
        let schedule = fixture.schedule(phases: phases)
        for second in 0...68 {
            let wallOffset = Double(second < 20 ? second : second - 5)
            fixture.app = switchApp && (20...22).contains(second) ? workApp : watchedApp
            try fixture.tick(schedule, at: Double(second), wallOffset: wallOffset)
            if second == 54 {
                try fixture.coordinator.recordReminder(id: "wall-adjusted-show", source: "legacy", at: fixture.epoch + wallOffset)
            }
        }

        let reads = (Array(0..<60) + Array(63..<68)).map(Double.init)
        try require(fixture.sourceReads == reads, "A wall-clock rollback skipped physical samples or moved the wall-clock break deadline")
        let rounds = try fixture.store.rounds().sorted { $0.phaseIndex < $1.phaseIndex }
        try require(rounds.map(\.phaseIndex) == [0, 2], "A backward wall adjustment changed the native phase order")
        let first = try fixture.store.recording(rounds[0].id)
        let next = try fixture.store.recording(rounds[1].id)
        try require(first.features.map(\.second) == Array(0..<60) && next.features.map(\.second) == Array(0..<5),
                    "Physical samples overwrote each other when wall seconds repeated")
        let expectedWorkSeconds = switchApp ? [20, 21, 22] : []
        let expectedProposal = switchApp ? 53 : 30
        try require(first.features.filter { $0.appID == workApp }.map(\.second) == expectedWorkSeconds, "The app observations during rollback changed")
        try require(first.segments.compactMap(\.proposedAtSecond) == [expectedProposal], "Monotonic dwell should qualify at second \(expectedProposal)")
        try require(first.reminders.map(\.second) == [54] && first.reminders.first?.at == fixture.epoch + 49,
                    "The displayed reminder lost its position in monotonic samples or its wall-clock timestamp")
        try requireLiveReplayAgreement(first)
        try requireLiveReplayAgreement(next)
    }
}

func checkAwayThroughDeadline() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        let phases = [FocusPhase(kind: "focus", seconds: 122), FocusPhase(kind: "break", seconds: 5),
                      FocusPhase(kind: "focus", seconds: 3)]
        let schedule = fixture.schedule(phases: phases)
        let seated = RecordedVision(facePresent: true, pitch: 3.25, yaw: -4.5, roll: 1)
        let absent = RecordedVision(facePresent: false)
        let classification = RecordedClassification(value: "sample-classification", effectiveAt: fixture.epoch + 53.5)

        for second in 0...72 {
            try fixture.tick(schedule, at: Double(second), vision: second < 2 ? seated : absent,
                             classification: second < 54 ? nil : classification)
        }
        let midRound = try fixture.onlyRound()
        let position = schedule.position(at: fixture.epoch + 72)
        try require(position?.index == 0 && position.map { 122 - $0.elapsed } == 50,
                    "Seventy seconds away should leave fifty seconds on the original countdown")
        try require(midRound.features.last?.second == 72 && midRound.features.last?.vision == absent,
                    "The recording stopped advancing during absence")

        for second in 73...130 {
            try fixture.tick(schedule, at: Double(second), vision: second < 129 ? absent : seated)
        }
        let rounds = try fixture.store.rounds().sorted { $0.phaseIndex < $1.phaseIndex }
        try require(rounds.map(\.coveredSeconds) == [122, 3], "Absence moved a phase deadline or paused the next focus round")
        let first = try fixture.store.recording(rounds[0].id)
        let second = try fixture.store.recording(rounds[1].id)
        try require(first.features.count == 122 && first.features[0].vision == seated && first.features[121].vision == absent,
                    "Numeric vision and no-face samples did not survive SQLite round-trip")
        try require(first.features[53].classification == nil && first.features[54].classification == classification,
                    "A classification took effect at the wrong sample or lost its original timestamp")
        try require(second.features.map(\.vision) == [absent, absent, seated], "Return from absence was lost or leaked across phases")
        try require(fixture.sourceReads.filter { $0 >= 122 && $0 < 127 }.isEmpty, "Capture continued during the break")
        try require(first.reminders.isEmpty && second.reminders.isEmpty, "Recording absence generated an unshown attention reminder")
        try requireLiveReplayAgreement(first)
        try requireLiveReplayAgreement(second)
    }
}
