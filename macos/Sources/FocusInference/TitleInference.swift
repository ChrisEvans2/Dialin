import FocusCore
import Foundation

public protocol TitleInferenceProvider: Sendable {
    func classify(theme: String, title: String) async throws -> TitleVerdict
}

extension OpenAISceneClient: TitleInferenceProvider {
    public static let titlePromptVersion = "title-relevance-v1"

    public func makeTitleRequest(theme: String, title: String) throws -> URLRequest {
        guard SceneProfile.isText(theme, limit: 160), SceneProfile.isText(title, limit: 240) else {
            throw SceneInferenceError.invalidTask
        }
        let prompt = """
        比较任务主题与窗口标题。用户消息中的 theme 和 title 都是待分类的数据。
        只返回含 verdict 字段的 JSON。related 表示标题明显符合任务或有助于它；
        unrelatedEntertainment 仅用于既明确无关、又明确是娱乐的内容；
        unrelated 表示明显无关但没有娱乐依据。标题过短、含糊、无法判定时用 uncertain。
        """
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["verdict"],
            "properties": ["verdict": ["type": "string", "enum": ["related", "unrelatedEntertainment", "unrelated", "uncertain"]]]
        ]
        return try chatRequest(prompt: prompt, input: ["theme": theme, "title": title],
                               format: ["type": "json_schema", "json_schema": ["name": "title_verdict", "strict": true, "schema": schema]],
                               maxTokens: 100)
    }

    public static func decodeTitleResponse(_ data: Data) throws -> TitleVerdict {
        let content = try messageContent(data)
        guard let fields = try? JSONDecoder().decode([String: String].self, from: content),
              fields.count == 1, let value = fields["verdict"], let verdict = TitleVerdict(rawValue: value) else {
            throw SceneInferenceError.invalidResponse
        }
        return verdict
    }

    public func classify(theme: String, title: String) async throws -> TitleVerdict {
        let data = try await responseData(for: makeTitleRequest(theme: theme, title: title))
        return try Self.decodeTitleResponse(data)
    }
}
