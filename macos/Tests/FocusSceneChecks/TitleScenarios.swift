import FocusConfiguration
import FocusCore
import FocusInference
import FocusRecording
import FocusStorage
import Foundation

private let browserID = "com.apple.Safari"
private let titleDomain = "stream.private-source.example.test"
private let titleStart = Date().timeIntervalSince1970
private let titleEndpoint = "https://titles.example.test/v1/chat/completions"
private let titleModel = "title-fixture"

private struct TitleObservation {
    var taskID = "private-task-id"
    var theme: String? = "学习 RAG 原理"
    var confidence = 0.9
    var appID: String? = browserID
    var title: String? = "公开课：检索与排序"
    var titleStatus: SignalStatus = .available
    var tabTitle: String?
    var domainStatus: SignalStatus = .available
    var domainAge = 0.0
    var lists = ActivityLists()

    @MainActor func sample(_ classifier: TitleClassifier) -> TitleAssessment? {
        let profile = theme.map { SceneProfile(theme: $0, confidence: confidence, scenarios: [.preset(.video), .preset(.reading)]) }
        let schedule = FocusSchedule(running: true, startedAt: titleStart, elapsed: 0,
                                     phases: [.init(kind: "focus", seconds: 1500)], monitoring: true,
                                     sessionId: "private-session-id", taskId: taskID, subtaskId: "private-subtask-id", sceneProfile: profile)
        let uptime = ProcessInfo.processInfo.systemUptime
        var desktop = DesktopFeatures(appSwitches: 3)
        desktop.appName = "private-app-label"
        desktop.domain = titleDomain
        desktop.domainStatus = domainStatus
        desktop.domainSampleUptime = uptime - domainAge
        desktop.windowTitle = title
        desktop.browserTabTitle = tabTitle
        desktop.titleStatus = titleStatus
        desktop.titleSampleUptime = uptime
        return classifier.classify(schedule: schedule, appID: appID, desktop: desktop, lists: lists, at: Date().timeIntervalSince1970)
    }
}

@MainActor
private func classifier(_ store: RecordingStore, _ provider: (any TitleInferenceProvider)?, privacy: TextPrivacy = .enhanced) -> TitleClassifier {
    let classifier = TitleClassifier(store: store, minimumInterval: 0)
    classifier.configure(provider: provider, endpoint: titleEndpoint, model: titleModel, privacy: privacy)
    return classifier
}

@MainActor
private func checkTitlePrivacyAndCache() async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database)
        let key = "private-fixture-key"
        let config = try SemanticConfiguration(apiKey: key, baseURL: titleEndpoint, model: titleModel, use: .text)
        let session = ModelFixture.session(returning: .http(200, try completion(json: #"{"verdict":"related"}"#)))
        defer { session.invalidateAndCancel() }
        let client = OpenAISceneClient(configuration: config, session: session)
        let normal = TitleObservation()
        let protected: [(TextPrivacy, TitleObservation)] = [
            (.local, normal), (.standard, normal),
            (.enhanced, .init(appID: "com.apple.Mail")), (.enhanced, .init(appID: "com.1password.1password")),
            (.enhanced, .init(appID: nil)), (.enhanced, .init(titleStatus: .denied)),
            (.enhanced, .init(title: nil)), (.enhanced, .init(title: "https://fixture.test/private?token=example")),
            (.enhanced, .init(theme: nil)), (.enhanced, .init(confidence: 0.2)),
            (.enhanced, .init(lists: .init(allowed: [browserID]))), (.enhanced, .init(lists: .init(blocked: [browserID]))),
            (.enhanced, .init(lists: .init(allowed: ["private-source.example.test"]))),
            (.enhanced, .init(lists: .init(blocked: [titleDomain]))),
            (.enhanced, .init(domainStatus: .pending, lists: .init(blocked: [titleDomain]))),
            (.enhanced, .init(lists: .init(blocked: ["other-site.test"]))),
            (.enhanced, .init(domainAge: 1, lists: .init(allowed: ["other-site.test"]))),
            (.enhanced, .init(domainAge: -1, lists: .init(allowed: ["other-site.test"])))
        ]
        // Keep each observation active so a later tick cannot hide an accidental outbound request by cancelling it.
        let protectedClassifiers = protected.map { classifier(store, client, privacy: $0.0) }
        for ((_, input), resolver) in zip(protected, protectedClassifiers) {
            try require(input.sample(resolver) == nil, "An unapproved title supplied a decision")
        }
        let active = classifier(store, client)
        try require(normal.sample(active) == nil, "A title changed local rules before the service answered")
        try await eventually("The permitted title did not receive its model verdict") { normal.sample(active)?.verdict == .related }
        for ((_, input), resolver) in zip(protected, protectedClassifiers) {
            try require(input.sample(resolver) == nil, "An ineligible observation gained access to the permitted title's cache")
        }
        guard ModelFixture.requests.count == 1, let request = ModelFixture.requests.first,
              let body = try JSONSerialization.jsonObject(with: request.data) as? [String: Any],
              let messages = body["messages"] as? [[String: String]], messages.map({ $0["role"] }) == ["system", "user"],
              let content = messages.last?["content"],
              let fields = try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: String] else {
            throw SceneCheckFailure(description: "Expected one text-only title request, observed \(ModelFixture.requests.count)")
        }
        let wire = String(decoding: request.data, as: UTF8.self)
        let privateValues = [titleDomain, browserID, "private-app-label", normal.taskID, "private-session-id", "private-subtask-id", key]
        try require(Set(fields.keys) == ["theme", "title"] && fields["theme"] == normal.theme && fields["title"] == normal.title &&
                    privateValues.allSatisfy { !wire.contains($0) } && request.url == config.endpoint && request.authorization == "Bearer " + key,
                    "Title transport lost the task theme or approved title, or disclosed unrelated desktop or session data")

        let reopened = classifier(try RecordingStore(url: database), client)
        var next = normal
        next.tabTitle = normal.title
        next.lists = ActivityLists(blocked: ["other-site.test"])
        next.taskID = "second-task"
        try await eventually("A new task with the same theme lost its persistent title cache") { next.sample(reopened)?.verdict == .related }
        try require(ModelFixture.requests.count == 1, "A second task resent an already classified theme and title")
        next.theme = "安排旅行"
        try require(next.sample(reopened) == nil, "The original theme's cached verdict escaped into a different theme")
        try await eventually("Changing only the theme did not trigger classification") { next.sample(reopened)?.verdict == .related }
        next.title = "另一部影片"
        next.tabTitle = next.title
        try require(next.sample(reopened) == nil, "A different window title inherited the previous title's verdict")
        try await eventually("Changing only the window title did not trigger classification") { next.sample(reopened)?.verdict == .related }
        try require(ModelFixture.requests.count == 3, "The theme and title did not identify exactly three distinct cache entries")
    }
}

private actor HeldTitleModel: TitleInferenceProvider {
    private(set) var calls = 0
    private var pending: [Int: CheckedContinuation<TitleVerdict, Error>] = [:]

    func classify(theme: String, title: String) async throws -> TitleVerdict {
        let index = calls
        calls += 1
        // A service can finish after cancellation. Release replies in the order chosen by the scenario.
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }

    func complete(_ index: Int, _ result: Result<TitleVerdict, Error>) throws {
        guard let reply = pending.removeValue(forKey: index) else { throw SceneCheckFailure(description: "Missing title request \(index)") }
        reply.resume(with: result)
    }
}

@MainActor
private func checkSupersededTitles(downgrade: Bool) async throws {
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database), model = HeldTitleModel()
        let active = classifier(store, model)
        var current = TitleObservation()
        try require(current.sample(active) == nil, "The pending title manufactured a verdict")
        try await eventually("The original title request never started") { await model.calls == 1 }
        if downgrade {
            active.configure(provider: model, endpoint: titleEndpoint, model: titleModel, privacy: .standard)
            try require(current.sample(active) == nil, "Downgrading privacy kept the enhanced title verdict active")
            active.configure(provider: model, endpoint: titleEndpoint, model: titleModel, privacy: .enhanced)
        } else {
            current.taskID = "second-task-with-the-same-theme"
        }
        try require(current.sample(active) == nil, "The superseded generation delivered an immediate decision")
        try await eventually("Changing task or privacy scope reused the superseded in-flight request") { await model.calls == 2 }
        let earliest = Date().timeIntervalSince1970
        try await model.complete(1, .success(.related))
        var received: TitleAssessment?
        try await eventually("The new generation never received its own verdict") {
            received = current.sample(active)
            return received?.verdict == .related
        }
        try require(received.map { (earliest...Date().timeIntervalSince1970).contains($0.effectiveAt) } == true,
                    "The title verdict was backdated to the pending request")

        try await model.complete(0, .success(.unrelatedEntertainment))
        // An independent completed request lets the old reply run while the current observation stays untouched.
        let other = classifier(store, model), marker = TitleObservation(title: "完成回调同步检查")
        _ = marker.sample(other)
        try await eventually("The independent title request never started") { await model.calls == 3 }
        try await model.complete(2, .success(.unrelated))
        try await eventually("The independent title request never finished") { marker.sample(other)?.verdict == .unrelated }
        try require(current.sample(active)?.verdict == .related, "The superseded title replaced the active task's verdict")
        let reopened = classifier(try RecordingStore(url: database), model)
        try await eventually("The superseded title overwrote the current verdict in SQLite") { current.sample(reopened)?.verdict == .related }
        let calls = await model.calls
        try require(calls == 3, "Reading back the superseded title test started another model request")
    }
}

@MainActor
private func checkTitleFallbacks() async throws {
    for verdict: TitleVerdict in [.related, .unrelatedEntertainment, .unrelated, .uncertain] {
        let response = try completion(json: #"{"verdict":"\#(verdict.rawValue)"}"#)
        try require(try OpenAISceneClient.decodeTitleResponse(response) == verdict, "A valid title verdict could not round-trip")
    }
    for json in ["{}", #"{"verdict":true}"#, #"{"verdict":"entertainment"}"#, #"{"verdict":"related","notes":"extra"}"#] {
        let response = try completion(json: json)
        try require((try? OpenAISceneClient.decodeTitleResponse(response)) == nil, "Invalid title response accepted: \(json)")
    }
    let config = try SemanticConfiguration(apiKey: "", baseURL: "http://localhost:1234/v1", use: .text)
    for failure in [ModelFixture.Response.failure(.timedOut), .http(503, Data()), .http(200, try completion(json: "invalid"))] {
        let session = ModelFixture.session(returning: failure)
        defer { session.invalidateAndCancel() }
        let client = OpenAISceneClient(configuration: config, session: session)
        let result = try? await client.classify(theme: "学习 RAG 原理", title: "公开课")
        try require(result == nil && ModelFixture.requests.count == 1, "A failed transport or malformed completion produced a title decision")
    }
    try await withAsyncDatabase { database in
        let store = try RecordingStore(url: database), model = HeldTitleModel(), input = TitleObservation()
        let offline = classifier(store, nil), active = classifier(store, model)
        try require(input.sample(offline) == nil && input.sample(active) == nil, "A missing or pending provider overrode local lists")
        try await eventually("The failing title request never started") { await model.calls == 1 }
        try await model.complete(0, .failure(URLError(.timedOut)))
        let retry = classifier(try RecordingStore(url: database), model)
        try await eventually("A model failure poisoned the persistent title cache") {
            let assessment = input.sample(retry), calls = await model.calls
            return assessment == nil && calls == 2
        }
        try require(input.sample(active) == nil, "A timeout replaced the current local-list decision with a title verdict")
        try await model.complete(1, .success(.related))
        try await eventually("The title never recovered after a timeout") { input.sample(retry)?.verdict == .related }
    }
}

@MainActor
func checkTitleClassification() async throws {
    try await checkTitlePrivacyAndCache()
    try await checkSupersededTitles(downgrade: false)
    try await checkSupersededTitles(downgrade: true)
    try await checkTitleFallbacks()
}
