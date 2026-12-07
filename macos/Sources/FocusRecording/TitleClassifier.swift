import FocusCore
import FocusInference
import FocusSignals
import FocusStorage
import Foundation

/// Owned by the native recording loop. A missing result lets the same tick use the local policy.
@MainActor public final class TitleClassifier {
    private struct Context: Equatable {
        let sessionID, taskID, theme, title: String
    }
    private let store: RecordingStore
    private let minimumInterval: Double
    private var provider: (any TitleInferenceProvider)?
    private var endpoint = "", model = ""
    private var privacy = TextPrivacy.standard
    private var context: Context?
    private var pending: Task<Void, Never>?
    private var verdict: TitleVerdict?
    private var unsavedKey: TitleCacheKey?
    private var effectiveAt: Double?
    private var lastRequestAt: Double?
    private var failedAt: Double?

    public init(store: RecordingStore, minimumInterval: Double = 5) {
        self.store = store
        self.minimumInterval = minimumInterval
    }

    public func configure(provider: (any TitleInferenceProvider)?, endpoint: String, model: String, privacy: TextPrivacy) {
        cancel()
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.privacy = privacy
        lastRequestAt = nil
    }

    public func cancel() {
        pending?.cancel()
        pending = nil
        context = nil
        verdict = nil
        unsavedKey = nil
        effectiveAt = nil
        failedAt = nil
    }

    public func classify(schedule: FocusSchedule, appID: String?, desktop: DesktopFeatures?, lists: ActivityLists,
                         at time: Double) -> TitleAssessment? {
        guard privacy == .enhanced, let provider, let appID, let desktop, desktop.titleStatus == .available,
              let sessionID = schedule.sessionId, let taskID = schedule.taskId, schedule.phase(at: time) == "focus",
              let profile = schedule.sceneProfile, profile.confidence >= SceneProfile.minimumConfidence, profile.isValid, !profile.offscreenOnly,
              lists.mark(appID: appID, domain: desktop.availableDomain) == nil else { cancel(); return nil }
        var candidate = desktop.windowTitle
        if !(lists.allowed.isEmpty && lists.blocked.isEmpty), DesktopPrivacy.isBrowser(appID) {
            // Independent AX and domain reads can straddle a tab switch, even with equal timestamps.
            candidate = desktop.availableDomain == nil ? nil : desktop.browserTabTitle
        }
        guard let title = DesktopPrivacy.title(candidate, appID: appID) else { cancel(); return nil }

        let next = Context(sessionID: sessionID, taskID: taskID, theme: profile.theme, title: title)
        if context != next {
            cancel()
            context = next
            let key = cacheKey(next)
            verdict = try? store.titleVerdict(for: key, at: time)
        }
        if let verdict {
            // Recheck the active task, permissions and both sources before accepting a reply into the cache.
            if let key = unsavedKey {
                do { try store.saveTitleVerdict(verdict, for: key, at: time); unsavedKey = nil }
                catch { /* A later eligible sample can retry a busy database. */ }
            }
            let firstUse = effectiveAt ?? time
            effectiveAt = firstUse
            return TitleAssessment(verdict: verdict, effectiveAt: firstUse)
        }
        guard pending == nil,
              !recent(lastRequestAt, at: time, within: minimumInterval),
              !recent(failedAt, at: time, within: 30) else { return nil }
        lastRequestAt = time
        let key = cacheKey(next)
        pending = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = try? await provider.classify(theme: next.theme, title: next.title)
            guard !Task.isCancelled, let self, self.context == next else { return }
            self.pending = nil
            if let result {
                self.verdict = result
                self.unsavedKey = key
            } else { self.failedAt = time }
        }
        return nil
    }

    private func cacheKey(_ context: Context) -> TitleCacheKey {
        TitleCacheKey(theme: context.theme, title: context.title, endpoint: endpoint, model: model,
                      version: OpenAISceneClient.titlePromptVersion, privacy: privacy)
    }

    private func recent(_ previous: Double?, at time: Double, within interval: Double) -> Bool {
        guard let previous else { return false }
        return time >= previous && time - previous < interval
    }
}
