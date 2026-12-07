import Foundation

private var scenarios = 0
private var failures = 0

func check(_ name: String, _ body: () throws -> Void) {
    scenarios += 1
    do {
        try body()
        print("PASS \(name)")
    } catch {
        failures += 1
        fputs("FAIL \(name): \(error)\n", stderr)
    }
}

check("55-minute native schedule archives two 25-minute rounds with camera off", checkFullNativeSchedule)
check("manual pause stops sampling and resets continuous dwell on resume", checkManualPauseAndResume)
check("missing or unavailable samples split dwell and create unknown intervals", checkMissingSamples)
check("old bridge messages and late callbacks leave the current round intact", checkSupersededSession)
check("handwritten subtask IDs, task-level profiles and desktop sources survive pause and breaks", checkDesktopAndSceneRecording)
check("parallel RAG activities stay quiet and dwell starts at the second the video candidate is removed", checkRAGRecording)
check("desktop attention windows, title decisions, budget and replay agree across pauses and phases", checkDesktopAttention)
check("strong reminder feedback is bound to one segment and recap preserves raw duration and weighted credit", checkRecapFeedback)
check("monotonic duration drives the threshold across wall-clock corrections", checkMonotonicDwell)
check("a wall-clock rollback keeps every physical sample and the native deadline") {
    try checkLiveWallClockRollback(switchApp: false)
    try checkLiveWallClockRollback(switchApp: true)
}
check("absence spans the native deadline and numeric vision survives replay", checkAwayThroughDeadline)
check("SQLite persists actual displays, rule snapshots and idempotent manual labels", checkDisplayedRemindersAndLabels)
check("pending display keeps its original round and timestamp after a SQLite write lock", checkReminderRetryAfterWriteLock)
check("reopening after interruption preserves rules and marks the unattended gap", checkInterruptedRecording)
check("restart across a phase boundary fills the interrupted round's unknown tail", checkCrashAcrossPhase)
check("history splits at local midnight and reads app changes and shown reminders", checkHistoryMidnightAndTimeline)
check("history assigns each active second once across a multi-day pause", checkHistoryAcrossPause)
check("history splits the interrupted round's unknown tail at midnight", checkHistoryAfterMidnightRecovery)
check("history keeps both local days when the clock rolls back across midnight", checkHistoryMidnightRollback)
check("30-day retention deletes expired detail and preserves recent recordings", checkRetention)
if CommandLine.arguments.contains("--check-cli") {
    check("replaying an old single-mode round preserves its exact profiles, step IDs and dwell results", checkLegacySceneReplayCLI)
    check("offline CLI lists, replays, compares and labels the native SQLite round", checkReplayCLI)
    check("desktop replay exports live weighted credit, windows and contributing segment IDs", checkDesktopReplayCLI)
}
print("\(scenarios) recording scenarios, \(failures) failures")
exit(failures == 0 ? 0 : 1)
