import Foundation

public enum SceneMode: String, Codable, CaseIterable, Sendable {
    case coding, writing, reading, video, paper, meeting, general
}
public enum SceneScreen: String, Codable, Sendable { case screen, offscreen, mixed }
public enum InputCadence: String, Codable, Sendable { case low, intermittent, high }
public enum TextPrivacy: String, Codable, Sendable { case local, standard, enhanced }

public struct SceneCandidate: Codable, Equatable, Sendable {
    public let name: String
    public let focusSurface: SceneScreen
    public let allowedApps, allowedSites: [String]
    public let inputCadence: InputCadence
    public let headDownOK, staringOK: Bool

    enum CodingKeys: String, CodingKey, CaseIterable {
        case name, focusSurface = "focus_surface", allowedApps = "allowed_apps", allowedSites = "allowed_sites"
        case inputCadence = "input_cadence", headDownOK = "head_down_ok", staringOK = "staring_ok"
    }

    public init(name: String, focusSurface: SceneScreen, allowedApps: [String], allowedSites: [String],
                inputCadence: InputCadence, headDownOK: Bool, staringOK: Bool) {
        self.name = name; self.focusSurface = focusSurface; self.allowedApps = allowedApps; self.allowedSites = allowedSites
        self.inputCadence = inputCadence; self.headDownOK = headDownOK; self.staringOK = staringOK
    }

    public var isValid: Bool {
        SceneProfile.isText(name, limit: 80) && allowedApps.count <= 16 && allowedSites.count <= 16 &&
        allowedApps.allSatisfy { SceneProfile.isText($0, limit: 120) && !$0.contains("/") && !$0.contains(":") } &&
        allowedSites.allSatisfy(SceneProfile.isDomain)
    }

    public static func preset(_ mode: SceneMode) -> Self { SceneProfile.catalog.presets.first { $0.mode == mode }!.scenario }
}

public struct SceneProfile: Codable, Equatable, Sendable {
    public static let localRulesVersion = "scenario-rules-v3"
    public static let minimumConfidence = 0.65
    public var theme: String
    public var confidence: Double
    public var scenarios: [SceneCandidate]

    public var offscreenOnly: Bool {
        confidence >= Self.minimumConfidence && !scenarios.isEmpty && scenarios.allSatisfy { $0.focusSurface == .offscreen }
    }

    public init(theme: String, confidence: Double, scenarios: [SceneCandidate]) {
        self.theme = theme; self.confidence = confidence; self.scenarios = scenarios
    }

    public var isValid: Bool {
        Self.isText(theme, limit: 160) && (0...1).contains(confidence) && scenarios.count <= 4 &&
        scenarios.allSatisfy(\.isValid) && Set(scenarios.map { Self.nameKey($0.name) }).count == scenarios.count
    }

    public static func isText(_ value: String, limit: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.count <= limit &&
        value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public static func isDomain(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 253 else { return false }
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }

    public static func nameKey(_ title: String) -> String {
        title.precomposedStringWithCanonicalMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    struct Preset: Decodable {
        let mode: SceneMode, scenario: SceneCandidate
        let actions, keywords: [String]
    }
    struct Catalog: Decodable {
        let presets: [Preset], studyActions, technicalTopics: [String]
        let appNames: [String: String]
    }
    static let catalog: Catalog = {
        let url = Bundle.module.url(forResource: "scene-modes", withExtension: "json")!
        return try! JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }()

    public static func local(title: String, subtasks: [String] = []) -> Self {
        let terms = ([title] + subtasks).map(nameKey)
        var modes: [SceneMode] = []
        var explicit = false
        for term in terms {
            let actions = catalog.presets.filter { $0.actions.contains(where: term.contains) }
            let matched = actions.isEmpty ? catalog.presets.filter { $0.keywords.contains(where: term.contains) } : actions
            if !matched.isEmpty { explicit = true }
            let study = catalog.studyActions.contains(where: term.contains) && catalog.technicalTopics.contains(where: term.contains)
            let candidates = matched.isEmpty && study ? [SceneMode.video, .reading, .coding] : matched.map(\.mode)
            for mode in candidates where !modes.contains(mode) { modes.append(mode) }
        }
        return Self(theme: title, confidence: explicit ? 0.7 : 0.3, scenarios: modes.prefix(4).map(SceneCandidate.preset))
    }

    /// A positive match exempts this observation. Absence of a match leaves the global rule in charge.
    public func matches(appID: String?, appName: String? = nil, domain: String?) -> Bool {
        guard confidence >= Self.minimumConfidence else { return false }
        let app = appID?.lowercased()
        let names = [app, appName?.lowercased(), app.flatMap { Self.catalog.appNames[$0]?.lowercased() }].compactMap { $0 }
        let site = domain?.lowercased()
        let browser = app == "com.apple.safari" || app == "com.google.chrome"
        return scenarios.contains { candidate in
            if !candidate.allowedSites.isEmpty, let site {
                return candidate.allowedSites.contains { site == $0.lowercased() || site.hasSuffix("." + $0.lowercased()) }
            }
            if browser && !candidate.allowedSites.isEmpty { return false }
            return candidate.allowedApps.contains { names.contains($0.lowercased()) }
        }
    }
}

public enum SceneCorrection: Sendable { case remove(String), select(String), automatic }

public struct ScenePreferences: Codable, Equatable, Sendable {
    /// nil follows suggestions; an explicit selection has zero or one candidate.
    public var selection: [SceneCandidate]?
    public var removed: Set<String> = []
    public init() {}

    public var isValid: Bool {
        removed.allSatisfy { SceneProfile.isText($0, limit: 80) } &&
            (selection ?? []).count <= 1 && (selection ?? []).allSatisfy(\.isValid)
    }

    /// Fold in the last visible preference if its previous write failed or is still awaiting acknowledgement.
    public mutating func recover(_ previous: Self) {
        removed.formUnion(previous.removed)
        if let choice = previous.selection {
            selection = choice
            if let selected = choice.first { removed.remove(SceneProfile.nameKey(selected.name)) }
        } else if let selected = selection?.first, removed.contains(SceneProfile.nameKey(selected.name)) {
            selection = []
        }
    }

    public mutating func apply(_ action: SceneCorrection, to profile: SceneProfile) {
        switch action {
        case .automatic:
            selection = nil
        case .select(let name):
            let key = SceneProfile.nameKey(name)
            let choices = profile.scenarios + (selection ?? []) + SceneMode.allCases.map(SceneCandidate.preset)
            guard let choice = choices.first(where: { SceneProfile.nameKey($0.name) == key }) else { return }
            selection = [choice]; removed.remove(key)
        case .remove(let name):
            let key = SceneProfile.nameKey(name)
            if selection?.contains(where: { SceneProfile.nameKey($0.name) == key }) == true { selection = [] }
            removed.insert(key)
        }
    }

    public func applied(to profile: SceneProfile) -> SceneProfile {
        var result = profile
        if let selection {
            result.scenarios = selection
            result.confidence = selection.isEmpty ? 0 : 1
        } else if !removed.isEmpty {
            result.scenarios.removeAll { removed.contains(SceneProfile.nameKey($0.name)) }
            if result.scenarios.isEmpty { result.confidence = 0 }
        }
        return result
    }
}
