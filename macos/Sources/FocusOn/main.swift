import AppKit
import WebKit
import FocusCore
import FocusStorage
import FocusSignals
import FocusVision

final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    let root: URL
    init(root: URL) { self.root = root.standardizedFileURL }
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == "app" else {
            urlSchemeTask.didFailWithError(URLError(.badURL)); return
        }
        let path = url.path == "/" ? "index.html" : String(url.path.dropFirst())
        let file = root.appendingPathComponent(path).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let types = ["html": "text/html", "js": "text/javascript", "css": "text/css", "svg": "image/svg+xml", "png": "image/png"]
        let response = URLResponse(url: url, mimeType: types[file.pathExtension] ?? "application/octet-stream",
                                   expectedContentLength: data.count, textEncodingName: "utf-8")
        urlSchemeTask.didReceive(response); urlSchemeTask.didReceive(data); urlSchemeTask.didFinish()
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    let manager = FocusSessionManager()
    private(set) var scenes: SceneBridge!
    let eyeDebug = EyeDebugController()
    let monitorDiagnostics = MonitorDiagnosticsController()
    private(set) var menuBar: MenuBarController!
    private var sleepObservers: [NSObjectProtocol] = []
    private var quitting = false
    private var cameraBridgeGeneration = 0
    private var smokeDirectory: String?
    private var recordingStatus = ["code": "idle", "message": "专注期间在本机记录前台应用标识"]
    private var historyReader: RecordingHistoryReader?
    private struct NativePause {
        let sessionID: String
        let atMilliseconds, elapsedSeconds: Double
        var detail: [String: Any] { ["sessionId": sessionID, "at": atMilliseconds] }

        func accepts(_ schedule: FocusSchedule) -> Bool {
            !schedule.running && (schedule.sessionId == nil ||
                (schedule.sessionId == sessionID && schedule.elapsed <= elapsedSeconds + 0.001))
        }
    }
    private var pendingWebPause: NativePause?

    func applicationDidFinishLaunching(_ notification: Notification) {
        fputs("Focus On: launching\n", stderr)
        NSApp.setActivationPolicy(.regular)
        if let index = CommandLine.arguments.firstIndex(of: "--smoke-test"), CommandLine.arguments.count > index + 1 {
            smokeDirectory = CommandLine.arguments[index + 1]
        }
        configureRecording()
        scenes = SceneBridge(manager: manager, smoke: smokeDirectory != nil) { [weak self] name, detail in self?.emit(name, detail: detail) }
        scenes.cameraConsent.onActivity = { [weak self] host in
            self?.window?.title = host.map { "正在发送摄像头画面 · " + $0 } ?? "Focus On · 专注时刻"
            self?.menuBar?.uploadHost = host
            self?.emit("focus-native-camera-transfer", detail: ["host": host ?? ""])
        }
        scenes.reload()
        eyeDebug.prepareToStart = { [weak self] completion in
            guard let self else { return }
            self.rememberPause()
            self.manager.stop()
            self.emit("focus-native-pause", detail: self.pendingWebPause?.detail ?? [:])
            self.manager.camera.stop(completion: completion)
        }
        configureMenu()
        menuBar = MenuBarController(target: self, action: #selector(showWindow))
        menuBar.onAction = { [weak self] action, taskID in
            guard let self, !self.quitting else { return }
            if action == "pause" { self.pause(); return }
            if action == "reset" {
                self.cameraBridgeGeneration += 1
                self.eyeDebug.stop()
                self.manager.stop()
                self.menuBar.pause()
            }
            var detail = ["action": action]
            if let taskID { detail["taskID"] = taskID }
            self.emit("focus-native-control", detail: detail)
        }
        let configuration = WKWebViewConfiguration()
        if smokeDirectory != nil { configuration.websiteDataStore = .nonPersistent() }
        configuration.userContentController.add(self, name: "focusOn")
        configureWebBootstrap(configuration.userContentController)
        let root = Bundle.main.resourceURL!.appendingPathComponent("Web")
        configuration.setURLSchemeHandler(BundleSchemeHandler(root: root), forURLScheme: "focuson")
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1024, height: 740),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Focus On · 专注时刻"; window.minSize = NSSize(width: 760, height: 700)
        window.contentView = webView; window.delegate = self; window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("FocusOnMainWindow"); window.center(); window.makeKeyAndOrderFront(nil)
        manager.onStatus = { [weak self] code, message in
            self?.emit("focus-native-status", detail: ["code": code, "message": message])
        }
        manager.onDiagnostics = { [weak self] text in self?.monitorDiagnostics.update(text) }
        manager.onSemanticStatus = { [weak self] text in self?.emit("focus-native-ai", detail: ["message": text]) }
        manager.onDistraction = { [weak self] id, sessionId, at in
            self?.emit("focus-native-distraction", detail: ["id": id, "sessionId": sessionId, "at": at])
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            sleepObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.pause()
            })
        }
        fputs("Focus On: loading bundled UI\n", stderr)
        webView.load(URLRequest(url: URL(string: "focuson://app/index.html")!))
        NSApp.activate(ignoringOtherApps: true)
    }
    func configureMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem(); bar.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 Focus On", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Focus On", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 Focus On", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenuItem(); bar.addItem(edit); edit.submenu = NSMenu(title: "编辑")
        for (title, selector, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        let session = NSMenuItem(); bar.addItem(session); session.submenu = NSMenu(title: "专注")
        session.submenu?.addItem(withTitle: "暂停专注", action: #selector(pause), keyEquivalent: "p").target = self
        session.submenu?.addItem(withTitle: "显示 Focus On", action: #selector(showWindow), keyEquivalent: "0").target = self
        session.submenu?.addItem(withTitle: "眼动测试…", action: #selector(showEyeDebug), keyEquivalent: "").target = self
        session.submenu?.addItem(withTitle: "监测诊断…", action: #selector(showMonitorDiagnostics), keyEquivalent: "").target = self
        NSApp.mainMenu = bar
    }
    @objc func showWindow() {
        menuBar.close()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    func minimizeToMenuBar() {
        menuBar.item.isVisible = true
        menuBar.refresh()
        // orderOut keeps the session alive and does not invoke windowShouldClose.
        window.orderOut(nil)
    }
    @objc func showEyeDebug() { eyeDebug.show() }
    @objc func showMonitorDiagnostics() {
        monitorDiagnostics.update(manager.diagnosticText); monitorDiagnostics.show()
    }
    private func configureRecording() {
        let url = smokeDirectory.map { URL(fileURLWithPath: $0).appendingPathComponent("monitoring.sqlite3") }
            ?? RecordingStore.defaultURL(development: Bundle.main.bundleIdentifier == "com.focuson.dev")
        let environment = smokeDirectory == nil ? ProcessInfo.processInfo.environment : [:]
        historyReader = RecordingHistoryReader(databaseURL: url)
        do {
            var sources = DesktopSources()
            if smokeDirectory != nil {
                sources.foreground = { DesktopApp(id: "com.focuson.fixture", pid: 100) }
                sources.observe = { _ in {} }
                sources.input = { enabled, _ in (enabled ? .denied : .disabled, nil) }
                sources.stopInput = {}
                sources.titleTrusted = { false }
                sources.title = { _ in ContextValue(status: .denied) }
                sources.domain = { _, _, _, _ in ContextValue(status: .denied) }
            }
            manager.recording = try SessionRecording(url: url, rules: SessionRecording.rules(environment: environment),
                                                      desktop: DesktopSignalCollector(sources: sources)) {
                [weak self] code, message in
                self?.recordingStatus = ["code": code, "message": message]
                self?.emit("focus-native-recording", detail: ["code": code, "message": message])
            }
        } catch {
            recordingStatus = ["code": "error", "message": "本机记录暂不可用：\(error.localizedDescription)"]
        }
    }

    private func rememberPause() {
        guard pendingWebPause == nil, let schedule = manager.schedule, schedule.running,
              let id = schedule.sessionId, let start = schedule.startedAt else { return }
        let now = Date().timeIntervalSince1970
        let elapsed = min(schedule.phases.reduce(0) { $0 + $1.seconds }, schedule.elapsed + max(0, now - start))
        pendingWebPause = NativePause(sessionID: id, atMilliseconds: now * 1000, elapsedSeconds: elapsed)
    }
    private func configureWebBootstrap(_ controller: WKUserContentController) {
        // Restore a renderer that died during a native pause before React settles its timer.
        var source = "window.__FOCUS_NATIVE__ = true; window.__FOCUS_NATIVE_SCENES__ = true; window.__FOCUS_NATIVE_DEADLINE__ = true;"
        if let pendingWebPause, let data = try? JSONSerialization.data(withJSONObject: pendingWebPause.detail) {
            source += "window.__FOCUS_NATIVE_PAUSE__ = " + String(decoding: data, as: UTF8.self) + ";"
        }
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    @objc func pause() {
        rememberPause()
        menuBar.pause()
        cameraBridgeGeneration += 1
        eyeDebug.stop()
        manager.stop()
        emit("focus-native-pause", detail: pendingWebPause?.detail ?? [:])
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { pause(); return true }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateNow }
        quitting = true
        scenes.cancelRequests()
        rememberPause()
        eyeDebug.stop { [weak self] in
            guard let self else { sender.reply(toApplicationShouldTerminate: true); return }
            self.manager.shutdown { [weak self] in
            guard let self else { sender.reply(toApplicationShouldTerminate: true); return }
            var replied = false
            let finish = {
                guard !replied else { return }
                replied = true; sender.reply(toApplicationShouldTerminate: true)
            }
            let data = try? JSONSerialization.data(withJSONObject: self.pendingWebPause?.detail ?? [:])
            let detail = data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            self.webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('focus-native-pause',{detail:\(detail)}))") { _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: finish)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: finish)
        }
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { eyeDebug.stop(); manager.stop() }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !quitting, message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "focuson",
              message.frameInfo.request.url?.host == "app",
              let body = message.body as? [String: Any], let command = body["command"] as? String else { return }
        switch command {
        case "theme":
            guard let value = body["theme"] as? String, let theme = PetTheme(rawValue: value) else { return }
            manager.reminder.theme = theme
            manager.phaseReminder.theme = theme
            manager.recording?.pilotPet.theme = theme
            menuBar.dark = value == "dark"
        case "sync":
            guard let data = body["schedule"], let json = try? JSONSerialization.data(withJSONObject: data),
                  let schedule = try? JSONDecoder().decode(FocusSchedule.self, from: json) else { manager.stop(); return }
            let semanticEnabled = body["semanticEnabled"] as? Bool == true && scenes.cameraConsent.authorized
            let taskTitle = body["taskTitle"] as? String ?? ""
            let currentTaskID = body["currentTaskID"] as? String
            if let pendingWebPause {
                guard pendingWebPause.accepts(schedule) else { return }
                self.pendingWebPause = nil
                configureWebBootstrap(webView.configuration.userContentController)
            }
            // Smoke tests never request access to the user's camera.
            if smokeDirectory != nil && (schedule.monitoring || semanticEnabled) {
                menuBar.synchronize(schedule, taskTitle: taskTitle, currentTaskID: currentTaskID)
                return
            }
            cameraBridgeGeneration += 1
            let token = cameraBridgeGeneration
            let synchronize = { [weak self] in
                guard let self, !self.quitting, self.cameraBridgeGeneration == token else { return }
                if self.manager.synchronize(schedule, semanticEnabled: semanticEnabled, taskTitle: taskTitle) || schedule.isZeroDurationSetup {
                    self.menuBar.synchronize(schedule, taskTitle: taskTitle, currentTaskID: currentTaskID)
                }
            }
            if schedule.running && eyeDebug.isRunning { eyeDebug.stop(completion: synchronize) }
            else { synchronize() }
        case "historyRounds", "historyDetail":
            guard let requestID = body["requestID"] as? String else { return }
            let roundID = body["roundID"] as? String
            guard command == "historyRounds" || roundID != nil else { return }
            historyReader?.read(requestID: requestID, roundID: command == "historyDetail" ? roundID : nil) { [weak self] payload in
                self?.emit("focus-native-history", detail: payload)
            }
        case "recapRead", "recapLabel":
            guard let requestID = body["requestID"] as? String, let roundID = body["roundID"] as? String,
                  roundID.utf8.count <= 256 else { return }
            if command == "recapRead", let historyReader {
                manager.tick()
                historyReader.recap(requestID: requestID, roundID: roundID) { [weak self] payload in
                    self?.emit("focus-native-recap", detail: payload)
                }
            } else if command == "recapLabel", let segmentID = body["segmentID"] as? String, segmentID.utf8.count <= 64,
                      let raw = body["value"] as? String, let value = FocusFeedback(rawValue: raw) {
                do {
                    guard let store = manager.recording?.store else { throw RecordingError("本机记录不可用") }
                    let saved = try store.saveFeedback(roundID: roundID, segmentID: segmentID, value: value)
                    emit("focus-native-recap", detail: ["requestID": requestID, "segmentID": segmentID, "value": saved.rawValue])
                } catch {
                    emit("focus-native-recap", detail: ["requestID": requestID, "error": error.localizedDescription])
                }
            } else {
                emit("focus-native-recap", detail: ["requestID": requestID, "error": "本机记录不可用"])
            }
        case "confirmDeadline":
            if let pendingWebPause { emit("focus-native-pause", detail: pendingWebPause.detail); return }
            let now = Date().timeIntervalSince1970
            guard let id = body["sessionId"] as? String, let schedule = manager.schedule,
                  schedule.running, schedule.sessionId == id, schedule.position(at: now) == nil else { return }
            emit("focus-native-deadline", detail: ["sessionId": id, "at": now * 1000])
        case "minimizeToMenuBar": minimizeToMenuBar()
        case "eyeTest": eyeDebug.show()
        case "monitorDiagnostics": showMonitorDiagnostics()
        case "retry": if smokeDirectory == nil { manager.retry() }
        case "retryAI": if smokeDirectory == nil { scenes.reload() }
        case "scenePlan", "correctScene", "cancelScene", "setTextPrivacy", "setDesktopSignal", "setCameraConsent",
             "setAttentionRules", "setActivityLists":
            scenes.handle(command, body: body)
        case "calibrate": if smokeDirectory == nil { manager.recalibrate() }
        case "settings":
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
        case "ready":
            scenes.publish()
            emit("focus-native-camera-transfer", detail: ["host": menuBar.uploadHost ?? ""])
            emit("focus-native-status", detail: ["code": "idle", "message": "摄像头仅在专注时开启"])
            emit("focus-native-recording", detail: recordingStatus)
            if let pendingWebPause { emit("focus-native-pause", detail: pendingWebPause.detail) }
            emit("focus-native-ai", detail: ["message": manager.semanticMessage])
        default: break
        }
    }
    func emit(_ name: String, detail: [String: Any]) {
        guard let webView, let data = try? JSONSerialization.data(withJSONObject: detail), let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('\(name)', {detail: \(json)}))", completionHandler: nil)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        decisionHandler(url?.scheme == "focuson" && url?.host == "app" ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        scenes.cancelRequests()
        rememberPause()
        configureWebBootstrap(webView.configuration.userContentController)
        cameraBridgeGeneration += 1
        menuBar.pause()
        manager.stop()
        webView.reload()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        fputs("Focus On: bundled UI loaded\n", stderr)
        if let smokeDirectory {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.runSmokeTest(directory: smokeDirectory) }
        }
    }
}

if CommandLine.arguments.contains("--check-ai-config") {
    do {
        if try SemanticConfiguration.discover() != nil { print("AI 配置可用，凭证未输出；未调用网络或摄像头"); exit(0) }
        fputs("未找到 AI 配置文件\n", stderr); exit(2)
    } catch {
        fputs(((error as? SemanticConfigurationError)?.errorDescription ?? "AI 配置不可用") + "\n", stderr); exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
