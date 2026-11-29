import FocusCore
import FocusStorage
import Foundation

private let historyCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
    return calendar
}()
private let midnight = historyCalendar.date(from: DateComponents(year: 2026, month: 11, day: 22))!.timeIntervalSince1970
private let start = midnight - 10

@discardableResult
private func requireHistorySplit(_ store: RecordingStore, firstSeconds: Int, total: Int,
                                 nextStart: Double = midnight) throws -> String {
    let slices = try store.historyRounds(calendar: historyCalendar).sorted { $0.startedAt < $1.startedAt }
    try require(slices.map(\.startedAt) == [start * 1000, nextStart * 1000],
                "History should have two days beginning at their first active seconds")
    try require(slices.map(\.seconds) == [firstSeconds, total - firstSeconds] &&
                slices.map(\.ranges) == [[[0, firstSeconds]], [[firstSeconds, total]]],
                "Each active second must occur exactly once on its local day")
    try require(Set(slices.map(\.id)).count == 1 &&
                slices.allSatisfy { $0.sessionID == "test-session" && $0.taskID == "test-task" && $0.phaseIndex == 0 },
                "Day slices must keep their original round, session and task")
    return slices[0].id
}

func checkHistoryMidnightAndTimeline() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database, epoch: start)
        let running = fixture.schedule(phases: [.init(kind: "focus", seconds: 16)])
        let xcode = "com.apple.dt.Xcode", safari = "com.apple.Safari"
        fixture.app = xcode
        try fixture.tick(running, seconds: 0...7)
        try fixture.coordinator.recordReminder(id: "before", source: "legacy", at: start + 7.25)
        fixture.app = safari
        try fixture.tick(running, seconds: 8...12)
        try fixture.coordinator.recordReminder(id: "after", source: "legacy", at: start + 12.5)
        try fixture.tick(running, seconds: 13...16)

        let reader = try RecordingStore(url: database, readOnly: true)
        let id = try requireHistorySplit(reader, firstSeconds: 10, total: 16)
        var utc = historyCalendar
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        try require(try reader.historyRounds(calendar: utc).map(\.seconds) == [16], "This round falls on one UTC day")

        let timeline = try reader.historyTimeline(id)
        try require(timeline.segments.map(\.appID) == [xcode, safari] && timeline.segments.map(\.startSecond) == [0, 8] &&
                    timeline.segments.map(\.endSecond) == [8, 16], "History lost the app change or its exact time")
        try require(timeline.reminders.map(\.id) == ["before", "after"] && timeline.reminders.map(\.second) == [7, 12] &&
                    timeline.reminders.map(\.at) == [start + 7.25, start + 12.5] &&
                    timeline.reminders.map(\.source) == ["legacy", "legacy"], "History changed the actual reminder displays")
    }
}

func checkHistoryAcrossPause() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database, epoch: start)
        let phases = [FocusPhase(kind: "focus", seconds: 16)]
        try fixture.tick(fixture.schedule(phases: phases), seconds: 0...5)
        try fixture.tick(fixture.schedule(start: nil, elapsed: 6, phases: phases), at: 6)

        let resume = 86_420 // One entire intervening calendar day was paused.
        let resumed = fixture.schedule(start: Double(resume), elapsed: 6, phases: phases)
        try fixture.tick(resumed, at: Double(resume))
        try fixture.tick(resumed, seconds: resume...(resume + 10))

        let reader = try RecordingStore(url: database, readOnly: true)
        try requireHistorySplit(reader, firstSeconds: 6, total: 16, nextStart: start + Double(resume))
    }
}

func checkHistoryAfterMidnightRecovery() throws {
    try withTemporaryDatabase { database in
        let phases = [FocusPhase(kind: "focus", seconds: 60)]
        do {
            let original = try RecordingFixture(database: database, epoch: start)
            try original.tick(original.schedule(phases: phases), seconds: 0...4)
        }
        let restored = try RecordingFixture(database: database, epoch: start)
        try restored.tick(restored.schedule(start: nil, elapsed: 60, phases: phases), at: 70)

        let reader = try RecordingStore(url: database, readOnly: true)
        let id = try requireHistorySplit(reader, firstSeconds: 10, total: 60)
        let timeline = try reader.historyTimeline(id)
        try require(timeline.segments.map(\.kind) == [.app, .unknown] && timeline.segments.map(\.startSecond) == [0, 5] &&
                    timeline.segments.map(\.endSecond) == [5, 60], "History credited the unobserved crash interval to an app")
    }
}

func checkHistoryMidnightRollback() throws {
    try withTemporaryDatabase { database in
        let fixture = try RecordingFixture(database: database, epoch: midnight + 2)
        let running = fixture.schedule(phases: [.init(kind: "focus", seconds: 14)])
        for second in 0...22 {
            let wall = second < 4 ? second : second - 8
            try fixture.tick(running, at: Double(second), wallOffset: Double(wall))
        }
        let recorded = try fixture.onlyRound()
        try require(recorded.features.filter { $0.observedAt < midnight }.map(\.second) == [4, 5] &&
                    recorded.round.coveredSeconds == 22, "The rollback should put exactly two stored samples before midnight")

        let reader = try RecordingStore(url: database, readOnly: true)
        let slices = try reader.historyRounds(calendar: historyCalendar).sorted { $0.startedAt < $1.startedAt }
        try require(slices.map(\.startedAt) == [(midnight - 2) * 1000, midnight * 1000] && slices.map(\.seconds) == [2, 20],
                    "History assigned the samples on the far side of the clock rollback to the wrong day")
        try require(slices.map(\.ranges) == [[[4, 6]], [[0, 4], [6, 22]]],
                    "Returning to the same calendar day must preserve its two disjoint active ranges")
    }
}
