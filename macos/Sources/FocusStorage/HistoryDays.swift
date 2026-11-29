import Foundation

/// A phase may contribute active seconds to more than one local calendar day.
public struct HistoryRoundSlice: Encodable {
    public let id, sessionID: String
    public let taskID: String?
    public let phaseIndex: Int
    public fileprivate(set) var startedAt: Double // milliseconds for the web bridge
    public fileprivate(set) var seconds: Int
    public fileprivate(set) var ranges: [[Int]] // half-open active-second offsets in this phase
}

extension RecordingStore {
    public func historyRounds(calendar: Calendar = .current) throws -> [HistoryRoundSlice] {
        try db.transaction(readOnly: true) {
            var result: [HistoryRoundSlice] = []
            for round in try rounds() where round.coveredSeconds > 0 {
                if try fitsOneDay(round, calendar: calendar) {
                    result.append(HistoryRoundSlice(id: round.id, sessionID: round.sessionID, taskID: round.taskID, phaseIndex: round.phaseIndex,
                        startedAt: round.startedAt * 1000, seconds: round.coveredSeconds, ranges: [[0, round.coveredSeconds]]))
                } else {
                    result += try splitHistoryDays(round, calendar: calendar)
                }
            }
            return result.sorted { $0.startedAt > $1.startedAt }
        }
    }

    private func fitsOneDay(_ round: RecordedRound, calendar: Calendar) throws -> Bool {
        guard let day = calendar.dateInterval(of: .day, for: Date(timeIntervalSince1970: round.startedAt)) else { return false }
        // A recovered phase can end later than its last observation. System clock
        // adjustments can also move intermediate samples outside the nominal day.
        let lower = day.start.timeIntervalSince1970
        let upper = day.end.timeIntervalSince1970 - Double(round.coveredSeconds - 1)
        guard round.updatedAt >= lower, max(round.startedAt, round.updatedAt) < upper else { return false }
        return try db.query("""
            SELECT EXISTS(SELECT 1 FROM features_1hz WHERE round_id=?1 AND json_extract(feature,'$.observedAt') < ?2)
                OR EXISTS(SELECT 1 FROM features_1hz WHERE round_id=?1 AND json_extract(feature,'$.observedAt') >= ?3)
            """, [.text(round.id), .real(lower), .real(upper)]) { $0.int(0) == 0 }.first == true
    }

    // Pauses can advance wall time by hours without consuming an active second.
    private func splitHistoryDays(_ round: RecordedRound, calendar: Calendar) throws -> [HistoryRoundSlice] {
        let clocks = try db.query("""
            SELECT second,json_extract(feature,'$.observedAt') FROM features_1hz WHERE round_id=? ORDER BY second
            """, [.text(round.id)]) { (second: $0.int(0), time: $0.double(1)) }
        var days: [Date: HistoryRoundSlice] = [:]
        func add(_ from: Int, to end: Int, at time: Double) {
            var offset = from
            while offset < end {
                let epoch = time + Double(offset - from)
                guard let day = calendar.dateInterval(of: .day, for: Date(timeIntervalSince1970: epoch)) else { return }
                let limit = min(end, offset + max(1, Int(ceil(day.end.timeIntervalSince1970 - epoch))))
                var slice = days[day.start] ?? HistoryRoundSlice(id: round.id, sessionID: round.sessionID,
                    taskID: round.taskID, phaseIndex: round.phaseIndex, startedAt: epoch * 1000, seconds: 0, ranges: [])
                slice.startedAt = min(slice.startedAt, epoch * 1000)
                slice.seconds += limit - offset
                if slice.ranges.last?.last == offset { slice.ranges[slice.ranges.count - 1][1] = limit }
                else { slice.ranges.append([offset, limit]) }
                days[day.start] = slice
                offset = limit
            }
        }
        var offset = 0, nextTime = round.startedAt
        for tick in clocks {
            add(offset, to: tick.second, at: nextTime)
            add(tick.second, to: tick.second + 1, at: tick.time)
            offset = tick.second + 1
            nextTime = tick.time + 1
        }
        add(offset, to: round.coveredSeconds, at: nextTime)
        return Array(days.values)
    }
}
