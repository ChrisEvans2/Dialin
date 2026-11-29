import FocusCore
import FocusRecording
import FocusStorage
import Foundation
import SQLite3

private func rowCount(_ table: String, in database: URL) throws -> Int {
    var connection: OpaquePointer?
    let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(connection) }
    guard opened == SQLITE_OK else { throw RecordingCheckFailure(description: "Could not inspect the temporary SQLite file") }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let prepared = sqlite3_prepare_v2(connection, "SELECT count(*) FROM \(table)", -1, &statement, nil)
    guard prepared == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else {
        throw RecordingCheckFailure(description: "Could not count rows in \(table): \(String(cString: sqlite3_errmsg(connection)))")
    }
    return Int(sqlite3_column_int64(statement, 0))
}

func checkDisplayedRemindersAndLabels() throws {
    try withTemporaryDatabase { database in
        let rules = RecordingRules(watchedApp: watchedApp, dwellSeconds: 12, strategy: .dwell)
        let fixture = try RecordingFixture(database: database, rules: rules)
        fixture.app = watchedApp
        let running = fixture.schedule(phases: [FocusPhase(kind: "focus", seconds: 36)])
        try fixture.tick(running, seconds: 0...11)
        try require(fixture.coordinator.strategy == .dwell && fixture.coordinator.proposedReminderID == nil,
                    "The opted-in strategy offered a reminder before the threshold")
        try fixture.tick(running, at: 12)
        guard let displayID = fixture.coordinator.proposedReminderID else {
            throw RecordingCheckFailure(description: "The opted-in strategy did not offer the qualifying episode")
        }
        try fixture.tick(running, seconds: 13...18)
        try require(fixture.coordinator.proposedReminderID == displayID, "The qualifying episode changed identity on the next tick")
        for _ in 0..<2 {
            try fixture.coordinator.recordReminder(id: displayID, source: rules.version, at: fixture.epoch + 18.25)
        }
        try fixture.tick(running, seconds: 19...36)
        try fixture.coordinator.recordReminder(id: "after-end", source: "legacy", at: fixture.epoch + 37)

        let stored = try fixture.onlyRound()
        try require(stored.segments.compactMap(\.proposedAtSecond) == [12], "The recorded rule threshold was not applied to the candidate")
        try require(fixture.coordinator.proposedReminderID == nil && stored.reminders.count == 1,
                    "Actual displays should deduplicate by episode and exclude post-deadline callbacks")
        let shown = stored.reminders[0]
        try require(shown.id == displayID && shown.source == rules.version && shown.at == fixture.epoch + 18.25 && shown.second == 18,
                    "The actual display lost its ID, source or timestamp")
        guard let candidate = stored.segments.first(where: { $0.proposedAtSecond != nil }) else {
            throw RecordingCheckFailure(description: "Missing candidate segment for the sample label")
        }
        for _ in 0..<2 {
            try fixture.store.label(roundID: stored.round.id, segmentID: candidate.id, value: "focused")
        }

        let reader = try RecordingStore(url: database, readOnly: true)
        let reread = try reader.recording(stored.round.id)
        try require(reread.round.rules == rules, "The non-default rule snapshot changed on disk")
        try require(reread.labels.count == 1 && reread.reminders.count == 1, "Repeated labels or reminder callbacks changed the persisted counts")
        try requireLiveReplayAgreement(reread)
        try require(try rowCount("sessions", in: database) == 1, "Unexpected physical round count")
        try require(try rowCount("features_1hz", in: database) == 36, "Unexpected physical feature count")
        try require(try rowCount("segments", in: database) == reread.segments.count, "The live segment rows were duplicated or lost")
        try require(try rowCount("labels", in: database) == 1, "A repeated label left multiple rows on disk")
    }
}

func checkReminderRetryAfterWriteLock() throws {
    try withTemporaryDatabase { database in
        let rules = RecordingRules(watchedApp: watchedApp, dwellSeconds: 2, strategy: .dwell)
        let fixture = try RecordingFixture(database: database, rules: rules)
        let phases = [FocusPhase(kind: "focus", seconds: 5), FocusPhase(kind: "break", seconds: 1),
                      FocusPhase(kind: "focus", seconds: 4)]
        let schedule = fixture.schedule(phases: phases)
        fixture.app = watchedApp
        try fixture.tick(schedule, seconds: 0...3)
        let originalRoundID = try fixture.onlyRound().round.id
        guard let displayID = fixture.coordinator.proposedReminderID else {
            throw RecordingCheckFailure(description: "Expected an eligible reminder before taking the write lock")
        }
        let shownAt = fixture.epoch + 3.25
        do {
            var connection: OpaquePointer?
            let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READWRITE, nil)
            defer { sqlite3_close(connection) }
            try require(opened == SQLITE_OK && sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK,
                        "The second SQLite connection could not obtain the write lock")
            defer { sqlite3_exec(connection, "ROLLBACK", nil, nil, nil) }
            var rejected = 0
            for attempt in [shownAt, shownAt + 0.5] {
                do { try fixture.coordinator.recordReminder(id: displayID, source: rules.version, at: attempt) }
                catch is RecordingError { rejected += 1 }
            }
            try require(rejected == 2, "Recording an actual display should report the unavailable writer while locked")
            try require(try rowCount("reminders", in: database) == 0, "An uncommitted display became visible to SQLite readers")
        }

        fixture.app = workApp
        try fixture.tick(schedule, seconds: 6...10)
        let reader = try RecordingStore(url: database, readOnly: true)
        let original = try reader.recording(originalRoundID)
        guard original.reminders.count == 1, let shown = original.reminders.first,
              let next = try reader.rounds().first(where: { $0.phaseIndex == 2 }) else {
            throw RecordingCheckFailure(description: "Switching rounds did not commit exactly one pending display to its original archive")
        }
        try require(shown.id == displayID && shown.source == rules.version && shown.at == shownAt && shown.second == 3,
                    "Retry replaced the original display's ID, source, timestamp, or second")
        let later = try reader.recording(next.id)
        try require(later.features.count == 4 && later.reminders.isEmpty, "A pending display was misattributed to the new round")
    }
}

func checkInterruptedRecording() throws {
    try withTemporaryDatabase { database in
        let epoch = Date().timeIntervalSince1970 - 100
        let phases = [FocusPhase(kind: "focus", seconds: 90)]
        let originalRules = RecordingRules(watchedApp: watchedApp)
        let roundID: String
        do {
            let first = try RecordingFixture(database: database, epoch: epoch, rules: originalRules)
            first.app = watchedApp
            try first.tick(first.schedule(phases: phases), seconds: 0...19)
            roundID = try first.onlyRound().round.id
            // Simulate losing the writer before its pause or end-of-phase notification.
        }
        let changedDefaults = RecordingRules(watchedApp: workApp, dwellSeconds: 4, strategy: .dwell)
        let reopened = try RecordingFixture(database: database, epoch: epoch, rules: changedDefaults)
        reopened.app = watchedApp
        let resumed = reopened.schedule(phases: phases)
        try reopened.tick(resumed, at: 55)
        try require(reopened.coordinator.strategy == .legacy, "A configuration change replaced the current round's reminder strategy")
        try reopened.tick(resumed, seconds: 56...90)
        let recording = try reopened.onlyRound()
        try require(recording.round.id == roundID && recording.round.rules == originalRules,
                    "Recovery must continue the existing round with its original rule snapshot")
        for second in 20..<55 {
            try require(recording.segments.contains { $0.kind == .unknown && $0.startSecond <= second && second < $0.endSecond },
                        "The crash gap credited unobserved second \(second)")
        }
        try require(recording.segments.compactMap(\.proposedAtSecond) == [85], "Recovery reused pre-interruption dwell evidence")
        try requireLiveReplayAgreement(recording)
        let next = reopened.schedule(id: "next-session", start: 91, phases: phases)
        try reopened.tick(next, at: 91)
        try require(reopened.coordinator.strategy == .dwell, "The next round did not use the newly selected strategy")
    }
}

func checkCrashAcrossPhase() throws {
    let phases = [FocusPhase(kind: "focus", seconds: 30), FocusPhase(kind: "break", seconds: 5),
                  FocusPhase(kind: "focus", seconds: 20)]
    // The first restored bridge message can arrive during the break, the next focus, or after completion.
    for restoredAt in [31, 40, 55] {
        try withTemporaryDatabase { database in
            let epoch = Date().timeIntervalSince1970 - 60
            let firstID: String
            do {
                let interrupted = try RecordingFixture(database: database, epoch: epoch)
                try interrupted.tick(interrupted.schedule(phases: phases), seconds: 0...7)
                firstID = try interrupted.onlyRound().round.id
            }
            let recovered = try RecordingFixture(database: database, epoch: epoch)
            let restored = restoredAt == 55 ? recovered.schedule(start: nil, elapsed: 55, phases: phases)
                                            : recovered.schedule(phases: phases)
            try recovered.tick(restored, at: Double(restoredAt))
            let earlier = try recovered.store.recording(firstID)
            try require(earlier.round.status == "ended" && earlier.round.coveredSeconds == 30,
                        "Restoring at \(restoredAt) lost the known deadline of the interrupted focus phase")
            try require(earlier.features.map(\.second) == Array(0..<8), "Recovery fabricated observations during the outage")
            try require(earlier.segments.contains { $0.kind == .unknown && $0.startSecond == 8 && $0.endSecond == 30 },
                        "Restoring at \(restoredAt) did not archive the interrupted round's unknown tail")
            try requireLiveReplayAgreement(earlier)
            if restoredAt == 40 {
                guard let next = try recovered.store.rounds().first(where: { $0.phaseIndex == 2 }) else {
                    throw RecordingCheckFailure(description: "The current focus phase failed to resume after recovery")
                }
                let later = try recovered.store.recording(next.id)
                try require(later.features.map(\.second) == [5] && later.segments.contains { $0.kind == .unknown && $0.startSecond == 0 && $0.endSecond == 5 },
                            "The next focus phase lost its own leading unknown interval")
                try requireLiveReplayAgreement(later)
            }
        }
    }
}

func checkRetention() throws {
    try withTemporaryDatabase { database in
        let now = Date().timeIntervalSince1970
        let day = 86_400
        let recentID: String
        do {
            let seed = try RecordingFixture(database: database, epoch: now - Double(31 * day))
            seed.app = watchedApp
            func archive(id: String, start: Int) throws -> String {
                let running = seed.schedule(id: id, start: Double(start), phases: [FocusPhase(kind: "focus", seconds: 32)])
                try seed.tick(running, seconds: start...(start + 30))
                try seed.coordinator.recordReminder(id: "display-\(id)", source: "legacy", at: seed.epoch + Double(start + 30))
                try seed.tick(running, seconds: (start + 31)...(start + 32))
                guard let round = try seed.store.rounds().first(where: { $0.sessionID == id }),
                      let segment = try seed.store.recording(round.id).segments.first(where: { $0.proposedAtSecond != nil }) else {
                    throw RecordingCheckFailure(description: "Could not seed the historical sample \(id)")
                }
                try seed.store.label(roundID: round.id, segmentID: segment.id, value: "distracted")
                return round.id
            }
            _ = try archive(id: "expired", start: 0)
            recentID = try archive(id: "recent", start: 2 * day)
        }

        let current = try RecordingFixture(database: database, epoch: now)
        let running = current.schedule(id: "today", phases: [FocusPhase(kind: "focus", seconds: 2)])
        try current.tick(running, seconds: 0...2)
        let recent = try current.store.recording(recentID)
        try require(recent.features.count == 32 && recent.labels.count == 1 && recent.reminders.count == 1,
                    "The default retention period discarded detail from 29 days ago")
        try require(try rowCount("features_1hz", in: database) == 34, "Normal recording did not clean 31-day-old feature rows")
        try require(try rowCount("labels", in: database) == 1, "An expired sample label remained on disk")
        try require(try rowCount("reminders", in: database) == 1, "An expired displayed reminder remained on disk")
        let cutoff = now - Double(30 * day)
        try current.store.prune(before: cutoff)
        try current.store.prune(before: cutoff)
        try require(try rowCount("features_1hz", in: database) == 34, "Repeating retention cleanup changed current samples")
        try requireLiveReplayAgreement(recent)
    }
}
