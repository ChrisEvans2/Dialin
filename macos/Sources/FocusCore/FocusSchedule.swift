import Foundation

public struct FocusPhase: Codable {
    public let kind: String
    public let seconds: Double
    public init(kind: String, seconds: Double) { self.kind = kind; self.seconds = seconds }
}

/// Native deadline evaluation remains active when WebKit timers are throttled.
public struct FocusSchedule: Codable {
    public let running: Bool
    public let startedAt: Double?
    public let elapsed: Double
    public let phases: [FocusPhase]
    public let monitoring: Bool
    public let sessionId: String?
    public let taskId: String?
    public let subtaskId: String?
    public let sceneProfile: SceneProfile?

    public init(running: Bool, startedAt: Double?, elapsed: Double,
                phases: [FocusPhase], monitoring: Bool, sessionId: String? = nil, taskId: String? = nil,
                subtaskId: String? = nil, sceneProfile: SceneProfile? = nil) {
        self.running = running; self.startedAt = startedAt; self.elapsed = elapsed
        self.phases = phases; self.monitoring = monitoring
        self.sessionId = sessionId
        self.taskId = taskId
        self.subtaskId = subtaskId; self.sceneProfile = sceneProfile
    }
    public var isValid: Bool {
        elapsed.isFinite && elapsed >= 0 && elapsed <= 7200 &&
        (!running || (startedAt?.isFinite == true)) &&
        !phases.isEmpty && phases.count <= 9 &&
        phases.allSatisfy { ["focus", "break"].contains($0.kind) && $0.seconds.isFinite && $0.seconds > 0 } &&
        phases.reduce(0) { $0 + $1.seconds } <= 7200
    }
    public func position(at epochSeconds: Double) -> (index: Int, elapsed: Double)? {
        guard isValid, epochSeconds.isFinite else { return nil }
        var remaining = elapsed
        if running, let startedAt { remaining += max(0, epochSeconds - startedAt) }
        for (index, phase) in phases.enumerated() {
            if remaining < phase.seconds { return (index, remaining) }
            remaining -= phase.seconds
        }
        return nil
    }
    public func phase(at epochSeconds: Double) -> String? {
        guard running, let position = position(at: epochSeconds) else { return nil }
        return phases[position.index].kind
    }
    public func shouldMonitor(at epochSeconds: Double) -> Bool {
        monitoring && phase(at: epochSeconds) == "focus"
    }
}
