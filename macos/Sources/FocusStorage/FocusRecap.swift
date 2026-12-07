import FocusCore
import Foundation

public enum FocusFeedback: String, Codable { case focused, distracted }

public struct RecapSegment: Encodable {
    public enum State: String, Encodable { case focused, distracted, away, unknown }

    public let id: String
    public let startSecond, endSecond: Int
    public let state: State
    public let budgetSeconds: Double
    public let label: FocusFeedback?
    public let suggested, canLabel: Bool
    public var appName: String?

    init(_ segment: RecordingSegment, label: FocusFeedback?) {
        id = segment.id
        startSecond = segment.startSecond
        endSecond = segment.endSecond
        budgetSeconds = segment.budgetSeconds
        self.label = segment.kind == .app ? label : nil
        appName = segment.appID
        canLabel = segment.kind == .app
        suggested = canLabel && (segment.proposedAtSecond != nil || budgetSeconds > 0 || segment.reason.hasPrefix("strong-"))
        switch (segment.kind, label) {
        case (.unknown, _): state = .unknown
        case (.away, _): state = .away
        case (.app, .focused): state = .focused
        case (.app, .distracted): state = .distracted
        case (.app, nil):
            if suggested { state = .distracted }
            else if ["user-allowed", "task-scenario", "related-title", "offscreen-idle"].contains(segment.reason) { state = .focused }
            else { state = .unknown }
        }
    }
}

public struct FocusRecap: Encodable {
    public let roundID: String
    public let seconds: Int
    public var segments: [RecapSegment]
}

extension RecordingStore {
    public func focusRecap(roundID: String) throws -> FocusRecap {
        try db.transaction(readOnly: true) {
            let key: [Binding] = [.text(roundID)]
            guard let round = try db.query("SELECT status,covered_seconds FROM sessions WHERE id=?", key,
                                           map: { ($0.string(0), $0.int(1)) }).first else {
                throw RecordingError("这轮专注没有可用记录")
            }
            guard round.0 == "ended" else { throw RecordingError("本轮记录尚未结束，请稍后重试") }
            let labels = try db.query("SELECT segment_id,value FROM labels WHERE round_id=?", key) {
                ($0.string(0), FocusFeedback(rawValue: $0.string(1)))
            }
            let byID = Dictionary(uniqueKeysWithValues: labels)
            let timeline = try readTimeline(key)
            return FocusRecap(roundID: roundID, seconds: round.1, segments: timeline.segments.map {
                RecapSegment($0, label: byID[$0.id] ?? nil)
            })
        }
    }

    /// User feedback is first-write-wins across every presentation and repeated bridge messages.
    public func saveFeedback(roundID: String, segmentID: String, value: FocusFeedback,
                             fromReminder: Bool = false) throws -> FocusFeedback {
        try db.transaction {
            let key: [Binding] = [.text(roundID), .text(segmentID)]
            let source = try db.query("""
                SELECT sessions.status, json_extract(segments.segment, '$.kind')
                FROM segments JOIN sessions ON sessions.id=segments.round_id
                WHERE segments.round_id=? AND segments.id=?
                """, key) { ($0.string(0), $0.string(1)) }.first
            guard let source, source.1 == RecordingSegment.Kind.app.rawValue,
                  source.0 == (fromReminder ? "running" : "ended") else {
                throw RecordingError("这个专注片段已不可标注")
            }
            try db.write("""
                INSERT INTO labels(round_id,segment_id,value) VALUES(?,?,?)
                ON CONFLICT(round_id,segment_id) DO NOTHING
                """, key + [.text(value.rawValue)])
            guard let raw = try db.query("SELECT value FROM labels WHERE round_id=? AND segment_id=?", key,
                                         map: { $0.string(0) }).first, let saved = FocusFeedback(rawValue: raw) else {
                throw RecordingError("反馈保存失败")
            }
            return saved
        }
    }
}
