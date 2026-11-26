import Foundation
import FocusCore
import FocusVision

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    enum Mode { case response(Int, Data), error(URLError.Code), hold }
    private static let lock = NSLock()
    private static var mode: Mode = .response(500, Data())
    private static var starts = 0
    private static var stops = 0
    static func prepare(_ value: Mode) {
        lock.lock(); defer { lock.unlock() }
        mode = value; starts = 0; stops = 0
    }
    static func counts() -> (starts: Int, stops: Int) {
        lock.lock(); defer { lock.unlock() }
        return (starts, stops)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.starts += 1; let mode = Self.mode; Self.lock.unlock()
        switch mode {
        case .response(let status, let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .error(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        case .hold: break
        }
    }
    override func stopLoading() {
        Self.lock.lock(); Self.stops += 1; Self.lock.unlock()
    }
}

func responseData(_ observation: SemanticObservation, finish: String = "stop") throws -> Data {
    let content = String(data: try JSONEncoder().encode(observation), encoding: .utf8)!
    return try responseContent(content, finish: finish)
}

func responseContent(_ content: String, finish: String = "stop") throws -> Data {
    try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content], "finish_reason": finish]]])
}

@MainActor
enum APIScenarios {
    static func configuration() throws -> SemanticConfiguration {
        try SemanticConfiguration(apiKey: "unit-test-dummy", baseURL: "https://vision.example.test/v1", timeout: 2)
    }
    static func client() throws -> (DeepSeekVisionClient, URLSession) {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: settings)
        return (DeepSeekVisionClient(configuration: try configuration(), session: session), session)
    }
    static func run() async {
        await SemanticChecks.check("Requests carry chronological image content, JSON output and disabled thinking") {
            let request = try DeepSeekVisionClient.makeRequest(configuration: configuration(), frames: [testFrame(1), testFrame(3)], taskTitle: "Read chapter 2")
            try require(request.url?.absoluteString == "https://vision.example.test/v1/chat/completions", "Request URL changed")
            try require(request.httpMethod == "POST" && request.timeoutInterval == 2, "Request method or timeout is incorrect")
            try require(request.value(forHTTPHeaderField: "Authorization") == "Bearer unit-test-dummy", "Authentication was not placed in the header")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            try require(body["model"] as? String == "deepseek-flash", "The vision model was not selected")
            try require((body["thinking"] as? [String: String])?["type"] == "disabled", "Realtime inference enables long thinking")
            try require((body["response_format"] as? [String: String])?["type"] == "json_object", "JSON output mode was not requested")
            try require(body["stream"] as? Bool == false, "Streaming mode changed the parsing contract")
            let messages = body["messages"] as! [[String: Any]]
            let blocks = messages[1]["content"] as! [[String: Any]]
            let images = blocks.filter { $0["type"] as? String == "image_url" }
            try require(images.count == 2, "The camera packet lost an image")
            for image in images {
                let source = image["image_url"] as! [String: String]
                try require(source["url"]?.hasPrefix("data:image/jpeg;base64,") == true, "An external image URL was uploaded")
                try require(source["detail"] == "original", "Small phone details were forced into low-resolution processing")
            }
            let encoded = String(data: request.httpBody!, encoding: .utf8)!
            try require(!encoded.contains("unit-test-dummy"), "Credentials leaked into model content")
        }
        await SemanticChecks.check("Invalid frame order, count or image payload cannot produce an API request") {
            for frames in [[], [testFrame(0)], [testFrame(2), testFrame(1)], [testFrame(1), testFrame(1)],
                           (0...4).map { testFrame(Double($0)) }, [testFrame(0), testFrame(.nan)]] {
                try requireThrows("An invalid camera packet became an API request") {
                    _ = try DeepSeekVisionClient.makeRequest(configuration: configuration(), frames: frames, taskTitle: "")
                }
            }
            let oversized = CameraFrame(jpeg: Data(repeating: 0, count: 2_000_001), signature: [0], capturedAt: 2, width: 640, height: 360)
            try requireThrows("An oversized image became an API request") {
                _ = try DeepSeekVisionClient.makeRequest(configuration: configuration(), frames: [testFrame(0), oversized], taskTitle: "")
            }
        }
        await SemanticChecks.check("Valid responses preserve behavior and evidence") {
            let result = try DeepSeekVisionClient.decodeResponse(responseData(observation()), frameCount: 2)
            try require(result.action == .phoneUse && result.evidenceFrames == [1, 2], "A supported result changed during parsing")
        }
        await SemanticChecks.check("Blank, truncated, malformed and ungrounded responses are rejected") {
            let unknownAction = "{\"action\":\"mind_wandering\",\"confidence\":\"high\",\"evidence_frames\":[1,2],\"reason\":\"unsupported\"}"
            let invalid = [
                Data(), try responseContent("   \n"), try responseContent("not json"),
                try responseContent(unknownAction), try responseData(observation(), finish: "length"),
                try responseData(observation(evidence: [1, 3])), try responseData(observation(evidence: [2])),
                try responseData(observation(phone: false)), Data(repeating: 0, count: 1_000_001),
            ]
            for data in invalid {
                try requireThrows("An unverified API result was accepted") {
                    _ = try DeepSeekVisionClient.decodeResponse(data, frameCount: 2)
                }
            }
        }
        await SemanticChecks.check("The HTTP path uses only the injected offline transport") {
            StubProtocol.prepare(.response(200, try responseData(observation())))
            let (client, session) = try client()
            defer { session.invalidateAndCancel() }
            let result = try await client.analyze(frames: [testFrame(0), testFrame(2)], taskTitle: "Test")
            try require(result.action == .phoneUse && StubProtocol.counts().starts == 1, "Mock transport was not used exactly once")
        }
        await SemanticChecks.check("HTTP failures expose status only, never the provider's raw body") {
            let sentinel = "UNIT_TEST_PROVIDER_SECRET_987"
            StubProtocol.prepare(.response(401, Data(sentinel.utf8)))
            let (client, session) = try client()
            defer { session.invalidateAndCancel() }
            do {
                _ = try await client.analyze(frames: [testFrame(0), testFrame(2)], taskTitle: "Test")
                throw SemanticTestFailure(description: "A failed HTTP request was accepted")
            } catch let error as SemanticAPIError {
                if case .http(401) = error {} else { throw SemanticTestFailure(description: "HTTP failure was not classified") }
                try require(!error.localizedDescription.contains(sentinel), "A raw backend error leaked")
            }
        }
        await SemanticChecks.check("Transport timeouts and disconnections are separate nonsemantic failures") {
            for code in [URLError.Code.timedOut, .notConnectedToInternet] {
                StubProtocol.prepare(.error(code))
                let (client, session) = try client()
                defer { session.invalidateAndCancel() }
                do {
                    _ = try await client.analyze(frames: [testFrame(0), testFrame(2)], taskTitle: "Test")
                    throw SemanticTestFailure(description: "A failed transport request returned an observation")
                } catch let error as SemanticAPIError {
                    switch (code, error) {
                    case (.timedOut, .timeout), (.notConnectedToInternet, .network): break
                    default: throw SemanticTestFailure(description: "Transport failure lost its classification")
                    }
                }
            }
        }
        await SemanticChecks.check("Cancelling inference cancels the pending URLSession request") {
            StubProtocol.prepare(.hold)
            let (client, session) = try client()
            defer { session.invalidateAndCancel() }
            let task = Task { try await client.analyze(frames: [testFrame(0), testFrame(2)], taskTitle: "Test") }
            try await eventually("Mock request did not start") { StubProtocol.counts().starts == 1 }
            task.cancel()
            do {
                _ = try await task.value
                throw SemanticTestFailure(description: "Cancelled inference returned a result")
            } catch is CancellationError {}
            try await eventually("Cancellation did not reach the transport") { StubProtocol.counts().stops >= 1 }
        }
    }
}
