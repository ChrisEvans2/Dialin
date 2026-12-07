import Foundation
import FocusCore
import FocusInference
import FocusStorage
import WebKit

private actor SmokeSceneModel: SceneInferenceProvider {
    private(set) var contexts = [[String]]()
    func generate(title: String, subtasks: [String]) async throws -> SceneProfile {
        contexts.append(subtasks)
        return SceneProfile(theme: "学习检索增强生成", confidence: 0.9, scenarios: [.preset(.video), .preset(.reading), .preset(.coding)])
    }
}

extension AppDelegate {
    @MainActor func checkSceneWorkflow(directory: String, require: (Bool, String) throws -> Void) async throws {
        let model = SmokeSceneModel()
        scenes.useSmokeProvider(model)
        func js(_ expression: String) async throws { _ = try await webView.evaluateJavaScript(expression) }
        func waitFor(_ predicate: () async throws -> Bool) async throws -> Bool {
            for _ in 0..<100 {
                if try await predicate() { return true }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        func fill(_ selector: String, _ value: String) async throws {
            try await js("""
                (() => {
                    const input = document.querySelector('\(selector)');
                    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(input),'value').set.call(input,'\(value)');
                    input.dispatchEvent(new Event('input',{bubbles:true}));
                })()
                """)
        }
        try await js("document.querySelector('.monitor-status').click()")
        try await js("document.querySelector('[aria-label=\"摄像头专注提醒\"]').click()")
        try await js("document.querySelector('#settings-tab-desktop').click()")
        try await js("""
            document.querySelector('[aria-label="键鼠活动计数"]').click();
            document.querySelector('.desktop-settings summary').click();
            """)
        try await js("document.querySelector('[aria-label=\"桌面宠物提醒\"]').click()")
        try await fill(".activity-lists textarea", "com.focuson.fixture")
        try await js("document.querySelector('.activity-lists').requestSubmit(); document.querySelector('dialog').close()")
        try require(try await waitFor { self.manager.recording?.activityLists.allowed == ["com.focuson.fixture"] &&
            self.manager.recording?.coordinator.nextRules.strategy == .desktop }, "The bundled settings save an explicit list and the next desktop strategy")
        try await fill("#task-input", "学 RAG")
        try await js("document.querySelector('.start-button').click()")
        try require(try await waitFor { self.manager.schedule?.sceneProfile?.theme == "学习检索增强生成" &&
            self.manager.schedule?.sceneProfile?.scenarios.count == 3 && self.manager.schedule?.subtaskId == nil },
                    "Draft starts one task with three parallel scenes and no generated steps")
        guard let schedule = manager.schedule, let session = schedule.sessionId, let task = schedule.taskId,
              let initial = schedule.sceneProfile else { throw RecordingError("测试任务未进入原生时钟") }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("monitoring.sqlite3")
        let reader = try RecordingStore(url: url, readOnly: true)
        func recorded(_ test: (FeatureTick) -> Bool) throws -> Bool { try reader.recording(session + "#0").features.contains(where: test) }
        try require(try await waitFor { try recorded { $0.sceneProfile == initial && $0.activityMark == .allowed } },
                    "The initial profile and current explicit activity mark are sampled together")
        try await js("document.querySelector('.task-options-button').click()")
        try await js("document.querySelector('[aria-controls=task-steps]').click()")
        try await fill("[aria-label=\"添加子任务\"]", "检索参数实验")
        try await js("document.querySelector('.user-subtasks form').requestSubmit()")
        try require(try await waitFor {
            let contexts = await model.contexts
            return contexts.contains(["检索参数实验"]) && self.manager.schedule?.subtaskId != nil
        }, "Only the user-authored name becomes supplemental context")
        try await js("document.querySelector('.user-subtasks input[type=checkbox]').click()")
        try require(try await waitFor { self.manager.schedule?.running == true && self.manager.schedule?.sessionId == session &&
            self.manager.schedule?.subtaskId == nil && self.manager.schedule?.sceneProfile == initial },
                    "Checking the handwritten item preserves the full profile and timer")
        try await js("document.querySelector('[aria-controls=task-scene]').click()")
        try await js("document.querySelector('[aria-label=\"移除场景：看课程视频\"]').click()")
        try require(try await waitFor {
            try reader.scenePlan(forTaskID: task)?.scenarios.map(\.name) == ["阅读技术文档", "动手写代码"] &&
                recorded { $0.sceneProfile?.scenarios.count == 2 }
        }, "Removing one candidate is written to a later sample in the same SQLite round")
        try await js("""
            const select = document.querySelector('[aria-label="调整场景（可选）"]');
            select.value = '纸笔书写'; select.dispatchEvent(new Event('change',{bubbles:true})); true
            """)
        try require(try await waitFor {
            try recorded { $0.sceneProfile?.scenarios == [.preset(.paper)] } && self.manager.schedule?.sessionId == session
        }, "Manual scene selection takes effect immediately without restarting")
        try await fill("#task-input", "学 RAG")
        try await js("document.querySelector('.task-form').requestSubmit()")
        try require(try await waitFor {
            guard let other = try await self.webView.evaluateJavaScript(
                "JSON.parse(localStorage.getItem('focus-on.v1')).tasks[1]?.id ?? null") as? String else { return false }
            return try other != task && reader.scenePlan(forTaskID: other)?.scenarios == [.preset(.paper)]
        }, "Enter creates a distinct user task with the same-name preference")
        try require(await model.contexts.count == 2, "Subtask completion and repeated tasks did not create fresh model requests")
        try await js("document.querySelector('[aria-label=\"移除场景：纸笔书写\"]').click()")
        try require(try await waitFor {
            try reader.scenePreferences(title: "学 RAG").selection == [] && self.manager.schedule?.sceneProfile?.scenarios == []
        }, "An empty manual selection uses global rules")
        try await js("document.querySelector('.scene-resume').click()")
        try require(try await waitFor {
            try reader.scenePreferences(title: "学 RAG").selection == nil &&
                self.manager.schedule?.sceneProfile?.scenarios.map(\.name) == ["阅读技术文档", "动手写代码"] &&
                self.manager.schedule?.sessionId == session && self.manager.schedule?.running == true
        }, "Restoring automatic scenes keeps the timer and earlier exclusions")
        let host = "camera.example.test"
        scenes.cameraConsent.onActivity?(host)
        try require(try await waitFor {
            let banner = try await self.webView.evaluateJavaScript("document.querySelector('.camera-transfer')?.textContent ?? ''") as? String
            return banner?.contains(host) == true && self.menuBar.item.button?.title.contains(host) == true && self.window.title.contains(host)
        }, "The active camera destination appears in the window and menu bar")
        scenes.cameraConsent.onActivity?(nil)
        pause()
        let saved = try reader.recording(session + "#0")
        try require(saved.round.status == "paused" && saved.features.allSatisfy {
            $0.desktop?.inputStatus == .denied && $0.appID == "com.focuson.fixture" && $0.vision == nil
        }, "Denied input permission leaves foreground recording active until pause")
        try require(RecordingReplay.run(features: saved.features, rules: saved.round.rules, coveredSeconds: saved.round.coveredSeconds) == saved.segments,
                    "Independent replay matches the live decisions across task profile edits")
    }
}
