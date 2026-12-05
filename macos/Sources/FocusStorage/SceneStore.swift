import Foundation
import CryptoKit
import FocusCore

public struct SceneCacheKey: Hashable {
    public let name, endpoint, model, promptVersion: String
    public let privacy: TextPrivacy
    public init(title: String, subtasks: [String] = [], endpoint: String, model: String, promptVersion: String, privacy: TextPrivacy) {
        let base = SceneProfile.nameKey(title)
        let context = Set(subtasks.map(SceneProfile.nameKey)).sorted()
        if context.isEmpty { name = base }
        else {
            let digest = SHA256.hash(data: Data(context.joined(separator: "\u{1f}").utf8))
            name = base + "\u{1f}" + digest.map { String(format: "%02x", $0) }.joined()
        }
        self.endpoint = endpoint; self.model = model; self.promptVersion = promptVersion; self.privacy = privacy
    }
    fileprivate var bindings: [Binding] {
        [name, endpoint, model, promptVersion, privacy.rawValue].map(Binding.text)
    }
}

extension RecordingStore {
    static let sceneSchema = """
        CREATE TABLE scene_profiles (
          name TEXT NOT NULL, endpoint TEXT NOT NULL, model TEXT NOT NULL, prompt_version TEXT NOT NULL,
          privacy TEXT NOT NULL, plan TEXT NOT NULL,
          PRIMARY KEY(name,endpoint,model,prompt_version,privacy)
        ) WITHOUT ROWID;
        CREATE TABLE task_scene_profiles (
          task_id TEXT PRIMARY KEY, name TEXT NOT NULL, endpoint TEXT NOT NULL, model TEXT NOT NULL,
          prompt_version TEXT NOT NULL, privacy TEXT NOT NULL,
          FOREIGN KEY(name,endpoint,model,prompt_version,privacy) REFERENCES scene_profiles
        ) WITHOUT ROWID;
        CREATE TABLE scene_corrections (
          name TEXT NOT NULL, subtask_id TEXT NOT NULL, mode TEXT NOT NULL,
          PRIMARY KEY(name,subtask_id)
        ) WITHOUT ROWID;
        PRAGMA user_version=2;
        """

    static let scenarioSchema = """
        CREATE TABLE scene_preferences (name TEXT PRIMARY KEY, preference TEXT NOT NULL) WITHOUT ROWID;
        PRAGMA user_version=3;
        """

    public func scenePlan(for key: SceneCacheKey) throws -> SceneProfile? {
        try db.query("""
            SELECT plan FROM scene_profiles WHERE name=? AND endpoint=? AND model=? AND prompt_version=? AND privacy=?
            AND json_type(plan,'$.scenarios')='array'
            """, key.bindings) { try JSONDecoder().decode(SceneProfile.self, from: Data($0.string(0).utf8)) }.first
    }

    public func linkScene(_ key: SceneCacheKey, to taskID: String) throws {
        try db.write("""
            INSERT INTO task_scene_profiles VALUES(?,?,?,?,?,?)
            ON CONFLICT(task_id) DO UPDATE SET name=excluded.name,endpoint=excluded.endpoint,model=excluded.model,
            prompt_version=excluded.prompt_version,privacy=excluded.privacy
            """, [.text(taskID)] + key.bindings)
    }

    public func scenePlan(forTaskID taskID: String, applyingPreferences: Bool = true) throws -> SceneProfile? {
        try db.transaction(readOnly: true) {
            let row = try db.query("""
                SELECT name,plan FROM task_scene_profiles JOIN scene_profiles
                USING(name,endpoint,model,prompt_version,privacy)
                WHERE task_id=? AND json_type(plan,'$.scenarios')='array'
                """, [.text(taskID)]) { ($0.string(0), try JSONDecoder().decode(SceneProfile.self, from: Data($0.string(1).utf8))) }.first
            guard let (name, profile) = row else { return nil }
            if !applyingPreferences { return profile }
            let title = String(name.prefix { $0 != "\u{1f}" })
            return try scenePreferences(title: title).applied(to: profile)
        }
    }

    public func saveScene(_ profile: SceneProfile, for key: SceneCacheKey) throws {
        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        try db.write("""
            INSERT INTO scene_profiles VALUES (?,?,?,?,?,?)
            ON CONFLICT(name,endpoint,model,prompt_version,privacy) DO UPDATE SET plan=excluded.plan
            """, key.bindings + [.text(json)])
    }

    public func scenePreferences(title: String) throws -> ScenePreferences {
        try db.query("SELECT preference FROM scene_preferences WHERE name=?", [.text(SceneProfile.nameKey(title))]) {
            try JSONDecoder().decode(ScenePreferences.self, from: Data($0.string(0).utf8))
        }.first ?? ScenePreferences()
    }

    public func correctScene(title: String, profile: SceneProfile, correction: SceneCorrection,
                             key: SceneCacheKey, taskID: String?, recovering: ScenePreferences? = nil) throws -> SceneProfile {
        try db.transaction {
            var preferences = try scenePreferences(title: title)
            if let recovering { preferences.recover(recovering) }
            preferences.apply(correction, to: profile)
            let encoded = String(decoding: try JSONEncoder().encode(preferences), as: UTF8.self)
            try db.write("""
                INSERT INTO scene_preferences VALUES(?,?) ON CONFLICT(name) DO UPDATE SET preference=excluded.preference
                """, [.text(SceneProfile.nameKey(title)), .text(encoded)])
            if let taskID { try linkScene(key, to: taskID) }
            return preferences.applied(to: profile)
        }
    }
}
