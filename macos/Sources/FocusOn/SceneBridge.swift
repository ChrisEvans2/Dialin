import Foundation
import FocusCore
import FocusInference
import FocusRecording
import FocusSignals
import FocusVision

@MainActor final class SceneBridge {
    private let manager: FocusSessionManager
    private let planner: ScenePlanner?
    private let defaults: UserDefaults
    private let smoke: Bool
    private let emit: (String, [String: Any]) -> Void
    let cameraConsent = CameraUploadConsent()
    private var textClient: OpenAISceneClient?
    private var privacy = TextPrivacy.standard
    private var cameraToken = UUID().uuidString
    private var revision = 0
    private var statuses: [String: String] = [:]
    private var options = DesktopOptions()

    init(manager: FocusSessionManager, smoke: Bool, emit: @escaping (String, [String: Any]) -> Void) {
        self.manager = manager; self.smoke = smoke; self.emit = emit
        planner = manager.recording.map { ScenePlanner(store: $0.store) }
        defaults = smoke ? UserDefaults(suiteName: "com.focuson.smoke." + UUID().uuidString)! : .standard
        options.input = defaults.bool(forKey: "desktop.input")
        options.title = defaults.bool(forKey: "desktop.title")
        options.domain = defaults.bool(forKey: "desktop.domain")
        manager.recording?.desktop?.options = options
        manager.recording?.desktop?.onSample = { [weak self] features in
            guard let self else { return }
            let next = ["input": features.inputStatus.rawValue, "title": features.titleStatus.rawValue,
                        "domain": features.domainStatus.rawValue]
            if self.statuses != next { self.statuses = next; self.publish() }
        }
    }

    func reload() {
        let text = smoke ? nil : try? SemanticConfiguration.discover(use: .text)
        textClient = text.map { OpenAISceneClient(configuration: $0) }
        privacy = defaults.string(forKey: "scene.privacy").flatMap(TextPrivacy.init(rawValue:))
            ?? (text?.isLoopback == true ? .enhanced : .standard)
        resetPlanner()
        var vision: SemanticConfiguration?
        var message = "未找到可用的摄像头 AI 配置"
        if !smoke {
            do { vision = try SemanticConfiguration.discover() }
            catch { message = error.localizedDescription }
        }
        cameraToken = UUID().uuidString
        cameraConsent.configure(endpoint: vision?.endpoint, privacy: privacy)
        if let config = vision {
            if privacy != .local && defaults.string(forKey: "camera.approvedEndpoint") == config.endpoint.absoluteString {
                cameraConsent.setAuthorized(true, for: config.endpoint)
            } else { defaults.removeObject(forKey: "camera.approvedEndpoint") }
            let client = DeepSeekVisionClient(configuration: config, consent: cameraConsent)
            manager.configureSemantic(SemanticMonitor(analyzer: client, requestInterval: config.requestInterval))
        } else {
            defaults.removeObject(forKey: "camera.approvedEndpoint")
            manager.configureSemantic(nil, message: message)
        }
        if !cameraConsent.authorized { manager.disableSemantic() }
        publish()
    }

    private func resetPlanner() {
        revision += 1
        let config = textClient?.configuration
        planner?.configure(provider: textClient, endpoint: config?.endpoint.absoluteString ?? "local-rules",
                           model: config?.model ?? "presets", privacy: privacy)
    }
    func useSmokeProvider(_ provider: any SceneInferenceProvider) {
        guard smoke else { return }
        revision += 1
        planner?.configure(provider: provider, endpoint: "fixture", model: "fixture", privacy: privacy)
        publish()
    }
    func cancelRequests() { planner?.cancelAll() }

    func publish() {
        emit("focus-native-scene-settings", ["revision": revision, "privacy": privacy.rawValue,
             "textHost": textClient?.configuration.endpoint.host ?? "", "cameraHost": cameraConsent.endpoint?.host ?? "",
             "cameraToken": cameraToken, "cameraAuthorized": cameraConsent.authorized, "statuses": statuses,
             "desktop": ["input": options.input, "title": options.title, "domain": options.domain]])
    }

    func handle(_ command: String, body: [String: Any]) {
        switch command {
        case "setDesktopSignal":
            guard let source = body["source"] as? String, let enabled = body["enabled"] as? Bool else { return }
            switch source {
            case "input":
                if enabled && !options.input && !smoke { DesktopSignalCollector.requestInput() }
                options.input = enabled
            case "title":
                if enabled && !options.title && !smoke { DesktopSignalCollector.requestTitle() }
                options.title = enabled
            case "domain": options.domain = enabled
            default: return
            }
            defaults.set(enabled, forKey: "desktop." + source)
            manager.recording?.desktop?.options = options
            statuses[source] = enabled ? "pending" : "disabled"
            if !enabled { resetPlanner() }
            publish()
        case "setTextPrivacy":
            guard let raw = body["privacy"] as? String, let value = TextPrivacy(rawValue: raw) else { return }
            defaults.set(raw, forKey: "scene.privacy")
            cameraToken = UUID().uuidString
            privacy = value
            cameraConsent.configure(endpoint: cameraConsent.endpoint, privacy: value)
            if value == .local {
                defaults.removeObject(forKey: "camera.approvedEndpoint")
                manager.disableSemantic()
            }
            resetPlanner(); publish()
        case "setCameraConsent":
            guard let enabled = body["enabled"] as? Bool else { return }
            if !enabled { cameraToken = UUID().uuidString }
            if let target = cameraConsent.endpoint, !enabled || (body["token"] as? String == cameraToken) {
                cameraConsent.setAuthorized(enabled, for: target)
            }
            if cameraConsent.authorized { defaults.set(cameraConsent.endpoint?.absoluteString, forKey: "camera.approvedEndpoint") }
            else { defaults.removeObject(forKey: "camera.approvedEndpoint"); manager.disableSemantic() }
            publish()
        case "cancelScene":
            if let id = body["requestID"] as? String { planner?.cancel(requestID: id) }
        case "correctScene", "scenePlan":
            guard let id = body["requestID"] as? String, let task = body["taskID"] as? String,
                  let title = body["title"] as? String, SceneProfile.isText(title, limit: 160) else { return }
            let reply: ScenePlanner.Reply = { [weak self] plan, source in
                guard let data = try? JSONEncoder().encode(plan), let json = try? JSONSerialization.jsonObject(with: data) else { return }
                guard let self else { return }
                var detail: [String: Any] = ["requestID": id, "taskID": task, "source": source, "plan": json]
                if source != "storage-error", let preference = try? self.manager.recording?.store.scenePreferences(title: title),
                   let bytes = try? JSONEncoder().encode(preference) { detail["preference"] = try? JSONSerialization.jsonObject(with: bytes) }
                if source == "manual", let base = try? self.manager.recording?.store.scenePlan(forTaskID: task, applyingPreferences: false),
                   let bytes = try? JSONEncoder().encode(base) { detail["base"] = try? JSONSerialization.jsonObject(with: bytes) }
                self.emit("focus-native-scene", detail)
            }
            guard (body["revision"] as? Int ?? revision) == revision else { return }
            let subtasks = body["subtasks"] as? [String] ?? []
            guard subtasks.allSatisfy({ SceneProfile.isText($0, limit: 160) }) else { return }
            guard let planner else { reply(.local(title: title, subtasks: subtasks), "storage-error"); return }
            if command == "scenePlan" {
                planner.request(title: title, subtasks: subtasks, requestID: id, taskID: task,
                                generate: body["generate"] as? Bool ?? true, provisional: reply, reply: reply)
            } else {
                let correction: SceneCorrection
                switch body["action"] as? String {
                case "automatic": correction = .automatic
                case "remove", "select":
                    guard let name = body["name"] as? String, SceneProfile.isText(name, limit: 80) else { return }
                    correction = body["action"] as? String == "remove" ? .remove(name) : .select(name)
                default: return
                }
                var recovering: ScenePreferences?
                if let value = body["recovering"] {
                    guard let data = try? JSONSerialization.data(withJSONObject: value),
                          let previous = try? JSONDecoder().decode(ScenePreferences.self, from: data), previous.isValid else { return }
                    recovering = previous
                }
                planner.correct(title: title, subtasks: subtasks, taskID: task, correction: correction, recovering: recovering, reply: reply)
            }
        default: break
        }
    }
}
