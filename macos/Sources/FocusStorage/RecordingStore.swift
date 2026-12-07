import Foundation
import FocusCore

public struct RecordedRound: Codable, Equatable {
    public let id, sessionID: String
    public let phaseIndex: Int
    public let taskID: String?
    public let startedAt, updatedAt, plannedSeconds: Double
    public let coveredSeconds: Int
    public let status: String
    public let rules: RecordingRules
}

public struct ShownReminder: Codable, Equatable {
    public let id, source: String
    public let at: Double
    public let second: Int
}

public struct SegmentLabel: Codable, Equatable {
    public let segmentID, value: String
}

public struct RoundRecording {
    public let round: RecordedRound
    public let features: [FeatureTick]
    public let sceneChanges: [SceneChange]
    public let segments: [RecordingSegment]
    public let reminders: [ShownReminder]
    public let labels: [SegmentLabel]
}

public final class RecordingStore {
    let db: SQLite
    private(set) var hasSceneHistory = false
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let roundColumns = "id,session_id,phase_index,task_id,started_at,updated_at,planned_seconds,covered_seconds,status,rules"

    public static func defaultURL(development: Bool = false) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(development ? "Focus On Dev" : "Focus On")
            .appendingPathComponent("monitoring.sqlite3")
    }

    public init(url: URL, readOnly: Bool = false) throws {
        if !readOnly {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        db = try SQLite(url: url, readOnly: readOnly)
        try db.execute("PRAGMA foreign_keys=ON")
        func version() throws -> Int? { try db.query("PRAGMA user_version") { $0.int(0) }.first }
        if readOnly {
            let current = try version()
            hasSceneHistory = [4, 5].contains(current)
            guard [1, 2, 3, 4, 5].contains(current) else { throw RecordingError("不支持的监测数据库版本") }
        } else {
            try db.transaction {
                let current = try version()
                guard [0, 1, 2, 3, 4, 5].contains(current) else { throw RecordingError("不支持的监测数据库版本") }
                if current == 0 { try db.execute(Self.schema) }
                if current == 0 || current == 1 { try db.execute(Self.sceneSchema) }
                if [0, 1, 2].contains(current) { try db.execute(Self.scenarioSchema) }
                if [0, 1, 2, 3].contains(current) { try db.execute(Self.sceneHistorySchema) }
                if current != 5 { try db.execute(Self.titleSchema) }
            }
            hasSceneHistory = true
            try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL")
            try db.execute("""
                CREATE INDEX IF NOT EXISTS features_observed_at
                ON features_1hz(round_id, json_extract(feature,'$.observedAt'))
                """)
        }
    }

    private static let schema = """
        CREATE TABLE sessions (
          id TEXT PRIMARY KEY, session_id TEXT NOT NULL, phase_index INTEGER NOT NULL, task_id TEXT,
          started_at REAL NOT NULL, updated_at REAL NOT NULL, planned_seconds REAL NOT NULL,
          covered_seconds INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL, rules TEXT NOT NULL,
          UNIQUE(session_id, phase_index)
        );
        CREATE TABLE features_1hz (
          round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          second INTEGER NOT NULL, feature TEXT NOT NULL, PRIMARY KEY(round_id, second)
        ) WITHOUT ROWID;
        CREATE TABLE segments (
          round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          id TEXT NOT NULL, start_second INTEGER NOT NULL, segment TEXT NOT NULL, PRIMARY KEY(round_id,id)
        ) WITHOUT ROWID;
        CREATE TABLE reminders (
          round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          id TEXT NOT NULL, source TEXT NOT NULL, shown_at REAL NOT NULL, second INTEGER NOT NULL,
          PRIMARY KEY(round_id,id)
        ) WITHOUT ROWID;
        CREATE TABLE labels (
          round_id TEXT NOT NULL, segment_id TEXT NOT NULL, value TEXT NOT NULL CHECK(value IN ('focused','distracted')),
          PRIMARY KEY(round_id,segment_id),
          FOREIGN KEY(round_id,segment_id) REFERENCES segments(round_id,id) ON DELETE CASCADE
        ) WITHOUT ROWID;
        PRAGMA user_version=1;
        """

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func round(_ row: Row) throws -> RecordedRound {
        RecordedRound(id: row.string(0), sessionID: row.string(1), phaseIndex: row.int(2), taskID: row.optional(3),
                      startedAt: row.double(4), updatedAt: row.double(5), plannedSeconds: row.double(6),
                      coveredSeconds: row.int(7), status: row.string(8),
                      rules: try decoder.decode(RecordingRules.self, from: Data(row.string(9).utf8)))
    }

    public func rounds() throws -> [RecordedRound] {
        try db.query("SELECT \(roundColumns) FROM sessions ORDER BY started_at DESC,id", map: round)
    }

    public func hasSession(_ sessionID: String) throws -> Bool {
        try !db.query("SELECT 1 FROM sessions WHERE session_id=? LIMIT 1", [.text(sessionID)]) { $0.int(0) }.isEmpty
    }

    public func recording(_ id: String) throws -> RoundRecording {
        try db.transaction(readOnly: true) {
            let key: [Binding] = [.text(id)]
            guard let info = try db.query("SELECT \(roundColumns) FROM sessions WHERE id=?", key, map: round).first
            else { throw RecordingError("找不到该轮专注") }
            let features = try db.query("SELECT feature FROM features_1hz WHERE round_id=? ORDER BY second", key) {
                try decoder.decode(FeatureTick.self, from: Data($0.string(0).utf8))
            }
            let timeline = try readTimeline(key)
            let labels = try db.query("SELECT segment_id,value FROM labels WHERE round_id=? ORDER BY segment_id", key) {
                SegmentLabel(segmentID: $0.string(0), value: $0.string(1))
            }
            return RoundRecording(round: info, features: features, sceneChanges: try sceneChanges(in: id), segments: timeline.segments, reminders: timeline.reminders, labels: labels)
        }
    }

    public func historyTimeline(_ id: String) throws -> (segments: [RecordingSegment], reminders: [ShownReminder]) {
        try db.transaction(readOnly: true) {
            let key: [Binding] = [.text(id)]
            guard try !db.query("SELECT 1 FROM sessions WHERE id=?", key, map: { $0.int(0) }).isEmpty
            else { throw RecordingError("这轮专注的应用明细已不可用") }
            return try readTimeline(key)
        }
    }

    private func readTimeline(_ key: [Binding]) throws -> (segments: [RecordingSegment], reminders: [ShownReminder]) {
        let segments = try db.query("SELECT segment FROM segments WHERE round_id=? ORDER BY start_second", key) {
            try decoder.decode(RecordingSegment.self, from: Data($0.string(0).utf8))
        }
        let reminders = try db.query("SELECT id,source,shown_at,second FROM reminders WHERE round_id=? ORDER BY second,shown_at,id", key) {
            ShownReminder(id: $0.string(0), source: $0.string(1), at: $0.double(2), second: $0.int(3))
        }
        return (segments, reminders)
    }

    public func openRound(id: String, sessionID: String, phaseIndex: Int, taskID: String?, start: Double,
                          now: Double, duration: Double, rules: RecordingRules) throws -> RoundRecording {
        try db.write("""
            INSERT INTO sessions (id,session_id,phase_index,task_id,started_at,updated_at,planned_seconds,status,rules)
            VALUES (?,?,?,?,?,?,?,'running',?) ON CONFLICT(id) DO UPDATE SET
            task_id=COALESCE(excluded.task_id,task_id),status='running' WHERE sessions.status!='ended'
            """, [.text(id), .text(sessionID), .integer(phaseIndex), .optional(taskID), .real(start),
                  .real(now), .real(duration), .text(try json(rules))])
        return try recording(id)
    }

    public func attachTask(_ taskID: String, to roundID: String) throws {
        try db.write("UPDATE sessions SET task_id=? WHERE id=?", [.text(taskID), .text(roundID)])
    }

    private func save(_ segment: RecordingSegment, to id: String) throws {
        try db.write("""
            INSERT INTO segments(round_id,id,start_second,segment) VALUES(?,?,?,?)
            ON CONFLICT(round_id,id) DO UPDATE SET segment=excluded.segment
            """, [.text(id), .text(segment.id), .integer(segment.startSecond), .text(try json(segment))])
    }

    /// A feature and its live decisions are visible together, including to a concurrent replay.
    public func append(_ tick: FeatureTick, segments: [RecordingSegment], to id: String) throws -> Bool {
        try db.transaction {
            let inserted = try db.write("""
                INSERT INTO features_1hz(round_id,second,feature) VALUES(?,?,?)
                ON CONFLICT(round_id,second) DO NOTHING
                """, [.text(id), .integer(tick.second), .text(try json(tick))])
            guard inserted == 1 else { return false }
            for segment in segments { try save(segment, to: id) }
            try db.write("""
                UPDATE sessions SET covered_seconds=MAX(covered_seconds,?),updated_at=?,status='running' WHERE id=?
                """, [.integer(tick.second + 1), .real(tick.observedAt), .text(id)])
            return true
        }
    }

    public func close(_ id: String, status: String, at time: Double, coveredSeconds: Int, gap: RecordingSegment?) throws {
        try db.transaction {
            if let gap { try save(gap, to: id) }
            try db.write("UPDATE sessions SET covered_seconds=MAX(covered_seconds,?),updated_at=?,status=? WHERE id=?",
                         [.integer(coveredSeconds), .real(time), .text(status), .text(id)])
        }
    }

    public func rememberReminder(roundID: String, id: String, source: String, at time: Double, second: Int) throws {
        try db.write("""
            INSERT INTO reminders(round_id,id,source,shown_at,second) VALUES(?,?,?,?,?)
            ON CONFLICT(round_id,id) DO NOTHING
            """, [.text(roundID), .text(id), .text(source), .real(time), .integer(second)])
    }

    public func label(roundID: String, segmentID: String, value: String) throws {
        guard ["focused", "distracted"].contains(value) else { throw RecordingError("标签应为 focused 或 distracted") }
        try db.write("""
            INSERT INTO labels(round_id,segment_id,value) VALUES(?,?,?)
            ON CONFLICT(round_id,segment_id) DO UPDATE SET value=excluded.value
            """, [.text(roundID), .text(segmentID), .text(value)])
    }

    public func recoverInterrupted() throws {
        try db.write("UPDATE sessions SET status='interrupted' WHERE status='running'")
    }

    /// The restored native plan proves that these phases elapsed while the recorder
    /// was down. Only extend unknown coverage, never synthesize foreground samples.
    public func finishInterrupted(sessionID: String, before index: Int) throws {
        let rounds = try db.query("""
            SELECT \(roundColumns) FROM sessions WHERE session_id=? AND phase_index<? AND status='interrupted'
            """, [.text(sessionID), .integer(index)], map: round)
        for info in rounds {
            let saved = try recording(info.id)
            let covered = Int(ceil(info.plannedSeconds))
            var engine = RecordingRuleEngine(rules: info.rules)
            for tick in saved.features { _ = engine.ingest(tick) }
            try close(info.id, status: "ended", at: info.updatedAt, coveredSeconds: covered,
                      gap: engine.gap(until: covered))
        }
    }

    public func prune(before time: Double) throws {
        try db.transaction {
            try db.write("DELETE FROM sessions WHERE updated_at < ? AND status != 'running'", [.real(time)])
            try db.write("DELETE FROM title_cache WHERE cached_at < ?", [.real(time)])
        }
    }
}
