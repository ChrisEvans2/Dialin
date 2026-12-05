import CoreGraphics
import Foundation
import FocusCore

public struct InputAccumulator {
    public enum Kind { case key, click, scroll }
    private var counts = InputActivity()
    private var lastEvent: Double?
    public init() {}

    public mutating func record(_ kind: Kind, at time: Double) {
        guard time.isFinite, lastEvent.map({ time >= $0 }) ?? true else { return }
        if let lastEvent { counts.lastInterval = time - lastEvent }
        lastEvent = time
        switch kind {
        case .key: counts.keys += 1
        case .click: counts.clicks += 1
        case .scroll: counts.scrolls += 1
        }
    }

    public mutating func take(at time: Double) -> InputActivity {
        counts.idleSeconds = lastEvent.map { max(0, time - $0) }
        defer { counts = InputActivity() }
        return counts
    }
}

/// Runs on the main run loop. The callback consumes only the event type and monotonic time.
final class InputMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var counts = InputAccumulator()
    private var interrupted = false

    func sample(enabled: Bool, at time: Double) -> (SignalStatus, InputActivity?) {
        guard enabled else { stop(); return (.disabled, nil) }
        guard CGPreflightListenEventAccess() else { stop(); return (.denied, nil) }
        if let tap, interrupted || !CGEvent.tapIsEnabled(tap: tap) {
            stop()
            return (.unavailable, nil)
        }
        if tap == nil {
            let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                    eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    let monitor = Unmanaged<InputMonitor>.fromOpaque(context).takeUnretainedValue()
                    let now = ProcessInfo.processInfo.systemUptime
                    switch type {
                    case .keyDown: monitor.counts.record(.key, at: now)
                    case .leftMouseDown, .rightMouseDown, .otherMouseDown: monitor.counts.record(.click, at: now)
                    case .scrollWheel: monitor.counts.record(.scroll, at: now)
                    case .tapDisabledByTimeout, .tapDisabledByUserInput: monitor.interrupted = true
                    default: break
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let tap else { return (.unavailable, nil) }
            source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            return (.pending, nil)
        }
        return (.available, counts.take(at: time))
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil; tap = nil; interrupted = false; counts = InputAccumulator()
    }
    deinit { stop() }
}
