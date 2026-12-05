import Foundation
import FocusCore

public struct SceneChange: Codable, Equatable {
    public let sequence, second: Int
    public let effectiveAt: Double
    public let taskID: String?
    public let profile: SceneProfile?
}

extension RecordingStore {
    static let sceneHistorySchema = """
        CREATE TABLE round_scene_changes (
          round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
          sequence INTEGER NOT NULL, second INTEGER NOT NULL, effective_at REAL NOT NULL, task_id TEXT, profile TEXT,
          PRIMARY KEY(round_id,sequence)
        ) WITHOUT ROWID;
        PRAGMA user_version=4;
        """

    /// Preserve changes between two 1 Hz samples, including several corrections in the same second.
    public func recordSceneChange(in round: String, second: Int, at time: Double, taskID: String?, profile: SceneProfile?) throws {
        let json = try profile.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try db.write("""
            INSERT INTO round_scene_changes(round_id,sequence,second,effective_at,task_id,profile)
            SELECT ?,COALESCE(MAX(sequence),-1)+1,?,?,?,? FROM round_scene_changes WHERE round_id=?
            """, [.text(round), .integer(second), .real(time), taskID.map(Binding.text) ?? .null,
                  json.map(Binding.text) ?? .null, .text(round)])
    }
    func sceneChanges(in round: String) throws -> [SceneChange] {
        guard hasSceneHistory else { return [] }
        return try db.query("""
            SELECT sequence,second,effective_at,task_id,profile FROM round_scene_changes WHERE round_id=? ORDER BY sequence
            """, [.text(round)]) { row in
                let profile = try row.optional(4).map { try JSONDecoder().decode(SceneProfile.self, from: Data($0.utf8)) }
                return SceneChange(sequence: row.int(0), second: row.int(1), effectiveAt: row.double(2), taskID: row.optional(3), profile: profile)
            }
    }
}
