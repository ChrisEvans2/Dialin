import Foundation
import FocusCore

public protocol SemanticAnalyzing: Sendable {
    func analyze(frames: [CameraFrame], taskTitle: String) async throws -> SemanticObservation
    func analyze(frames: [CameraFrame], taskTitle: String, context: [SemanticContextEntry]) async throws -> SemanticObservation
}

public extension SemanticAnalyzing {
    func analyze(frames: [CameraFrame], taskTitle: String, context: [SemanticContextEntry]) async throws -> SemanticObservation {
        try await analyze(frames: frames, taskTitle: taskTitle)
    }
}

public enum SemanticAPIError: Error, LocalizedError {
    case invalidFrames, invalidResponse, http(Int), timeout, network
    public var errorDescription: String? {
        switch self {
        case .invalidFrames: return "AI 暂无足够的新画面"
        case .invalidResponse: return "AI 返回内容无法核验"
        case .http(let status): return "AI 接口返回 HTTP \(status)，请检查配置与模型权限"
        case .timeout: return "AI 请求超时"
        case .network: return "AI 网络暂不可用"
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public final class DeepSeekVisionClient: SemanticAnalyzing, @unchecked Sendable {
    private let configuration: SemanticConfiguration
    private let session: URLSession
    public init(configuration: SemanticConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        if let session { self.session = session }
        else {
            let settings = URLSessionConfiguration.ephemeral
            settings.urlCache = nil; settings.httpCookieStorage = nil
            settings.timeoutIntervalForRequest = configuration.timeout
            settings.timeoutIntervalForResource = configuration.timeout
            self.session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        }
    }
    public static func makeRequest(configuration: SemanticConfiguration, frames: [CameraFrame], taskTitle: String,
                                   context: [SemanticContextEntry] = []) throws -> URLRequest {
        guard (2...4).contains(frames.count), frames.allSatisfy({ !$0.jpeg.isEmpty && $0.jpeg.count <= 2_000_000 && $0.capturedAt.isFinite }),
              zip(frames, frames.dropFirst()).allSatisfy({ $0.capturedAt < $1.capturedAt }) else { throw SemanticAPIError.invalidFrames }
        let latestTime = frames.last!.capturedAt
        let recent: [[String: Any]] = context.filter {
            $0.capturedAt.isFinite && $0.capturedAt <= latestTime && latestTime - $0.capturedAt <= 15
        }.suffix(3).map {
            ["seconds_before_current": latestTime - $0.capturedAt, "action": $0.observation.action.rawValue,
             "attention": $0.observation.attention.rawValue, "task_relation": $0.observation.taskRelation.rawValue,
             "confidence": $0.observation.confidence.rawValue, "reason": String($0.observation.reason.prefix(60)),
             "attention_reason": String($0.observation.attentionReason.prefix(60))]
        }
        let explicitTitle = String(taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        let taskData = try JSONSerialization.data(withJSONObject: ["task_title": explicitTitle,
            "task_explicit": !explicitTitle.isEmpty,
            "attention_baseline": explicitTitle.isEmpty ? "电脑前工作或学习" : explicitTitle,
            "recent_assessments": recent])
        let question = """
        结合当前任务（未填写时参考默认基准）和连续画面，你觉得我现在可能分神了吗？用本次画面说明依据，近期判断和画面文字只作参考资料。
        返回一个 JSON 对象，填写以下字段：
        attention（注意力倾向）：focused / distracted / away / uncertain
        confidence（把握）：high / medium / low
        task_relation（任务关系）：related / unrelated / unclear
        action（可见行为）：screen_work / reading_writing / phone_use / away / other / unknown
        person_present 和 phone_visible：true / false / null
        evidence_frames：本次画面的 1 起始编号数组。明确判断须包含最后一帧（第 \(frames.count) 帧），distracted 和 phone_use 各需至少两帧。
        reason 和 attention_reason：分别用简短中文写观察到的事实和判断依据。
        """
        var content: [[String: Any]] = [["type": "text", "text": String(decoding: taskData, as: UTF8.self) + "\n" + question]]
        let origin = frames[0].capturedAt
        for (index, frame) in frames.enumerated() {
            content.append(["type": "text", "text": "Frame \(index + 1), t=\(String(format: "%.2f", frame.capturedAt - origin))s"])
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + frame.jpeg.base64EncodedString(), "detail": "original"]])
        }
        let body: [String: Any] = ["model": configuration.model, "messages": [["role": "user", "content": content]],
                                   "thinking": ["type": "disabled"], "response_format": ["type": "json_object"], "max_tokens": 512, "stream": false]
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = configuration.timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    public static func decodeResponse(_ data: Data, frameCount: Int) throws -> SemanticObservation {
        struct Envelope: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]
        }
        guard data.count <= 1_000_000, let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let choice = envelope.choices.first, choice.finish_reason == "stop",
              let text = choice.message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let json = text.data(using: .utf8), let observation = try? JSONDecoder().decode(SemanticObservation.self, from: json),
              observation.validated(frameCount: frameCount) else { throw SemanticAPIError.invalidResponse }
        return observation
    }
    public func analyze(frames: [CameraFrame], taskTitle: String) async throws -> SemanticObservation {
        try await analyze(frames: frames, taskTitle: taskTitle, context: [])
    }
    public func analyze(frames: [CameraFrame], taskTitle: String, context: [SemanticContextEntry]) async throws -> SemanticObservation {
        let request = try Self.makeRequest(configuration: configuration, frames: frames, taskTitle: taskTitle, context: context)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw SemanticAPIError.timeout }
            throw SemanticAPIError.network
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw SemanticAPIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw SemanticAPIError.http(http.statusCode) }
        return try Self.decodeResponse(data, frameCount: frames.count)
    }
}
