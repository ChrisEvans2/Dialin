import Foundation

struct SemanticTestFailure: Error, CustomStringConvertible {
    let description: String
}

func userMessageContent(in body: [String: Any]) throws -> [[String: Any]] {
    guard let messages = body["messages"] as? [[String: Any]], messages.count == 1,
          let message = messages.first, message["role"] as? String == "user",
          let content = message["content"] as? [[String: Any]] else {
        throw SemanticTestFailure(description: "Camera inference must send one user multimodal message without a system prompt")
    }
    return content
}

func require(_ condition: @autoclosure () -> Bool, _ message: String,
             file: StaticString = #filePath, line: UInt = #line) throws {
    guard condition() else {
        throw SemanticTestFailure(description: "\(file):\(line): \(message)")
    }
}

func requireThrows(_ message: String, _ operation: () throws -> Void) throws {
    do {
        try operation()
    } catch {
        return
    }
    throw SemanticTestFailure(description: message)
}

func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("focus-on-semantic-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@MainActor
func eventually(_ message: String, timeout: Double = 2,
                _ condition: () -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() {
        if ProcessInfo.processInfo.systemUptime >= deadline {
            throw SemanticTestFailure(description: message)
        }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}

@MainActor
func eventuallyAsync(_ message: String, timeout: Double = 2,
                     _ condition: () async -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !(await condition()) {
        if ProcessInfo.processInfo.systemUptime >= deadline {
            throw SemanticTestFailure(description: message)
        }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}
