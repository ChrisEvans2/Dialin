import Foundation

/// Every request from this session ends inside the process, including those
/// addressed to a cloud, Ollama or LM Studio fixture.
final class ModelFixture: URLProtocol, @unchecked Sendable {
    enum Response {
        case http(Int, Data)
        case failure(URLError.Code)
    }

    struct Received {
        let url: URL?
        let authorization: String?
        let data: Data
    }

    private static let lock = NSLock()
    private static var reply = Response.http(500, Data())
    private static var received: [Received] = []

    static func session(returning response: Response) -> URLSession {
        lock.withLock {
            reply = response
            received.removeAll()
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelFixture.self]
        return URLSession(configuration: config)
    }

    static var requests: [Received] { lock.withLock { received } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let input = Received(url: request.url, authorization: request.value(forHTTPHeaderField: "Authorization"),
                             data: bodyData())
        let response = Self.lock.withLock {
            Self.received.append(input)
            return Self.reply
        }
        switch response {
        case .http(let status, let data):
            let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

    private func bodyData() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let size = stream.read(&buffer, maxLength: buffer.count)
            guard size > 0 else { return body }
            body.append(contentsOf: buffer.prefix(size))
        }
    }
}

func completion(json: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["choices": [
        ["finish_reason": "stop", "message": ["role": "assistant", "content": json]]
    ]])
}
