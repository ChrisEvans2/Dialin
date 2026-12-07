import AppKit
import FocusStorage

/// Open a WAL reader on its own queue so opening history cannot delay the native timer.
final class RecordingHistoryReader {
    private let databaseURL: URL
    private let queue = DispatchQueue(label: "com.focuson.recording-history", qos: .userInitiated)
    private var appNames: [String: String] = [:]

    init(databaseURL: URL) { self.databaseURL = databaseURL }

    func read(requestID: String, roundID: String?, reply: @escaping ([String: Any]) -> Void) {
        queue.async {
            var response: [String: Any] = ["requestID": requestID]
            do {
                let store = try RecordingStore(url: self.databaseURL, readOnly: true)
                if let roundID {
                    let timeline = try store.historyTimeline(roundID)
                    let segments = timeline.segments.map { segment -> [String: Any] in
                        var item: [String: Any] = ["startSecond": segment.startSecond, "endSecond": segment.endSecond]
                        if let id = segment.appID {
                            item["appID"] = id
                            item["appName"] = self.displayName(for: id)
                        }
                        return item
                    }
                    let reminders: [[String: Any]] = timeline.reminders.map { ["second": $0.second, "source": $0.source] }
                    response["detail"] = ["roundID": roundID, "segments": segments, "reminders": reminders] as [String: Any]
                } else {
                    let rows = try store.historyRounds()
                    response["rounds"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows))
                }
            } catch {
                response["error"] = error.localizedDescription
            }
            let result = response
            DispatchQueue.main.async { reply(result) }
        }
    }

    func recap(requestID: String, roundID: String, reply: @escaping ([String: Any]) -> Void) {
        queue.async {
            var response: [String: Any] = ["requestID": requestID]
            do {
                let store = try RecordingStore(url: self.databaseURL, readOnly: true)
                var recap = try store.focusRecap(roundID: roundID)
                for index in recap.segments.indices {
                    if let app = recap.segments[index].appName {
                        recap.segments[index].appName = self.displayName(for: app)
                    }
                }
                response["recap"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(recap))
            } catch {
                response["error"] = error.localizedDescription
            }
            let result = response
            DispatchQueue.main.async { reply(result) }
        }
    }

    private func displayName(for id: String) -> String {
        if let cached = appNames[id] { return cached }
        var name = id
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let displayed = FileManager.default.displayName(atPath: url.path)
            name = displayed.hasSuffix(".app") ? String(displayed.dropLast(4)) : displayed
        }
        appNames[id] = name
        return name
    }
}
