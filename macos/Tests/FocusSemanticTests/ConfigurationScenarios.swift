import Foundation
import FocusVision

@MainActor
enum ConfigurationScenarios {
    static func run() async {
        await SemanticChecks.check("YAML supports the configured uppercase keys, comments and quoted strings") {
            let configuration = try SemanticConfiguration.parse(yaml: """
            API_KEY: 'unit-test:key#quoted'
            API_BASE_URL: "https://vision.example.test/v1/" # base endpoint
            MODEL: deepseek-flash
            REQUEST_INTERVAL: 3
            TIMEOUT: 12
            """)
            try require(configuration.apiKey == "unit-test:key#quoted", "A quoted key was not read faithfully")
            try require(configuration.endpoint.absoluteString == "https://vision.example.test/v1/chat/completions", "The v1 base endpoint was not normalized")
            try require(configuration.requestInterval == 3 && configuration.timeout == 12, "Numeric options were not loaded")
        }
        await SemanticChecks.check("Nested lowercase configuration and defaults are accepted") {
            let configuration = try SemanticConfiguration.parse(yaml: """
            deepseek:
              api_key: 'unit-test-placeholder'
              base_url: https://vision.example.test
            """)
            try require(configuration.model == "deepseek-flash", "Default model changed")
            try require(configuration.requestInterval == 3 && configuration.timeout == 12, "Timing defaults changed")
            try require(configuration.endpoint.path == "/chat/completions", "Root endpoint was not normalized")
        }
        await SemanticChecks.check("A full completion endpoint is not appended twice") {
            for base in ["https://vision.example.test/chat/completions", "https://vision.example.test/v1/chat/completions/"] {
                let configuration = try SemanticConfiguration(apiKey: "dummy", baseURL: base)
                try require(!configuration.endpoint.path.contains("completions/chat"), "A complete endpoint was appended twice")
            }
        }
        await SemanticChecks.check("HTTP is restricted to explicit loopback endpoints") {
            for base in ["http://localhost:8765/v1", "http://127.0.0.1:8765", "http://[::1]:8765/v1"] {
                _ = try SemanticConfiguration(apiKey: "dummy", baseURL: base)
            }
            for base in ["http://vision.example.test", "file:///tmp/config", "https://user:password@example.test/v1", "https://example.test?key=dummy", "https://example.test/#fragment"] {
                try requireThrows("An unsafe or ambiguous endpoint was accepted") {
                    _ = try SemanticConfiguration(apiKey: "dummy", baseURL: base)
                }
            }
        }
        await SemanticChecks.check("Missing credentials, malformed YAML and invalid timing are rejected") {
            for yaml in [
                "API_KEY: [", "- sequence\n- root", "API_BASE_URL: https://example.test",
                "API_KEY: ''\nAPI_BASE_URL: https://example.test", "API_KEY: dummy\nAPI_BASE_URL: https://example.test\nTIMEOUT: true",
                "API_KEY: dummy\nAPI_BASE_URL: https://example.test\nREQUEST_INTERVAL: 1",
                "API_KEY: dummy\nAPI_BASE_URL: https://example.test\nTIMEOUT: 31",
            ] {
                try requireThrows("Invalid YAML settings were accepted") { _ = try SemanticConfiguration.parse(yaml: yaml) }
            }
            try requireThrows("A newline-bearing key was accepted") {
                _ = try SemanticConfiguration(apiKey: "dummy\nAuthorization: injected", baseURL: "https://example.test")
            }
        }
        await SemanticChecks.check("Configuration diagnostics and parse errors never include credentials") {
            let sentinel = "UNIT_TEST_ONLY_SECRET_12345"
            let configuration = try SemanticConfiguration(apiKey: sentinel, baseURL: "https://example.test")
            try require(!String(describing: configuration).contains(sentinel), "Description exposed a key")
            try require(!String(reflecting: configuration).contains(sentinel), "Debug description exposed a key")
            do {
                _ = try SemanticConfiguration.parse(yaml: "API_KEY: \(sentinel)\nAPI_BASE_URL: [")
                throw SemanticTestFailure(description: "Malformed YAML was accepted")
            } catch let error as SemanticConfigurationError {
                try require(!String(describing: error).contains(sentinel) && !error.localizedDescription.contains(sentinel), "A YAML parser error exposed source text")
            }
        }
        await SemanticChecks.check("Explicit config paths work without consulting the user's configuration") {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("config.yaml")
            try "API_KEY: unit-test-dummy\nAPI_BASE_URL: https://example.test/v1\n".write(to: file, atomically: true, encoding: .utf8)
            let loaded = try SemanticConfiguration.load(from: file)
            let discovered = try SemanticConfiguration.discover(environment: ["FOCUS_ON_CONFIG": file.path], currentDirectory: directory.path)
            try require(discovered?.endpoint == loaded.endpoint, "Explicit config discovery ignored the supplied file")
            try requireThrows("An invalid explicit path silently fell back to another config") {
                _ = try SemanticConfiguration.discover(environment: ["FOCUS_ON_CONFIG": directory.appendingPathComponent("missing.yaml").path], currentDirectory: directory.path)
            }
        }
    }
}
