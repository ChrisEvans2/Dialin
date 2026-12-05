import FocusCore
import FocusInference
import FocusRecording
import FocusStorage
import Foundation

private actor HeldModel: SceneInferenceProvider {
    private(set) var contexts: [[String]] = []
    var calls: Int { contexts.count }
    private var pending: [CheckedContinuation<SceneProfile, Error>] = []

    func generate(title: String, subtasks: [String]) async throws -> SceneProfile {
        contexts.append(subtasks)
        // Simulate a provider that can still complete after cancellation.
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func complete(_ result: Result<SceneProfile, Error>) {
        pending.removeFirst().resume(with: result)
    }
}

private let taskName = "Study RAG"
private let endpoint = "https://profiles.example.test/v1/chat/completions"
private let modelName = "test-model"

private func modelKey(_ title: String = taskName, subtasks: [String] = [], privacy: TextPrivacy = .enhanced) -> SceneCacheKey {
    SceneCacheKey(title: title, subtasks: subtasks, endpoint: endpoint, model: modelName,
                  promptVersion: OpenAISceneClient.promptVersion, privacy: privacy)
}

@MainActor
func checkSharedRequestsAndCache() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .enhanced)
        var replies: [String: SceneProfile] = [:]
        @MainActor func request(_ title: String, id: String) {
            planner.request(title: title, requestID: id, taskID: "task-" + id) { profile, _ in replies[id] = profile }
        }
        request(taskName, id: "first")
        request(" study   RAG ", id: "second")
        try await eventually("Coalesced model request did not start") { await model.calls > 0 }
        planner.cancel(requestID: "first")
        let expected = try ragProfile()
        await model.complete(.success(expected))
        try await eventually("Cancelling one subscriber also cancelled the other") { replies["second"] != nil }
        let calls = await model.calls
        try require(replies == ["second": expected] && calls == 1, "Duplicate names invoked the model twice or revived a cancelled task")
        request("STUDY rag", id: "cached")
        try require(replies["cached"] == expected, "A same-name cache hit required another request")

        let reader = try RecordingStore(url: database, readOnly: true)
        try require(try reader.scenePlan(forTaskID: "task-first") == nil &&
                    reader.scenePlan(forTaskID: "task-second") == expected && reader.scenePlan(forTaskID: "task-cached") == expected,
                    "A cancelled, completed or cache-hit subscription linked the wrong task ID")
        try require(try reader.scenePlan(for: modelKey("study RAG")) == expected, "A separate connection lost a normalized profile")
        let prompt = OpenAISceneClient.promptVersion
        let scopes = [("https://elsewhere.example.test/v1", modelName, prompt, TextPrivacy.enhanced),
                      (endpoint, "new-model", prompt, .enhanced), (endpoint, modelName, "task-scene-v1", .enhanced),
                      (endpoint, modelName, prompt, .standard)]
        for (host, model, version, privacy) in scopes {
            let key = SceneCacheKey(title: taskName, endpoint: host, model: model, promptVersion: version, privacy: privacy)
            try require(try reader.scenePlan(for: key) == nil, "A generated profile crossed its endpoint, model, prompt or privacy scope")
        }

        let video = expected.scenarios[0], docs = expected.scenarios[1], editor = expected.scenarios[2]
        let otherEditor = SceneCandidate(name: editor.name, focusSurface: .screen, allowedApps: ["A Different Editor"],
                                         allowedSites: ["team.example.test"], inputCadence: .high, headDownOK: false, staringOK: true)
        let otherContext = modelKey(subtasks: ["使用团队编辑器"])
        let otherProfile = SceneProfile(theme: "团队练习", confidence: 0.9, scenarios: [docs, otherEditor])
        try store.saveScene(otherProfile, for: otherContext)
        try store.linkScene(otherContext, to: "task-other-context")
        var correction: (profile: SceneProfile, source: String)?
        planner.correct(title: taskName, taskID: "task-second", correction: .remove(video.name)) { correction = ($0, $1) }
        try require(correction?.profile.scenarios == [docs, editor] && correction?.source == "manual",
                    "Removing a candidate changed the fields of a remaining candidate")
        try require(try reader.scenePlan(forTaskID: "task-cached") == correction?.profile,
                    "A same-name task ID did not resolve the deletion")

        let reopened = ScenePlanner(store: try RecordingStore(url: database))
        reopened.configure(provider: nil, endpoint: endpoint, model: modelName, privacy: .enhanced)
        reopened.request(title: "STUDY rag", requestID: "restored") { profile, _ in replies["restored"] = profile }
        try require(replies["restored"]?.scenarios == [docs, editor], "Relaunch revived the deleted scene")
        reopened.correct(title: taskName, taskID: "task-second", correction: .select(editor.name)) { correction = ($0, $1) }
        try require(try correction?.profile.scenarios == [editor] && correction?.source == "manual" &&
                    reader.scenePlan(forTaskID: "task-other-context")?.scenarios == [editor],
                    "A same-name task with different handwritten context lost the selected candidate's exact permissions")
        reopened.configure(provider: nil, endpoint: "offline", model: "offline", privacy: .local)
        reopened.request(title: " study RAG ", requestID: "offline", taskID: "another-id") { correction = ($0, $1) }
        try require(try correction?.profile.scenarios == [editor] && correction?.source == "manual" &&
                    reader.scenePlan(forTaskID: "another-id") == correction?.profile,
                    "An explicit same-name choice disappeared with a new task, privacy scope or endpoint")

        reopened.correct(title: taskName, taskID: "another-id", correction: .remove(editor.name)) { correction = ($0, $1) }
        try require(correction?.profile.scenarios.isEmpty == true,
                    "Deleting the last candidate silently chose a different scene")
        reopened.request(title: taskName, requestID: "empty") { correction = ($0, $1) }
        try require(correction?.profile.scenarios.isEmpty == true && correction?.source == "manual",
                    "An intentional return to global rules did not survive the next request")
    }
}

@MainActor
func checkPrivacyDowngrade() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let provider = HeldModel()
        let names = ["课堂视频讲义", "在编辑器整理结果"]
        planner.configure(provider: provider, endpoint: endpoint, model: modelName, privacy: .enhanced)
        var old: SceneProfile?, current: SceneProfile?
        planner.request(title: taskName, subtasks: names, requestID: "enhanced", taskID: "current-task") { profile, _ in old = profile }
        try await eventually("Original request did not start") { await provider.calls == 1 }
        planner.configure(provider: provider, endpoint: endpoint, model: modelName, privacy: .local)
        planner.request(title: taskName, subtasks: names, requestID: "local", taskID: "current-task") { profile, _ in current = profile }
        try await eventually("Fresh privacy scope reused the old request") { await provider.calls == 2 }
        let sent = await provider.contexts
        try require(sent == [names, []], "Handwritten subtask names crossed the local privacy boundary")
        let enhanced = try ragProfile()
        await provider.complete(.success(enhanced))
        let local = SceneProfile(theme: "本次任务", confidence: 0.9, scenarios: [.preset(.paper), .preset(.writing)])
        await provider.complete(.success(local))
        try await eventually("Fresh scope did not resolve") { current != nil }
        try require(try old == nil && current?.theme == local.theme && current?.scenarios.contains(.preset(.video)) == true &&
                    store.scenePlan(for: modelKey(subtasks: names)) == nil,
                    "The revoked generation reached the UI or wrote its stale result to SQLite")
        try require(try store.scenePlan(forTaskID: "current-task") == current,
                    "A superseded generation retained ownership of the current task's SQLite association")
    }
}

@MainActor
func checkHandwrittenContextChanges() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .standard)
        let first = ["看课程视频"], edited = ["改为手写推导", "整理文档"]
        var stale: SceneProfile?, current: SceneProfile?
        planner.request(title: taskName, subtasks: first, requestID: "active", taskID: "same-id") { profile, _ in stale = profile }
        try await eventually("The original handwritten context was never submitted") { await model.calls == 1 }
        planner.request(title: taskName, subtasks: edited, requestID: "active", taskID: "same-id") { profile, _ in current = profile }
        try await eventually("Editing a handwritten name failed to invalidate the pending generation") { await model.calls == 2 }
        let sent = await model.contexts
        try require(sent == [first, edited], "Standard privacy lost or duplicated a handwritten task name")
        await model.complete(.success(try ragProfile()))
        let result = SceneProfile(theme: "纸上学习与整理", confidence: 0.9, scenarios: [.preset(.paper), .preset(.reading)])
        await model.complete(.success(result))
        try await eventually("The edited context never produced a task profile") { current != nil }
        try require(try stale == nil && current == result && store.scenePlan(forTaskID: "same-id") == result &&
                    store.scenePlan(for: modelKey(subtasks: first, privacy: .standard)) == nil &&
                    store.scenePlan(for: modelKey(subtasks: edited, privacy: .standard)) == result,
                    "Editing one task allowed old handwritten context to overwrite its current cache or task association")

        current = nil
        planner.request(title: taskName, subtasks: edited, requestID: "repeat", taskID: "same-id") { profile, _ in current = profile }
        let calls = await model.calls
        try require(current == result && calls == 2, "Unchanged handwritten names did not reuse the task profile")
    }
}

@MainActor
func checkCorrectionDuringRequest() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .enhanced)
        let title = "手写线性代数习题"
        var arrivals: [SceneProfile] = []
        planner.request(title: title, requestID: "late", taskID: "active") { profile, _ in arrivals.append(profile) }
        try await eventually("The in-flight correction fixture did not start") { await model.calls == 1 }

        let chosen = SceneCandidate.preset(.paper)
        var manual: SceneProfile?
        planner.correct(title: title, taskID: "active", correction: .select(chosen.name)) { profile, _ in manual = profile }
        try require(manual?.scenarios == [chosen], "An explicit choice waited for the in-flight model")
        // Complete another request after the stale one to give both continuations a chance to deliver.
        var other: SceneProfile?
        planner.request(title: "another task", requestID: "other") { profile, _ in other = profile }
        try await eventually("The independent request did not start") { await model.calls == 2 }
        let generated = try ragProfile()
        await model.complete(.success(generated))
        await model.complete(.success(generated))
        try await eventually("The independent request did not finish") { other != nil }
        try require(try arrivals.allSatisfy { $0.scenarios == [chosen] } && store.scenePlan(forTaskID: "active")?.scenarios == [chosen],
                    "The late model response overwrote a manual choice in the UI or SQLite")
    }
}

@MainActor
func checkPlannerFallbacks() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let title = "在纸上推导"
        var reply: (profile: SceneProfile, source: String)?
        let receive: ScenePlanner.Reply = { reply = ($0, $1) }
        planner.request(title: title, requestID: "offline", reply: receive)
        let paper = SceneCandidate.preset(.paper)
        try require(reply?.profile.scenarios.contains(paper) == true && reply?.source == "local", "No configuration blocked local rules")

        let model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .standard)
        let valid = try ragProfile()
        let weak = SceneProfile(theme: valid.theme, confidence: 0.1, scenarios: valid.scenarios)
        let outcomes: [Result<SceneProfile, Error>] = [.success(weak), .failure(URLError(.timedOut)),
                                                       .failure(SceneInferenceError.invalidResponse)]
        for (index, outcome) in outcomes.enumerated() {
            reply = nil
            planner.request(title: title, requestID: "retry-\(index)", reply: receive)
            try await eventually("Fallback prevented retry \(index)") { await model.calls == index + 1 }
            await model.complete(outcome)
            try await eventually("The fallback never reached the UI") { reply != nil }
            if index == 0 {
                try require(reply?.profile == weak, "A valid low-confidence analysis lost its candidate scenes")
            }
            try require(try reply?.source == "uncertain" && reply?.profile.matches(appID: "com.apple.Safari", domain: "youtube.com") == false &&
                        store.scenePlan(for: modelKey(title, privacy: .standard)) == nil,
                        "A failure or low-confidence response was cached or authorized a model-suggested site")
        }
        let meeting = SceneCandidate.preset(.meeting)
        planner.correct(title: title, correction: .select(meeting.name), reply: receive)
        planner.configure(provider: nil, endpoint: "offline", model: "offline", privacy: .local)
        planner.request(title: title, requestID: "manual", reply: receive)
        try require(reply?.profile.scenarios == [meeting] && reply?.profile.confidence == 1 && reply?.source == "manual",
                    "Selecting a preset outside the current suggestions was lost on downgrade")
    }
}

@MainActor
func checkResumeAutomaticScenes() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store), model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .standard)
        let title = "复习专业课", notes = ["abc"], task = "current"
        let general = SceneCandidate.preset(.general)
        var answer: SceneProfile?
        let receive: ScenePlanner.Reply = { profile, _ in answer = profile }
        planner.correct(title: title, subtasks: notes, taskID: task, correction: .select(general.name), reply: receive)
        planner.correct(title: title, subtasks: notes, taskID: task, correction: .remove(general.name), reply: receive)
        planner.request(title: title, subtasks: notes, requestID: "manual", taskID: task, reply: receive)
        let calls = await model.calls
        try require(try calls == 0 && answer?.scenarios == [] && store.scenePreferences(title: title).selection == [],
                    "Reloading an intentionally empty selection should keep global rules")

        planner.correct(title: title, subtasks: notes, taskID: task, correction: .automatic, reply: receive)
        let reader = try RecordingStore(url: database, readOnly: true)
        let preference = try reader.scenePreferences(title: title)
        try require(preference.selection == nil && preference.removed == [SceneProfile.nameKey(general.name)],
                    "Resuming analysis must clear the fixed selection and preserve explicit exclusions")
        answer = nil
        planner.request(title: title, subtasks: notes, requestID: "auto", taskID: task, reply: receive)
        try await eventually("Resuming after an empty selection did not analyze the authored context") { await model.contexts == [notes] }
        let paper = SceneCandidate.preset(.paper)
        let weak = SceneProfile(theme: title, confidence: 0.55, scenarios: [paper, general])
        await model.complete(.success(weak))
        try await eventually("The resumed model response did not reach the task") { answer != nil }
        try require(try answer?.scenarios == [paper] && answer?.confidence == weak.confidence &&
                    reader.scenePlan(forTaskID: task) == answer,
                    "Uncertain suggestions must reach the current task with its exclusions and original confidence")
    }
}

@MainActor
func checkRecoveryAfterCacheWriteFailure() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        try executeTestSQL("""
            CREATE TRIGGER reject_model BEFORE INSERT ON scene_profiles WHEN NEW.model='test-model'
            BEGIN SELECT RAISE(ABORT, 'synthetic cache write failure'); END
            """, at: database)
        let title = "纸上核算", taskID = "same-task"
        let planner = ScenePlanner(store: store), model = HeldModel()
        planner.configure(provider: model, endpoint: endpoint, model: modelName, privacy: .standard)
        var reply: (profile: SceneProfile, source: String)?
        let receive: ScenePlanner.Reply = { reply = ($0, $1) }
        planner.correct(title: title, correction: .remove(SceneCandidate.preset(.general).name), reply: receive)
        reply = nil
        planner.request(title: title, requestID: "first", taskID: taskID, reply: receive)
        try await eventually("The model request did not start") { await model.calls == 1 }
        let result = try ragProfile()
        await model.complete(.success(result))
        try await eventually("The rejected cache write received no response") { reply != nil }
        let persisted = try store.scenePlan(forTaskID: taskID)
        try require(reply?.source == "storage-error" && (persisted == nil || persisted == reply?.profile),
                    "The UI and the task's SQLite link refer to different profiles after a failed model write")
        try executeTestSQL("DROP TRIGGER reject_model", at: database)
        reply = nil
        planner.request(title: title, requestID: "retry", taskID: taskID, reply: receive)
        try await eventually("The failed cache write prevented a clean retry") { await model.calls == 2 }
        await model.complete(.success(result))
        try await eventually("The retry did not reach the app") { reply != nil }
        try require(try reply?.source == "manual" && store.scenePlan(forTaskID: taskID) == result &&
                    store.scenePlan(for: modelKey(title, privacy: .standard)) == result,
                    "The recovered write did not repair the task association")
    }
}

@MainActor
func checkRecoveryAfterCorrectionWriteFailure() throws {
    try withTemporaryDatabase { database in
        let original = try ragProfile()
        let video = original.scenarios[0], docs = original.scenarios[1], code = original.scenarios[2]
        let taskID = "corrected-task"
        do {
            let store = try RecordingStore(url: database)
            let key = modelKey()
            try store.saveScene(original, for: key)
            try store.linkScene(key, to: taskID)
            let planner = ScenePlanner(store: store)
            planner.configure(provider: nil, endpoint: endpoint, model: modelName, privacy: .enhanced)
            var reply: (profile: SceneProfile, source: String)?
            let receive: ScenePlanner.Reply = { reply = ($0, $1) }

            // The preference row is written before the link. Failing the link exercises transaction rollback.
            try executeTestSQL("""
                CREATE TRIGGER reject_correction_link BEFORE INSERT ON task_scene_profiles
                BEGIN SELECT RAISE(ABORT, 'synthetic correction link failure'); END
                """, at: database)
            let first = SceneCorrection.remove(video.name)
            planner.correct(title: taskName, taskID: taskID, correction: first, reply: receive)
            try require(try reply?.source == "storage-error" && store.scenePlan(forTaskID: taskID) == original,
                        "The failed manual correction partially committed or reported success")
            var unconfirmed = ScenePreferences()
            unconfirmed.apply(first, to: original)

            try executeTestSQL("DROP TRIGGER reject_correction_link", at: database)
            reply = nil
            planner.correct(title: taskName, taskID: taskID, correction: .remove(docs.name), recovering: unconfirmed, reply: receive)
            try require(reply?.source == "manual" && reply?.profile.scenarios == [code],
                        "A successful second correction dropped the preceding unconfirmed deletion")
        }
        let reopened = try RecordingStore(url: database, readOnly: true)
        try require(try reopened.scenePlan(forTaskID: taskID)?.scenarios == [code] &&
                    reopened.scenePlan(forTaskID: taskID, applyingPreferences: false) == original,
                    "Reopening SQLite lost a deletion or rewrote the generated profile")
    }
}
