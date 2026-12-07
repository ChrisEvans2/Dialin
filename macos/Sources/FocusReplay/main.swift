import Foundation
import FocusCore
import FocusStorage

let usage = """
FocusReplay [--db PATH | --dev] list
FocusReplay [--db PATH | --dev] replay ROUND [--rule VERSION] [--app BUNDLE_ID] [--seconds N] [--switches N] [--features]
FocusReplay [--db PATH | --dev] label ROUND SEGMENT focused|distracted
"""

struct ReplayReport: Encodable {
    let roundID: String
    let rules: RecordingRules
    let coveredSeconds, sampleCount: Int
    let budgetSeconds: Double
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
    let windows: AttentionWindows?
    private enum Keys: String, CodingKey { case context, windows }
    func encode(to encoder: Encoder) throws {
        try tick.encode(to: encoder)
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encodeIfPresent(tick.desktop?.context(appID: tick.appID) ?? tick.appID, forKey: .context)
        try fields.encodeIfPresent(windows, forKey: .windows)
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
    var app: String?, seconds: Double?, version: String?, switches: Int?
    var includeFeatures = false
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
        case "--switches":
            guard let value = args.popFirst(), let n = Int(value), (2...20).contains(n) else { throw RecordingError(usage) }
            switches = n
        case "--features": includeFeatures = true
        default: throw RecordingError(usage)
        }
    }
    let selected = version ?? (app != nil && saved.version == RecordingRules.currentVersion ? RecordingRules.dwellVersion : saved.version)
    guard RecordingRules.supportedVersions.contains(selected) else { throw RecordingError("不支持规则版本 \(selected)") }
    let rules: RecordingRules
    if selected == RecordingRules.currentVersion {
        let duration = seconds ?? (saved.version == selected ? saved.dwellSeconds : 30)
        guard app == nil, (15...30).contains(duration), duration.rounded() == duration else { throw RecordingError(usage) }
        rules = RecordingRules(strongSeconds: Int(duration), switchThreshold: switches ?? saved.switchThreshold ?? 4, strategy: saved.strategy)
    } else {
        guard switches == nil else { throw RecordingError(usage) }
        rules = RecordingRules(watchedApp: app ?? (saved.watchedApp.isEmpty ? "com.apple.finder" : saved.watchedApp),
                               dwellSeconds: seconds ?? saved.dwellSeconds, strategy: saved.strategy, version: selected)
    }
    var features: [ReplayFeature] = []
    let segments = RecordingReplay.run(features: recording.features, rules: rules, coveredSeconds: recording.round.coveredSeconds,
                                      onTick: includeFeatures ? { features.append(ReplayFeature(tick: $0, windows: $1)) } : nil)
    try printJSON(ReplayReport(roundID: id, rules: rules, coveredSeconds: recording.round.coveredSeconds,
                               sampleCount: recording.features.count, budgetSeconds: segments.reduce(0) { $0 + $1.budgetSeconds },
                               matchesLive: rules == saved ? segments == recording.segments : nil,
                               segments: segments, shownReminders: recording.reminders, labels: recording.labels,
                               sceneChanges: includeFeatures ? recording.sceneChanges : nil,
                               features: includeFeatures ? features : nil))
}

do { try run(Array(CommandLine.arguments.dropFirst())) }
catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
