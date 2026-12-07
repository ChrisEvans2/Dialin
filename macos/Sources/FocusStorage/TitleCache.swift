import CryptoKit
import FocusCore
import Foundation

public struct TitleCacheKey: Equatable {
    private let digest, endpoint, model, version: String
    private let privacy: TextPrivacy

    public init(theme: String, title: String, endpoint: String, model: String, version: String, privacy: TextPrivacy) {
        let text = SceneProfile.nameKey(theme) + "\u{1f}" + SceneProfile.nameKey(title)
        digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        self.endpoint = endpoint
        self.model = model
        self.version = version
        self.privacy = privacy
    }
    fileprivate var bindings: [Binding] { [digest, endpoint, model, version, privacy.rawValue].map(Binding.text) }
}

extension RecordingStore {
    static let titleSchema = """
        CREATE TABLE title_cache (
          digest TEXT NOT NULL, endpoint TEXT NOT NULL, model TEXT NOT NULL, prompt_version TEXT NOT NULL,
          privacy TEXT NOT NULL, verdict TEXT NOT NULL, cached_at REAL NOT NULL,
          PRIMARY KEY(digest,endpoint,model,prompt_version,privacy)
        ) WITHOUT ROWID;
        PRAGMA user_version=5;
        """

    public func titleVerdict(for key: TitleCacheKey, at time: Double) throws -> TitleVerdict? {
        let values = try db.query("""
            SELECT verdict FROM title_cache WHERE digest=? AND endpoint=? AND model=? AND prompt_version=?
            AND privacy=? AND cached_at>=?
            """, key.bindings + [.real(time - 30 * 86_400)]) { $0.string(0) }
        return values.first.flatMap(TitleVerdict.init(rawValue:))
    }

    public func saveTitleVerdict(_ verdict: TitleVerdict, for key: TitleCacheKey, at time: Double) throws {
        try db.write("""
            INSERT INTO title_cache VALUES(?,?,?,?,?,?,?) ON CONFLICT(digest,endpoint,model,prompt_version,privacy)
            DO UPDATE SET verdict=excluded.verdict,cached_at=excluded.cached_at
            """, key.bindings + [.text(verdict.rawValue), .real(time)])
    }
}
