import Foundation
import SQLite3

public struct RecordingError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

enum Binding {
    case text(String), integer(Int), real(Double), null
    static func optional(_ value: String?) -> Self { value.map(Self.text) ?? .null }
}

struct Row {
    let statement: OpaquePointer
    func string(_ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
    func optional(_ column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : string(column)
    }
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
}

/// Owned by one caller. Separate connections let the offline CLI read a live WAL snapshot.
final class SQLite {
    let handle: OpaquePointer
    init(url: URL, readOnly: Bool) throws {
        var connection: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        let result = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard result == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw RecordingError("无法打开监测数据库（SQLite \(result)）")
        }
        handle = connection
        sqlite3_busy_timeout(connection, 100)
    }
    deinit { sqlite3_close(handle) }

    private var error: RecordingError { RecordingError(String(cString: sqlite3_errmsg(handle))) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    func query<T>(_ sql: String, _ values: [Binding] = [], map: (Row) throws -> T) throws -> [T] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let stmt = prepared else { throw error }
        defer { sqlite3_finalize(stmt) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = sqlite3_bind_text(stmt, index, text, Int32(text.utf8.count),
                                           unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .integer(let integer): result = sqlite3_bind_int64(stmt, index, Int64(integer))
            case .real(let double): result = sqlite3_bind_double(stmt, index, double)
            case .null: result = sqlite3_bind_null(stmt, index)
            }
            guard result == SQLITE_OK else { throw error }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: rows.append(try map(Row(statement: stmt)))
            case SQLITE_DONE: return rows
            default: throw error
            }
        }
    }

    @discardableResult func write(_ sql: String, _ values: [Binding] = []) throws -> Int {
        _ = try query(sql, values) { _ in () }
        return Int(sqlite3_changes(handle))
    }

    func transaction<T>(readOnly: Bool = false, _ body: () throws -> T) throws -> T {
        try execute(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
