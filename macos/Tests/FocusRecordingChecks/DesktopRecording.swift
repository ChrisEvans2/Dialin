import FocusCore
import FocusRecording
import FocusStorage
import Foundation

func checkDesktopAndSceneRecording() throws {
    try withTemporaryDatabase { database in
        let epoch = Date().timeIntervalSince1970
        let store = try RecordingStore(url: database)
        var desktop = DesktopFeatures(appSwitches: 2)
        desktop.inputStatus = .denied
        desktop.titleStatus = .denied
        desktop.domainStatus = .available
        desktop.domain = "lessons.example.test"
        let firstDesktop = desktop
        var readTimes: [Double] = []
        let recorder = RecordingCoordinator(store: store, rules: RecordingRules()) { uptime in
            readTimes.append(uptime - 100)
            return ("com.apple.Safari", desktop)
        }
        let paper = SceneProfile.local(title: "纸笔推导方程")
        let reading = SceneProfile(theme: paper.theme, confidence: 1, scenarios: [.preset(.reading)])
        let chosen = SceneProfile(theme: paper.theme, confidence: 1, scenarios: [.preset(.writing)])
        let phases = [FocusPhase(kind: "focus", seconds: 4), FocusPhase(kind: "break", seconds: 2),
                      FocusPhase(kind: "focus", seconds: 3)]
        func schedule(step: String, profile: SceneProfile, start: Double? = 0, elapsed: Double = 0) -> FocusSchedule {
            FocusSchedule(running: start != nil, startedAt: start.map { epoch + $0 }, elapsed: elapsed,
                          phases: phases, monitoring: false, sessionId: "scene-session", taskId: "task",
                          subtaskId: step, sceneProfile: profile)
        }
        func tick(_ schedule: FocusSchedule, at second: Double) throws {
            try recorder.update(schedule: schedule, at: epoch + second, uptime: 100 + second)
        }

        let first = schedule(step: "handwritten-1", profile: paper)
        let second = schedule(step: "handwritten-2", profile: paper)
        let intermediate = schedule(step: "handwritten-2", profile: reading)
        let corrected = schedule(step: "handwritten-2", profile: chosen)
        try tick(first, at: 0)
        try tick(second, at: 1)
        try tick(second, at: 1.25)   // A web sync between 1 Hz samples must not duplicate the second.
        desktop = DesktopFeatures()
        desktop.domainStatus = .denied
        desktop.inputStatus = .available
        desktop.input = InputActivity()
        try tick(second, at: 2)
        try tick(intermediate, at: 2.125)
        try tick(intermediate, at: 2.25)
        try tick(corrected, at: 2.25)
        try tick(corrected, at: 2.5)
        let paused = schedule(step: "handwritten-2", profile: chosen, start: nil, elapsed: 3)
        try tick(paused, at: 3)
        try tick(paused, at: 4)
        let resumed = schedule(step: "handwritten-2", profile: chosen, start: 6, elapsed: 3)
        for time in 6...12 { try tick(resumed, at: Double(time)) }
        try require(readTimes == [0, 1, 2, 6, 9, 10, 11],
                    "Desktop sampling crossed a paused/rest interval or sampled a repeated bridge tick")

        let reader = try RecordingStore(url: database, readOnly: true)
        let a = try reader.recording("scene-session#0")
        let changes = a.sceneChanges
        try require(changes.map(\.sequence) == [0, 1, 2] && changes.map(\.second) == [0, 2, 2] &&
                    changes.map(\.effectiveAt) == [epoch, epoch + 2.125, epoch + 2.25] &&
                    changes.map(\.profile) == [paper, reading, chosen] && changes.allSatisfy { $0.taskID == "task" },
                    "The first round lost, reordered or duplicated a correction between two desktop samples")
        try require(a.features.map(\.second) == [0, 1, 2, 3],
                    "A same-second correction created a new 1 Hz sample or replaced an existing sample")
        try require(a.features.map(\.subtaskId) == ["handwritten-1", "handwritten-2", "handwritten-2", "handwritten-2"] &&
                    a.features.map(\.sceneProfile) == [paper, paper, paper, chosen],
                    "Completing a handwritten subtask changed the task profile, or a manual change rewrote an earlier sample")
        try require(a.features.map(\.desktop) == [firstDesktop, firstDesktop, desktop, desktop] &&
                    a.features.last?.breakBefore == true, "Source degradation, recovery or pause evidence was lost")
        try requireLiveReplayAgreement(a)
        let b = try reader.recording("scene-session#2")
        try require(b.features.count == 3 && b.features.allSatisfy { $0.subtaskId == "handwritten-2" && $0.sceneProfile == chosen },
                    "Resuming the focus plan lost the manual profile or handwritten subtask identity")
        try require(b.sceneChanges.map(\.sequence) == [0] && b.sceneChanges.map(\.second) == [0] &&
                    b.sceneChanges.first?.profile == chosen && b.sceneChanges.first?.effectiveAt == epoch + 9,
                    "The next focus round inherited earlier events or lost its initial profile")
        if CommandLine.arguments.contains("--check-cli") {
            try requireCLIProfileHistory(a, database: database)
        }

        let anonymous = FocusSchedule(running: true, startedAt: epoch + 13, elapsed: 0,
                                      phases: [FocusPhase(kind: "focus", seconds: 1)], monitoring: false, sessionId: "anonymous")
        try tick(anonymous, at: 13)
        let unassigned = try reader.recording("anonymous#0")
        try require(unassigned.round.taskID == nil && unassigned.features.count == 1 &&
                    unassigned.features[0].sceneProfile == nil && unassigned.features[0].subtaskId == nil,
                    "An anonymous session inherited the previous task's profile")
    }
}

func checkRAGRecording() throws {
    try withTemporaryDatabase { database in
        let store = try RecordingStore(url: database)
        let browser = "com.apple.Safari", editor = "org.example.RAGEditor"
        let video = SceneCandidate(name: "看课程视频", focusSurface: .screen, allowedApps: ["Safari"], allowedSites: ["youtube.com"],
                                   inputCadence: .low, headDownOK: false, staringOK: true)
        let docs = SceneCandidate(name: "阅读技术文档", focusSurface: .screen, allowedApps: ["Safari"], allowedSites: ["docs.langchain.com"],
                                  inputCadence: .low, headDownOK: false, staringOK: true)
        let code = SceneCandidate(name: "动手写代码", focusSurface: .screen, allowedApps: ["RAG Studio"], allowedSites: ["github.com"],
                                  inputCadence: .high, headDownOK: false, staringOK: false)
        let original = SceneProfile(theme: "学习 RAG", confidence: 0.9, scenarios: [video, docs, code])
        let corrected = SceneProfile(theme: original.theme, confidence: 1, scenarios: [docs, code])
        let epoch = Date().timeIntervalSince1970
        let phases = [FocusPhase(kind: "focus", seconds: 26)]
        var appID = browser
        var desktop = DesktopFeatures()
        let rules = RecordingRules(watchedApp: browser, dwellSeconds: 2, strategy: .dwell)
        let recorder = RecordingCoordinator(store: store, rules: rules) { _ in (appID, desktop) }
        func tick(_ second: Int, app: String, domain: String?, profile: SceneProfile) throws {
            appID = app
            desktop.appName = app == editor ? "RAG Studio" : "Safari"
            desktop.domainStatus = domain == nil ? .unavailable : .available
            desktop.domain = domain
            desktop.domainSampleUptime = domain.map { _ in 100 + Double(second) }
            let schedule = FocusSchedule(running: true, startedAt: epoch, elapsed: 0, phases: phases,
                                         monitoring: false, sessionId: "rag", taskId: "one-task", sceneProfile: profile)
            try recorder.update(schedule: schedule, at: epoch + Double(second), uptime: 100 + Double(second))
        }

        for t in 0...4 { try tick(t, app: browser, domain: "www.youtube.com", profile: original) }
        for t in 5...8 { try tick(t, app: browser, domain: "docs.langchain.com", profile: original) }
        for t in 9...12 { try tick(t, app: editor, domain: nil, profile: original) }
        for t in 13...16 { try tick(t, app: browser, domain: "www.youtube.com", profile: original) }
        try require(recorder.proposedReminderID == nil, "Switching among allowed scenes offered a live reminder")
        for t in 17...18 {
            try tick(t, app: browser, domain: "www.youtube.com", profile: corrected)
            try require(recorder.proposedReminderID == nil, "Allowed video time was charged to the removed candidate")
        }
        for t in 19...21 {
            try tick(t, app: browser, domain: "www.youtube.com", profile: corrected)
            try require(recorder.proposedReminderID != nil, "Sustained video after correction failed to reach the dwell threshold")
        }
        for t in 22...26 { try tick(t, app: browser, domain: "docs.langchain.com", profile: corrected) }
        let reader = try RecordingStore(url: database, readOnly: true)
        let recording = try reader.recording("rag#0")
        try require(try reader.rounds().count == 1 && recording.features.map(\.second) == Array(0..<26),
                    "A correction restarted the native timer or dropped observations")
        let expected = Array(repeating: original, count: 17) + Array(repeating: corrected, count: 9)
        try require(recording.features.map(\.sceneProfile) == expected,
                    "Reopening SQLite lost the exact second at which the corrected candidates became effective")
        let proposals = recording.segments.filter { $0.proposedAtSecond != nil }
        try require(proposals.count == 1 && proposals[0].startSecond == 17 && proposals[0].proposedAtSecond == 19 &&
                    proposals[0].endSecond == 22, "The live dwell episode included allowed reading, video or editor time")
        try requireLiveReplayAgreement(recording)
        let editorRule = RecordingRules(watchedApp: editor, dwellSeconds: 2)
        let editorReplay = RecordingReplay.run(features: recording.features, rules: editorRule, coveredSeconds: 26)
        try require(editorReplay.allSatisfy { $0.proposedAtSecond == nil },
                    "A recorded application display name failed to authorize the matching editor in replay")
        if CommandLine.arguments.contains("--check-cli") {
            try requireRAGReplay(recording, database: database)
        }
    }
}
