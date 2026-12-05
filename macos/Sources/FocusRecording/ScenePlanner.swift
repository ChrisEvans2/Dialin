import FocusCore
import FocusStorage
import FocusInference
import Foundation

@MainActor public final class ScenePlanner {
    public typealias Reply = (SceneProfile, String) -> Void
    private typealias Delivery = (SceneProfile, String, SceneCacheKey) -> Void
    private final class Pending {
        var replies: [String: Delivery] = [:]
        var task: Task<Void, Never>?
    }
    private let store: RecordingStore
    private var provider: (any SceneInferenceProvider)?
    private var endpoint = "local-rules", model = "presets"
    public private(set) var privacy = TextPrivacy.standard
    private var pending: [SceneCacheKey: Pending] = [:]

    public init(store: RecordingStore) { self.store = store }
    public func configure(provider: (any SceneInferenceProvider)?, endpoint: String, model: String, privacy: TextPrivacy) {
        cancelAll()
        self.provider = provider; self.endpoint = endpoint; self.model = model; self.privacy = privacy
    }
    public func cancelAll() {
        for work in pending.values { work.task?.cancel() }
        pending.removeAll()
    }
    public func cancel(requestID: String) {
        guard let (key, work) = pending.first(where: { $0.value.replies[requestID] != nil }) else { return }
        work.replies.removeValue(forKey: requestID)
        if work.replies.isEmpty { work.task?.cancel(); pending.removeValue(forKey: key) }
    }

    private func key(_ title: String, _ subtasks: [String]) -> SceneCacheKey {
        SceneCacheKey(title: title, subtasks: subtasks, endpoint: endpoint, model: model, promptVersion: OpenAISceneClient.promptVersion, privacy: privacy)
    }
    private func localKey(_ title: String, _ subtasks: [String]) -> SceneCacheKey {
        SceneCacheKey(title: title, subtasks: subtasks, endpoint: "local-rules", model: "presets",
                      promptVersion: SceneProfile.localRulesVersion, privacy: privacy)
    }
    private func uncertainKey(_ title: String, _ subtasks: [String]) -> SceneCacheKey {
        SceneCacheKey(title: title, subtasks: subtasks, endpoint: endpoint, model: model,
                      promptVersion: OpenAISceneClient.promptVersion + "-fallback-" + SceneProfile.localRulesVersion, privacy: privacy)
    }
    private func local(_ title: String, _ subtasks: [String]) throws -> SceneProfile {
        let key = localKey(title, subtasks)
        if let cached = try store.scenePlan(for: key) { return cached }
        let profile = SceneProfile.local(title: title, subtasks: subtasks)
        try store.saveScene(profile, for: key)
        return profile
    }

    public func request(title: String, subtasks: [String] = [], requestID: String, taskID: String? = nil,
                        generate: Bool = true, provisional: Reply? = nil, reply: @escaping Reply) {
        cancel(requestID: requestID)
        let key = key(title, subtasks)
        let deliver: Delivery = { [store] profile, source, selectedKey in
            do {
                if let taskID { try store.linkScene(selectedKey, to: taskID) }
                let preference = try store.scenePreferences(title: title)
                let status = source == "storage-error" || preference == ScenePreferences() ? source : "manual"
                reply(preference.applied(to: profile), status)
            } catch { reply(profile, "storage-error") }
        }
        do {
            if let cached = try store.scenePlan(for: key) { deliver(cached, "model", key); return }
            let lowKey = uncertainKey(title, subtasks)
            let priorLow = try store.scenePlan(for: lowKey)
            let fallback = try priorLow ?? local(title, subtasks)
            let fallbackKey = priorLow == nil ? localKey(title, subtasks) : lowKey
            let fallbackSource = priorLow == nil ? "local" : "uncertain"
            let preference = try store.scenePreferences(title: title)
            guard preference.selection == nil, let provider, generate else { deliver(fallback, fallbackSource, fallbackKey); return }
            provisional?(preference.applied(to: fallback), "pending")
            if let work = pending[key] { work.replies[requestID] = deliver; return }
            let work = Pending()
            work.replies[requestID] = deliver
            pending[key] = work
            let privateContext = privacy == .local && !subtasks.isEmpty
            work.task = Task { [weak self, weak work] in
                let result = try? await provider.generate(title: title, subtasks: privateContext ? [] : subtasks)
                guard !Task.isCancelled, let self, let work, self.pending[key] === work else { return }
                self.pending.removeValue(forKey: key)
                var selected = fallback, source = fallbackSource, selectedKey = fallbackKey
                if var result, result.isValid, (2...4).contains(result.scenarios.count) {
                    do {
                        if privateContext {
                            let hints = subtasks.flatMap { SceneProfile.local(title: $0).scenarios }
                            var names = Set<String>()
                            result.scenarios = Array((hints + result.scenarios).filter { names.insert(SceneProfile.nameKey($0.name)).inserted }.prefix(4))
                        }
                        // Keep uncertain suggestions visible. The matcher applies global rules below its threshold.
                        let confident = result.confidence >= SceneProfile.minimumConfidence
                        let resultKey = confident ? key : lowKey
                        try self.store.saveScene(result, for: resultKey)
                        selected = result; selectedKey = resultKey; source = confident ? "model" : "uncertain"
                    } catch { source = "storage-error" }
                }
                for subscriber in work.replies.values { subscriber(selected, source, selectedKey) }
            }
        } catch { reply(SceneProfile.local(title: title, subtasks: subtasks), "storage-error") }
    }

    public func correct(title: String, subtasks: [String] = [], taskID: String? = nil, correction: SceneCorrection, recovering: ScenePreferences? = nil, reply: Reply) {
        do {
            let key = key(title, subtasks)
            let cached = try store.scenePlan(for: key)
            let lowKey = uncertainKey(title, subtasks)
            let low = try cached == nil ? store.scenePlan(for: lowKey) : nil
            let base = try cached ?? low ?? local(title, subtasks)
            let selectedKey = cached != nil ? key : low != nil ? lowKey : localKey(title, subtasks)
            reply(try store.correctScene(title: title, profile: base, correction: correction, key: selectedKey, taskID: taskID, recovering: recovering), "manual")
        } catch { reply(SceneProfile.local(title: title, subtasks: subtasks), "storage-error") }
    }
}
