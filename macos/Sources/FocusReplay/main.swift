import Foundation
import FocusCore
import FocusStorage

let usage = """
FocusReplay [--db PATH | --dev] list
FocusReplay [--db PATH | --dev] replay ROUND [--rule VERSION] [--app BUNDLE_ID] [--seconds N] [--features]
FocusReplay [--db PATH | --dev] label ROUND SEGMENT focused|distracted
"""

struct ReplayReport: Encodable {
    let roundID: String
    let rules: RecordingRules
    let coveredSeconds, sampleCount, budgetSeconds: Int
    let matchesLive: Bool?
    let segments: [RecordingSegment]
    let shownReminders: [ShownReminder]
    let labels: [SegmentLabel]
    let sceneChanges: [SceneChange]?
    let features: [ReplayFeature]?
}

/// Preserve the original feature fields and expose the context selected by the desktop fallback.
struct ReplayFeature: Encodable {
    let tick: FeatureTick
    private enum Keys: String, CodingKey { case context }
    func encode(to encoder: Encoder) throws {
        try tick.encode(to: encoder)
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encodeIfPresent(tick.desktop?.context(appID: tick.appID) ?? tick.appID, forKey: .context)
    }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func run(_ input: [String]) throws {
    var args = input[...]
    var url = RecordingStore.defaultURL()
    if args.first == "--help" || args.first == "-h" { print(usage); return }
    if args.first == "--db" {
        args = args.dropFirst()
        guard let path = args.popFirst(), !path.isEmpty else { throw RecordingError(usage) }
        url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    } else if args.first == "--dev" {
        args = args.dropFirst()
        url = RecordingStore.defaultURL(development: true)
    }
    guard let command = args.popFirst(), ["list", "replay", "label"].contains(command) else { throw RecordingError(usage) }
    guard FileManager.default.fileExists(atPath: url.path) else { throw RecordingError("找不到数据库 \(url.path)") }
    let store = try RecordingStore(url: url, readOnly: command != "label")
    if command == "list" {
        guard args.isEmpty else { throw RecordingError(usage) }
        try printJSON(store.rounds())
        return
    }
    guard let id = args.popFirst() else { throw RecordingError(usage) }
    if command == "label" {
        guard let segment = args.popFirst(), let value = args.popFirst(), args.isEmpty else { throw RecordingError(usage) }
        try store.label(roundID: id, segmentID: segment, value: value)
        try printJSON(["roundID": id, "segmentID": segment, "value": value])
        return
    }
    let recording = try store.recording(id)
    let saved = recording.round.rules
    var app = saved.watchedApp, seconds = saved.dwellSeconds, version = saved.version, includeFeatures = false
    while let option = args.popFirst() {
        switch option {
        case "--rule":
            guard let value = args.popFirst() else { throw RecordingError(usage) }
            version = value
        case "--app":
            guard let value = args.popFirst(), !value.isEmpty else { throw RecordingError(usage) }
            app = value
        case "--seconds":
            guard let value = args.popFirst(), let n = Double(value), (1...7200).contains(n) else { throw RecordingError(usage) }
            seconds = n
        case "--features": includeFeatures = true
        default: throw RecordingError(usage)
        }
    }
    guard RecordingRules.supportedVersions.contains(version) else { throw RecordingError("不支持规则版本 \(version)") }
    let rules = RecordingRules(watchedApp: app, dwellSeconds: seconds, strategy: saved.strategy, version: version)
    let segments = RecordingReplay.run(features: recording.features, rules: rules, coveredSeconds: recording.round.coveredSeconds)
    try printJSON(ReplayReport(roundID: id, rules: rules, coveredSeconds: recording.round.coveredSeconds,
                               sampleCount: recording.features.count, budgetSeconds: 0,
                               matchesLive: rules == saved ? segments == recording.segments : nil,
                               segments: segments, shownReminders: recording.reminders, labels: recording.labels,
                               sceneChanges: includeFeatures ? recording.sceneChanges : nil,
                               features: includeFeatures ? recording.features.map(ReplayFeature.init) : nil))
}

do { try run(Array(CommandLine.arguments.dropFirst())) }
catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
