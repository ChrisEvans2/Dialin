import Foundation
import Yams

public enum SemanticConfigurationError: Error, LocalizedError {
    case unreadable, invalidYAML, missingCredentials, invalidURL, invalidOptions
    public var errorDescription: String? {
        switch self {
        case .unreadable: return "无法读取 AI 配置，请检查 config.yaml 权限"
        case .invalidYAML: return "AI 配置格式有误，请检查 YAML 键值"
        case .missingCredentials: return "AI 配置缺少 API_KEY 或 API_BASE_URL"
        case .invalidURL: return "AI 接口地址无效；请使用 HTTPS 或本机 HTTP 地址"
        case .invalidOptions: return "AI 配置参数超出范围，请参考 config.example.yaml"
        }
    }
}

public enum ConfigurationUse { case vision, text }

public struct SemanticConfiguration: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let apiKey: String
    public let endpoint: URL
    public let model: String
    public let requestInterval: Double
    public let timeout: Double
    public var isLoopback: Bool { Self.loopback(endpoint.host) }
    private static func loopback(_ host: String?) -> Bool {
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host?.lowercased() ?? "")
    }
    public var description: String { "SemanticConfiguration(credentials: redacted)" }
    public var debugDescription: String { description }

    public init(apiKey: String, baseURL: String, model: String = "deepseek-flash", requestInterval: Double = 3, timeout: Double = 12, use: ConfigurationUse = .vision) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.scheme == "https" || (components.scheme == "http" && Self.loopback(host))
        else { throw SemanticConfigurationError.invalidURL }
        guard (!key.isEmpty || (use == .text && Self.loopback(host))),
              apiKey.rangeOfCharacter(from: .controlCharacters) == nil else { throw SemanticConfigurationError.missingCredentials }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        components.path = path
        guard let endpoint = components.url else { throw SemanticConfigurationError.invalidURL }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              requestInterval.isFinite, (2...30).contains(requestInterval), timeout.isFinite, (2...(use == .text ? 120 : 30)).contains(timeout)
        else { throw SemanticConfigurationError.invalidOptions }
        self.apiKey = key; self.endpoint = endpoint; self.model = model
        self.requestInterval = requestInterval; self.timeout = timeout
    }
    public static func parse(yaml: String, use: ConfigurationUse = .vision) throws -> Self {
        let values: [String: Any]
        do {
            guard let root = try Yams.load(yaml: yaml) as? [String: Any] else { throw SemanticConfigurationError.invalidYAML }
            if use == .text, let text = root["text"] {
                guard let section = text as? [String: Any] else { throw SemanticConfigurationError.invalidYAML }
                values = section
            } else { values = root["deepseek"] as? [String: Any] ?? root }
        } catch { throw SemanticConfigurationError.invalidYAML }
        func string(_ keys: [String]) -> String? { keys.compactMap { values[$0] as? String }.first }
        func number(_ keys: [String], fallback: Double) throws -> Double {
            guard let raw = keys.compactMap({ values[$0] }).first else { return fallback }
            guard !(raw is Bool), let n = raw as? NSNumber else { throw SemanticConfigurationError.invalidOptions }
            return n.doubleValue
        }
        let key = string(["API_KEY", "api_key"]) ?? ""
        guard let url = string(["API_BASE_URL", "base_url", "api_url", "url"]) else {
            throw SemanticConfigurationError.missingCredentials
        }
        return try Self(apiKey: key, baseURL: url, model: string(["MODEL", "model"]) ?? "deepseek-flash",
                        requestInterval: number(["REQUEST_INTERVAL", "request_interval"], fallback: 3),
                        timeout: number(["TIMEOUT", "timeout"], fallback: use == .text ? 45 : 12), use: use)
    }
    public static func load(from url: URL, use: ConfigurationUse = .vision) throws -> Self {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw SemanticConfigurationError.unreadable }
        return try parse(yaml: text, use: use)
    }
    /// Credentials are never bundled into the app or sent through the WebKit bridge.
    public static func discover(environment: [String: String] = ProcessInfo.processInfo.environment,
                                currentDirectory: String = FileManager.default.currentDirectoryPath, use: ConfigurationUse = .vision) throws -> Self? {
        if let explicit = environment["FOCUS_ON_CONFIG"], !explicit.isEmpty { return try load(from: URL(fileURLWithPath: explicit), use: use) }
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Focus On/config.yaml")
        let working = URL(fileURLWithPath: currentDirectory).appendingPathComponent("config.yaml")
        // Lets a locally built .app opened from Finder find this checkout's unbundled config.
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("config.yaml")
        for url in [support, working, checkout] where FileManager.default.fileExists(atPath: url.path) { return try load(from: url, use: use) }
        return nil
    }
}
