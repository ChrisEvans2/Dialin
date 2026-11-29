import FocusCore
import FocusStorage
import Foundation

func checkFullNativeSchedule() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        let phases = [FocusPhase(kind: "focus", seconds: 1_500), FocusPhase(kind: "break", seconds: 300),
                      FocusPhase(kind: "focus", seconds: 1_500)]
        let schedule = fixture.schedule(phases: phases)
        for second in 0...3_300 {
            try fixture.tick(schedule, at: Double(second))
            if [0, 42, 1_500, 1_800, 3_300].contains(second) {
                try fixture.tick(schedule, at: Double(second))
                try fixture.tick(schedule, at: Double(second) + 0.25)
            }
        }

        let expectedReads = (Array(0..<1_500) + Array(1_800..<3_300)).map(Double.init)
        try require(fixture.sourceReads == expectedReads, "Expected one source read per focus second, none in the break or after the deadline")

        let reader = try RecordingStore(url: database, readOnly: true)
        let rounds = try reader.rounds().sorted { $0.phaseIndex < $1.phaseIndex }
        try require(rounds.map(\.phaseIndex) == [0, 2], "The two focus phases must have distinct archives")
        try require(Set(rounds.map(\.id)).count == 2, "Both focus phases received the same round ID")
        for round in rounds {
            try require(round.sessionID == "test-session" && round.taskID == "test-task", "Round lost its stable session or task ID")
            try require(round.coveredSeconds == 1_500, "A round's coverage included break time or crossed its own deadline")
            let recording = try reader.recording(round.id)
            try require(recording.features.map(\.second) == Array(0..<1_500), "Camera-off sampling missed or duplicated seconds")
            try require(recording.features.allSatisfy { $0.appID == workApp && $0.vision == nil && $0.classification == nil },
                        "The desktop-only recording lost the supplied app or fabricated a camera or AI result")
            try require(recording.segments.compactMap(\.proposedAtSecond).isEmpty && recording.reminders.isEmpty,
                        "A foreground app outside the rule produced a reminder")
            try requireLiveReplayAgreement(recording)
        }
    }
}

func checkManualPauseAndResume() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        fixture.app = watchedApp
        let phases = [FocusPhase(kind: "focus", seconds: 55)]
        let running = fixture.schedule(phases: phases)
        try fixture.tick(running, seconds: 0...19)
        let originalID = try fixture.onlyRound().round.id

        let paused = fixture.schedule(start: nil, elapsed: 20, phases: phases)
        try fixture.tick(paused, seconds: 20...119)
        try fixture.coordinator.recordReminder(id: "late-while-paused", source: "legacy", at: fixture.epoch + 83)
        try require(fixture.sourceReads == (0..<20).map(Double.init), "A manual pause kept reading the foreground app")

        let resumed = fixture.schedule(start: 120, elapsed: 20, phases: phases)
        try fixture.tick(resumed, seconds: 120...135)
        try fixture.tick(resumed, at: 135.4)
        try fixture.tick(resumed, at: 133)
        try fixture.tick(resumed, seconds: 136...155)

        let recording = try fixture.onlyRound()
        try require(recording.round.id == originalID, "Resuming opened a new archive for the same focus phase")
        try require(recording.features.map(\.second) == Array(0..<55), "Pause, duplicate ticks, or a late tick changed the sampled seconds")
        try require(recording.features.first { $0.second == 20 }?.breakBefore == true,
                    "The first new tick after pause needs an explicit evidence break in the recording")
        try require(recording.segments.compactMap(\.proposedAtSecond) == [50], "The 30-second dwell rule bridged the pause or fired twice")
        try require(recording.reminders.isEmpty, "A late callback during a pause or a shadow proposal became an actual display")
        try requireLiveReplayAgreement(recording)
    }
}

func checkMissingSamples() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        let running = fixture.schedule(taskID: nil, phases: [FocusPhase(kind: "focus", seconds: 128)])
        fixture.app = watchedApp
        try fixture.tick(running, seconds: 0...28)
        fixture.app = workApp
        try fixture.tick(running, at: 29)
        fixture.app = watchedApp
        try fixture.tick(running, seconds: 30...49)
        fixture.app = nil
        try fixture.tick(running, at: 50)
        fixture.app = watchedApp
        try fixture.tick(running, seconds: 51...64)
        try fixture.tick(running, seconds: 91...127)
        try fixture.tick(running, at: 128)

        let recording = try fixture.onlyRound()
        try require(recording.round.taskID == nil, "Anonymous focus acquired a task ID")
        try require(recording.features.contains { $0.second == 50 && $0.appID == nil }, "Missing desktop data must be recorded as unavailable")
        let unobserved = [50] + Array(65..<91)
        for second in unobserved {
            try require(recording.segments.contains { $0.kind == .unknown && $0.startSecond <= second && second < $0.endSecond },
                        "Unobserved second \(second) was attributed to observed activity")
        }
        try require(recording.segments.compactMap(\.proposedAtSecond) == [121], "Only the continuous dwell beginning at second 91 should qualify")
        try require(recording.reminders.isEmpty, "A candidate became a displayed reminder under the default legacy strategy")
        try requireLiveReplayAgreement(recording)
    }
}

func checkSupersededSession() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database)
        let phases = [FocusPhase(kind: "focus", seconds: 50)]
        let old = fixture.schedule(id: "old", phases: phases)
        let current = fixture.schedule(id: "current", start: 6, phases: phases)
        try fixture.tick(old, seconds: 0...5)
        try fixture.tick(current, seconds: 6...10)
        let stalePause = fixture.schedule(id: "old", start: nil, elapsed: 6, phases: phases)
        let staleEnd = fixture.schedule(id: "old", start: nil, elapsed: 50, phases: phases)
        for (offset, stale) in [old, stalePause, staleEnd].enumerated() {
            let now = Double(11 + offset)
            try fixture.tick(stale, at: now)
            try fixture.tick(current, at: now)
        }
        try fixture.coordinator.recordReminder(id: "old-camera-callback", source: "legacy", at: fixture.epoch + 4)
        try fixture.tick(current, seconds: 14...56)

        let rounds = try fixture.store.rounds()
        guard rounds.count == 2, let oldRound = rounds.first(where: { $0.sessionID == "old" }),
              let newRound = rounds.first(where: { $0.sessionID == "current" }) else {
            throw RecordingCheckFailure(description: "Superseded bridge messages changed the number or identity of rounds")
        }
        let previous = try fixture.store.recording(oldRound.id)
        let currentRecording = try fixture.store.recording(newRound.id)
        try require(previous.features.map(\.second) == Array(0..<6) && previous.round.coveredSeconds == 6 && previous.round.status == "ended",
                    "An old running, paused, or completed bridge message reopened a closed round")
        try require(currentRecording.features.map(\.second) == Array(0..<50), "An old bridge message interrupted the active round")
        try require(previous.reminders.isEmpty && currentRecording.reminders.isEmpty, "A late callback was attributed to the wrong focus round")
        try requireLiveReplayAgreement(previous)
        try requireLiveReplayAgreement(currentRecording)
    }
}
