import Foundation
import SQLite3

struct SceneCheckFailure: Error, CustomStringConvertible {
    let description: String
}

func require(_ condition: @autoclosure () throws -> Bool, _ message: String,
             file: StaticString = #fileID, line: UInt = #line) throws {
    guard try condition() else {
        throw SceneCheckFailure(description: "\(file):\(line): \(message)")
    }
}

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("focus-scene-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

func withTemporaryDatabase(_ body: (URL) throws -> Void) throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory.appendingPathComponent("test.sqlite3"))
}

func executeTestSQL(_ sql: String, at database: URL) throws {
    var connection: OpaquePointer?
    defer { sqlite3_close(connection) }
    guard sqlite3_open(database.path, &connection) == SQLITE_OK,
          sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
        throw SceneCheckFailure(description: String(cString: sqlite3_errmsg(connection)))
    }
}

@MainActor
func withAsyncDatabase(_ body: @MainActor (URL) async throws -> Void) async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory.appendingPathComponent("test.sqlite3"))
}

@MainActor
func eventually(_ message: String, _ condition: () async -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while !(await condition()) {
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw SceneCheckFailure(description: message) }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}
