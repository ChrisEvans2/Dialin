import FocusCore
import FocusInference
import FocusRecording
import FocusStorage
import Foundation

// This fixture was written in the format shipped with phase 0. Using current
// encoders to construct it would conceal any new required Codable field.
private let phaseZero = #"""
    CREATE TABLE sessions (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, phase_index INTEGER NOT NULL,
      task_id TEXT, started_at REAL NOT NULL, updated_at REAL NOT NULL, planned_seconds REAL NOT NULL,
      covered_seconds INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL, rules TEXT NOT NULL,
      UNIQUE(session_id, phase_index));
    CREATE TABLE features_1hz (round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
      second INTEGER NOT NULL, feature TEXT NOT NULL, PRIMARY KEY(round_id,second)) WITHOUT ROWID;
    CREATE TABLE segments (round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
      id TEXT NOT NULL, start_second INTEGER NOT NULL, segment TEXT NOT NULL, PRIMARY KEY(round_id,id)) WITHOUT ROWID;
    CREATE TABLE reminders (round_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, id TEXT NOT NULL,
      source TEXT NOT NULL, shown_at REAL NOT NULL, second INTEGER NOT NULL, PRIMARY KEY(round_id,id)) WITHOUT ROWID;
    CREATE TABLE labels (round_id TEXT NOT NULL, segment_id TEXT NOT NULL,
      value TEXT NOT NULL CHECK(value IN ('focused','distracted')), PRIMARY KEY(round_id,segment_id),
      FOREIGN KEY(round_id,segment_id) REFERENCES segments(round_id,id) ON DELETE CASCADE) WITHOUT ROWID;
    INSERT INTO sessions VALUES('old#0','old',0,'old-task',100,101,1,1,'ended',
      '{"version":"app-dwell-v1","scene":"global","watchedApp":"example.editor","dwellSeconds":30,"strategy":"legacy"}');
    INSERT INTO features_1hz VALUES('old#0',0,
      '{"second":0,"observedAt":100,"uptime":99,"appID":"example.editor","breakBefore":true}');
    INSERT INTO segments VALUES('old#0','s0',0,
      '{"id":"s0","startSecond":0,"endSecond":1,"kind":"app","appID":"example.editor","reason":"watched-app"}');
    INSERT INTO labels VALUES('old#0','s0','focused');
    PRAGMA user_version=1;
    """#

func checkLegacyDatabase() throws {
    try withTemporaryDatabase { database in
        try executeTestSQL(phaseZero, at: database)
        // Replay and history may open the user's old database before the app migrates it.
        for readOnly in [true, false, false, true] {
            let store = try RecordingStore(url: database, readOnly: readOnly)
            let record = try store.recording("old#0")
            try require(record.round.taskID == "old-task" && record.features.map(\.appID) == ["example.editor"],
                        "An old task or feature disappeared when reopening the database")
            let old = record.features.first
            try require(old?.desktop == nil && old?.subtaskId == nil && old?.sceneProfile == nil,
                        "An old recording acquired a fabricated desktop sample, subtask or profile")
            try require(record.labels.map(\.value) == ["focused"], "Migration lost a manual label")
            let replay = RecordingReplay.run(features: record.features, rules: record.round.rules,
                                             coveredSeconds: record.round.coveredSeconds)
            try require(replay == record.segments, "Legacy feature decoding changed the existing replay")
        }
        try executeTestSQL("SELECT 1 FROM scene_profiles LIMIT 1", at: database)
    }
}

// Original single-mode schema and wire payload. No current encoder participates in the migration fixture.
private let singleModeCache = #"""
    CREATE TABLE scene_profiles (
        name TEXT NOT NULL, endpoint TEXT NOT NULL, model TEXT NOT NULL, prompt_version TEXT NOT NULL,
        privacy TEXT NOT NULL, plan TEXT NOT NULL, PRIMARY KEY(name,endpoint,model,prompt_version,privacy)
    ) WITHOUT ROWID;
    CREATE TABLE task_scene_profiles (
        task_id TEXT PRIMARY KEY, name TEXT NOT NULL, endpoint TEXT NOT NULL, model TEXT NOT NULL,
        prompt_version TEXT NOT NULL, privacy TEXT NOT NULL,
        FOREIGN KEY(name,endpoint,model,prompt_version,privacy) REFERENCES scene_profiles
    ) WITHOUT ROWID;
    CREATE TABLE scene_corrections (name TEXT NOT NULL, subtask_id TEXT NOT NULL, mode TEXT NOT NULL,
        PRIMARY KEY(name,subtask_id)) WITHOUT ROWID;
    INSERT INTO scene_profiles VALUES('阅读 swift 文档','https://profiles.example.test','old-model','task-scene-v1','standard',
      '{"profile":{"theme":"Swift","confidence":0.95,"mode":"coding","screen":"screen","allowedApps":["org.example.Editor"],"allowedDomains":[],"inputRhythm":"active","allowsLookingDown":false,"allowsFixedGaze":true},"subtasks":[{"id":"model-step","title":"生成的步骤","profile":{"theme":"运行代码","confidence":0.8,"mode":"coding","screen":"screen","allowedApps":[],"allowedDomains":[],"inputRhythm":"active","allowsLookingDown":false,"allowsFixedGaze":true}}]}');
    INSERT INTO scene_profiles SELECT name,'local-rules','presets','rules-v2',privacy,plan FROM scene_profiles;
    INSERT INTO task_scene_profiles VALUES('older-model','阅读 swift 文档','https://profiles.example.test','old-model','task-scene-v1','standard');
    INSERT INTO task_scene_profiles VALUES('older-fallback','阅读 swift 文档','local-rules','presets','rules-v2','standard');
    INSERT INTO scene_corrections VALUES('阅读 swift 文档','model-step','paper');
    PRAGMA user_version=2;
    """#

@MainActor
func checkLocalRulesUpgrade() throws {
    try withTemporaryDatabase { database in
        try executeTestSQL(phaseZero + "\n" + singleModeCache, at: database)
        let store = try RecordingStore(url: database)
        let planner = ScenePlanner(store: store)
        let title = "阅读 Swift 文档"
        let endpoint = "https://profiles.example.test"
        planner.configure(provider: nil, endpoint: endpoint, model: "old-model", privacy: .standard)
        try require(OpenAISceneClient.promptVersion != "task-scene-v1" && SceneProfile.localRulesVersion != "rules-v2",
                    "A single-mode cache key was reused for the parallel-scenario schema")
        let reader = try RecordingStore(url: database, readOnly: true)
        for id in ["older-model", "older-fallback"] {
            try require(try reader.scenePlan(forTaskID: id) == nil, "An old task link exposed a single-mode cache")
            var current: SceneProfile?, source: String?
            planner.request(title: title, requestID: "restore-" + id, taskID: id, generate: false) { current = $0; source = $1 }
            try require(try source == "local" && current?.scenarios.contains(.preset(.reading)) == true &&
                        current?.scenarios.contains(.preset(.paper)) == false && reader.scenePlan(forTaskID: id) == current,
                        "Old model data or a removed generated step replaced a fresh task profile")
        }
        let key = SceneCacheKey(title: title, endpoint: "local-rules", model: "presets",
                                promptVersion: SceneProfile.localRulesVersion, privacy: .standard)
        try require(try reader.scenePlan(for: key)?.scenarios.contains(.preset(.reading)) == true,
                    "Rebuilding an old task did not associate its new local-rule version")
        try require(try reader.recording("old#0").labels.map(\.value) == ["focused"],
                    "Invalidating old single-mode caches touched recorded labels")
    }
}
