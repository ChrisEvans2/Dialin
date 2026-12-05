import FocusConfiguration
import FocusCore
import FocusInference
import Foundation

private let sampleTitle = "学 RAG"
private let video: [String: Any] = [
    "name": "看课程视频", "focus_surface": "screen", "allowed_apps": ["Safari", "Chrome"],
    "allowed_sites": ["bilibili.com", "youtube.com"], "input_cadence": "low",
    "head_down_ok": false, "staring_ok": true,
]
private let docs: [String: Any] = [
    "name": "阅读技术文档", "focus_surface": "screen", "allowed_apps": ["Safari", "Chrome", "Preview"],
    "allowed_sites": ["arxiv.org", "docs.langchain.com"], "input_cadence": "low",
    "head_down_ok": false, "staring_ok": true,
]
private let editor: [String: Any] = [
    "name": "动手写代码", "focus_surface": "screen", "allowed_apps": ["Visual Studio Code", "com.apple.Terminal"],
    "allowed_sites": ["github.com"], "input_cadence": "high", "head_down_ok": false, "staring_ok": false,
]
private let paper: [String: Any] = [
    "name": "纸笔画出检索流程", "focus_surface": "offscreen", "allowed_apps": [], "allowed_sites": [],
    "input_cadence": "low", "head_down_ok": true, "staring_ok": false,
]

private func profileJSON(_ scenarios: [[String: Any]] = [video, docs, editor], confidence: Double = 0.9) -> [String: Any] {
    ["theme": "学习 RAG 原理", "confidence": confidence, "scenarios": scenarios]
}

private func response(_ root: [String: Any]) throws -> Data {
    let content = try JSONSerialization.data(withJSONObject: root)
    return try completion(json: String(decoding: content, as: UTF8.self))
}

func ragProfile() throws -> SceneProfile {
    try OpenAISceneClient.decodeResponse(response(profileJSON()))
}

private func checkStructuredFormat(_ body: [String: Any]) throws {
    guard let format = body["response_format"] as? [String: Any], format["type"] as? String == "json_schema",
          let definition = format["json_schema"] as? [String: Any], definition["strict"] as? Bool == true,
          let schema = definition["schema"] as? [String: Any], let properties = schema["properties"] as? [String: Any],
          let array = properties["scenarios"] as? [String: Any], let items = array["items"] as? [String: Any],
          let itemProperties = items["properties"] as? [String: Any] else {
        throw SceneCheckFailure(description: "The loopback endpoint did not receive the task-scoped JSON schema")
    }
    let rootFields: Set<String> = ["theme", "confidence", "scenarios"]
    let candidateFields = Set(video.keys)
    try require(Set(properties.keys) == rootFields && Set(schema["required"] as? [String] ?? []) == rootFields &&
                schema["additionalProperties"] as? Bool == false, "The schema accepts steps or omits required task fields")
    try require(array["minItems"] as? Int == 2 && array["maxItems"] as? Int == 4 &&
                Set(itemProperties.keys) == candidateFields && Set(items["required"] as? [String] ?? []) == candidateFields &&
                items["additionalProperties"] as? Bool == false, "The local schema and the candidate response contract disagree")
}

func checkModelTransport() async throws {
    let endpoints = [("https://api.deepseek.com/v1", "fixture-only", "deepseek-test"),
                     ("http://127.0.0.1:11434/v1", "", "qwen-local"),
                     ("http://localhost:1234/v1", "", "lmstudio-local")]
    let handwritten = ["看第一节公开课", "实现文档检索"]
    for (base, key, model) in endpoints {
        let config = try SemanticConfiguration(apiKey: key, baseURL: base, model: model, use: .text)
        for names in [[String](), handwritten] {
            let session = ModelFixture.session(returning: .http(200, try response(profileJSON())))
            defer { session.invalidateAndCancel() }
            let client = OpenAISceneClient(configuration: config, session: session)
            let profile = try await client.generate(title: sampleTitle, subtasks: names)
            try require(profile.theme == "学习 RAG 原理" && profile.confidence == 0.9 &&
                        profile.scenarios.map(\.name) == ["看课程视频", "阅读技术文档", "动手写代码"],
                        "The model response lost a parallel candidate or changed its task theme")
            let code = profile.scenarios[2]
            try require(code.focusSurface == .screen && code.inputCadence == .high && !code.headDownOK && !code.staringOK &&
                        code.allowedApps == ["Visual Studio Code", "com.apple.Terminal"] && code.allowedSites == ["github.com"],
                        "A candidate lost its application names, domains or behavior permissions")
            guard ModelFixture.requests.count == 1, let request = ModelFixture.requests.first else {
                throw SceneCheckFailure(description: "Expected one intercepted model request")
            }
            try require(request.url?.absoluteString == base + "/chat/completions", "Request missed the configured endpoint")
            try require(request.authorization == (key.isEmpty ? nil : "Bearer " + key),
                        "The cloud credential or keyless loopback header changed")
            guard let body = try JSONSerialization.jsonObject(with: request.data) as? [String: Any],
                  let messages = body["messages"] as? [[String: Any]],
                  let userText = messages.first(where: { $0["role"] as? String == "user" })?["content"] as? String,
                  let userData = try JSONSerialization.jsonObject(with: Data(userText.utf8)) as? [String: Any] else {
                throw SceneCheckFailure(description: "Missing structured text-only user message")
            }
            try require(messages.compactMap { $0["role"] as? String } == ["system", "user"] && body["model"] as? String == model &&
                        Set(userData.keys) == (names.isEmpty ? ["task"] : ["task", "subtasks"]) &&
                        userData["task"] as? String == sampleTitle && (userData["subtasks"] as? [String] ?? []) == names,
                        "The request included fields beyond the explicitly typed task and optional subtask names")
            if config.isLoopback { try checkStructuredFormat(body) }
            if !key.isEmpty {
                try require(!String(decoding: request.data, as: UTF8.self).contains(key) && !String(reflecting: config).contains(key),
                            "A fixture API key leaked into the request JSON or configuration description")
            }
        }
    }
}

func checkModelConfiguration() throws {
    let separate = """
        deepseek:
          API_KEY: "camera-fixture-only"
          API_BASE_URL: "https://camera.example.test/v1"
        text:
          API_BASE_URL: "http://[::1]:11434/v1"
          MODEL: "qwen-local"
        """
    let text = try SemanticConfiguration.parse(yaml: separate, use: .text)
    let camera = try SemanticConfiguration.parse(yaml: separate, use: .vision)
    try require(text.isLoopback && text.apiKey.isEmpty && text.model == "qwen-local",
                "Local text incorrectly inherited the separate camera credentials")
    try require(!camera.isLoopback && camera.endpoint.host == "camera.example.test" && camera.apiKey == "camera-fixture-only",
                "The text configuration changed the existing camera endpoint")
    let invalid: [(String, String, ConfigurationUse)] = [
        ("https://cloud.example.test/v1", "", .text),
        ("http://localhost.example.test/v1", "fixture", .text),
        ("http://127.0.0.1@remote.example.test/v1", "", .text),
        ("https://cloud.example.test/v1?token=fixture", "fixture", .text),
        ("http://localhost:1234/v1", "", .vision),
    ]
    for (url, key, use) in invalid {
        try require((try? SemanticConfiguration(apiKey: key, baseURL: url, use: use)) == nil,
                    "An unsafe endpoint or missing credential was accepted")
    }
}

func checkInvalidModelResponses() throws {
    for acceptable in [[video, docs], [video, docs, editor], [video, docs, editor, paper]] {
        let profile = try OpenAISceneClient.decodeResponse(response(profileJSON(acceptable)))
        try require(profile.scenarios.count == acceptable.count, "An in-range candidate count lost a scene")
    }
    var missing = paper
    missing.removeValue(forKey: "head_down_ok")
    var rootWithSteps = profileJSON()
    rootWithSteps["subtasks"] = [["title": "模型生成的任务"]]
    let old = ["profile": ["theme": "旧画像", "mode": "coding"], "subtasks": []] as [String: Any]
    let extra = editor.merging(["name": "运行代码评测"]) { $1 }
    let invalidRoots = [
        old, rootWithSteps, profileJSON([]), profileJSON([video]), profileJSON([video, docs, editor, paper, extra]),
        profileJSON([video, missing]), profileJSON([video, docs.merging(["extra": 1]) { $1 }]),
        profileJSON([video, docs.merging(["name": " 看课程视频 "]) { $1 }]),
        profileJSON([video, docs.merging(["allowed_sites": ["https://docs.example.test/private?q=secret"]]) { $1 }]),
        profileJSON([video, docs.merging(["allowed_apps": ["https://example.test/personal-document"]]) { $1 }]),
        profileJSON([video, docs.merging(["focus_surface": "desk"]) { $1 }]),
        profileJSON([video, docs.merging(["input_cadence": "fastest"]) { $1 }]),
        profileJSON([video, docs.merging(["staring_ok": "maybe"]) { $1 }]),
        profileJSON(confidence: -0.01), profileJSON(confidence: 1.01),
    ]
    let invalid = try invalidRoots.map(response) + [completion(json: "this is not JSON")]
    for (index, data) in invalid.enumerated() {
        try require((try? OpenAISceneClient.decodeResponse(data)) == nil, "Invalid model payload \(index) reached the task UI")
    }
    let low = try OpenAISceneClient.decodeResponse(response(profileJSON(confidence: 0.15)))
    try require(low.confidence == 0.15 && !low.matches(appID: "com.apple.Safari", domain: "youtube.com"),
                "A schema-valid, low-confidence payload authorized a suggested site")
}

func checkFailedModelTransport() async throws {
    let config = try SemanticConfiguration(apiKey: "", baseURL: "http://localhost:1234/v1", use: .text)
    for failure in [ModelFixture.Response.http(503, Data()), .failure(.timedOut)] {
        let session = ModelFixture.session(returning: failure)
        defer { session.invalidateAndCancel() }
        let client = OpenAISceneClient(configuration: config, session: session)
        let profile = try? await client.generate(title: sampleTitle, subtasks: [])
        try require(profile == nil && ModelFixture.requests.count == 1, "A failed request fabricated a model result")
    }
}

func checkOfflineAndManualProfiles() throws {
    let ambiguous = SceneProfile.local(title: "学 RAG")
    try require([SceneMode.video, .reading, .coding].allSatisfy { ambiguous.scenarios.contains(.preset($0)) },
                "The ambiguous RAG task lost a possible activity in the offline profile")
    try require(ambiguous.confidence < SceneProfile.minimumConfidence &&
                !ambiguous.matches(appID: "com.apple.Safari", domain: "youtube.com"),
                "An underspecified local task acquired unconfirmed permissions")
    let contextual = SceneProfile.local(title: "准备明天的材料", subtasks: ["手写推导", "写代码"])
    try require(contextual.scenarios.contains(.preset(.paper)) && contextual.scenarios.contains(.preset(.coding)),
                "Local rules lost a handwritten activity instead of keeping both contexts in one task profile")
    let paper = SceneProfile.local(title: "手写线性代数习题")
    try require(paper.scenarios.contains { $0.focusSurface == .offscreen && $0.inputCadence == .low && $0.headDownOK },
                "The paper fallback lost offscreen, quiet handwriting")
    let coding = SceneCandidate.preset(.coding)
    try require(coding.focusSurface == .screen && coding.inputCadence == .high,
                "An explicit coding choice lost its screen or input permissions")
}

func checkSceneMatchesAnyCandidate() throws {
    let profile = try ragProfile()
    let browser = "com.apple.Safari"
    try require(profile.matches(appID: browser, appName: "Safari", domain: "www.youtube.com") &&
                profile.matches(appID: browser, appName: "Safari", domain: "docs.langchain.com") &&
                profile.matches(appID: "com.microsoft.VSCode", appName: "Visual Studio Code", domain: nil) &&
                profile.matches(appID: "com.apple.Terminal", domain: nil),
                "A parallel scene, a subdomain, an application name or a bundle ID failed to match")
    let remaining = SceneProfile(theme: profile.theme, confidence: profile.confidence,
                                 scenarios: Array(profile.scenarios.dropFirst()))
    try require(!remaining.matches(appID: browser, appName: "Safari", domain: "www.youtube.com") &&
                !remaining.matches(appID: browser, appName: "Safari", domain: "notarxiv.org") &&
                !remaining.matches(appID: browser, appName: "Safari", domain: "arxiv.org.example.test") &&
                remaining.matches(appID: browser, appName: "Safari", domain: "arxiv.org"),
                "A shared browser or a misleading suffix restored access to a removed or unrelated site")
    let weak = SceneProfile(theme: profile.theme, confidence: 0.1, scenarios: profile.scenarios)
    try require(!weak.matches(appID: browser, appName: "Safari", domain: "youtube.com"),
                "Weak model candidates bypassed global rules")
}
