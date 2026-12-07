import Foundation
import FocusCore
import FocusConfiguration

public protocol SceneInferenceProvider: Sendable {
    func generate(title: String, subtasks: [String]) async throws -> SceneProfile
}

public enum SceneInferenceError: Error { case invalidTask, invalidResponse, http(Int) }

public final class OpenAISceneClient: SceneInferenceProvider, @unchecked Sendable {
    public static let promptVersion = "task-scenarios-v2"
    public static let minimumConfidence = SceneProfile.minimumConfidence
    public let configuration: SemanticConfiguration
    private let session: URLSession

    public init(configuration: SemanticConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        self.session = session ?? InferenceTransport.session(timeout: configuration.timeout)
    }

    private static let prompt = """
    为专注监测分析一项任务可能的使用场景。用户消息是 JSON 数据，task 为原任务，subtasks 若存在仅是用户亲自填写的补充上下文。
    只输出一份 JSON 画像，含 theme、confidence 和 scenarios。提供 2–4 个互不重复、无先后顺序、可以交替的合理场景；
    不生成待办、教学计划或步骤，不替用户认定当前行为。信息不足时降低整体 confidence，避免扩大许可范围。
    每个场景仅含 name、focus_surface(screen/offscreen/mixed)、allowed_apps(应用名称或 bundle ID)、allowed_sites(仅域名)、
    input_cadence(low/intermittent/high)、head_down_ok、staring_ok。仅列与该场景明确相关的应用、站点，无依据使用空数组。
    例如“学 RAG”可能看课程视频、阅读技术文档、动手写代码，仅凭任务名 confidence 可为 0.6。一个场景的格式为
    {"name":"看课程视频","focus_surface":"screen","allowed_apps":["Safari","Chrome"],"allowed_sites":["bilibili.com","youtube.com"],"input_cadence":"low","head_down_ok":false,"staring_ok":true}。
    confidence 是 0–1 的数，主题和场景名用简短中文。
    """

    public func makeRequest(title: String, subtasks: [String] = []) throws -> URLRequest {
        guard SceneProfile.isText(title, limit: 160), subtasks.allSatisfy({ SceneProfile.isText($0, limit: 160) })
        else { throw SceneInferenceError.invalidTask }
        var input: [String: Any] = ["task": title]
        if !subtasks.isEmpty { input["subtasks"] = subtasks }
        return try chatRequest(prompt: Self.prompt, input: input, format: Self.structuredFormat, maxTokens: 2400)
    }

    func chatRequest(prompt: String, input: [String: Any], format: [String: Any], maxTokens: Int) throws -> URLRequest {
        let task = try JSONSerialization.data(withJSONObject: input)
        var body: [String: Any] = [
            "model": configuration.model, "stream": false, "max_tokens": maxTokens,
            "messages": [["role": "system", "content": prompt],
                         ["role": "user", "content": String(decoding: task, as: UTF8.self)]]
        ]
        body["response_format"] = configuration.isLoopback ? format : ["type": "json_object"]
        if configuration.endpoint.host?.lowercased() == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
        var request = URLRequest(url: configuration.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: configuration.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !configuration.apiKey.isEmpty { request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static let scenarioFields: Set<String> = ["name", "focus_surface", "allowed_apps", "allowed_sites",
                                                       "input_cadence", "head_down_ok", "staring_ok"]
    private static var structuredFormat: [String: Any] {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
        }
        let text = ["type": "string"], flag = ["type": "boolean"]
        let list: [String: Any] = ["type": "array", "items": text, "maxItems": 16]
        let candidate = object(["name": text, "focus_surface": ["type": "string", "enum": ["screen","offscreen","mixed"]],
                                "allowed_apps": list, "allowed_sites": list,
                                "input_cadence": ["type": "string", "enum": ["low","intermittent","high"]],
                                "head_down_ok": flag, "staring_ok": flag])
        let schema = object(["theme": text, "confidence": ["type": "number", "minimum": 0, "maximum": 1],
                             "scenarios": ["type": "array", "minItems": 2, "maxItems": 4, "items": candidate]])
        return ["type": "json_schema", "json_schema": ["name": "task_scenarios", "strict": true, "schema": schema]]
    }

    static func messageContent(_ data: Data) throws -> Data {
        struct Envelope: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
                let finish_reason: String
            }
            let choices: [Choice]
        }
        let decoder = JSONDecoder()
        guard data.count <= 250_000, let choice = (try? decoder.decode(Envelope.self, from: data))?.choices.first,
              choice.finish_reason == "stop" else { throw SceneInferenceError.invalidResponse }
        return Data(choice.message.content.utf8)
    }

    public static func decodeResponse(_ data: Data) throws -> SceneProfile {
        let content = try messageContent(data)
        guard let raw = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              Set(raw.keys) == ["theme","confidence","scenarios"], let items = raw["scenarios"] as? [[String: Any]],
              (2...4).contains(items.count), items.allSatisfy({ Set($0.keys) == scenarioFields }),
              let profile = try? JSONDecoder().decode(SceneProfile.self, from: content), profile.isValid
        else { throw SceneInferenceError.invalidResponse }
        return profile
    }

    func responseData(for request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw SceneInferenceError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw SceneInferenceError.http(http.statusCode) }
        return data
    }

    public func generate(title: String, subtasks: [String] = []) async throws -> SceneProfile {
        let data = try await responseData(for: makeRequest(title: title, subtasks: subtasks))
        return try Self.decodeResponse(data)
    }
}
