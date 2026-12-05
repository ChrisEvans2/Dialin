import CryptoKit
import Foundation
import FocusCore
import FocusInference
import FocusConfiguration

struct Expectation: Decodable { let label: String; let surfaces: [SceneScreen] }
struct Sample: Decodable { let title: String; let expected: [Expectation]; let lowConfidence: Bool? }
struct Dataset: Decodable { let aliases: [String: [String]]; let tasks: [Sample] }
enum EvaluationError: Error, LocalizedError {
    case usage, dataset
    var errorDescription: String? {
        self == .usage ? "FocusSceneEval DATASET.json --config PATH | --local-rules | --rescore REPORT.json" : "评测需要 50–100 个互异任务和有效的场景、屏幕标注"
    }
}
struct Observation: Codable {
    let title: String
    let candidates: [String], surfaces: [SceneScreen]
    let expected, covered, screenHits: Int
    let confidence: Double?
}
struct Report: Codable {
    let endpoint, model, promptVersion, datasetSHA256: String
    let captureDatasetSHA256: String?
    let total, expectedScenarios, returnedScenarios, coveredScenarios, extraScenarios, screenHits: Int
    let expectedLowConfidence, lowConfidenceHits: Int
    let validJSON: Int?, jsonRate: Double?, scenarioCoverage: Double, extraScenarioRate: Double?, screenAccuracy: Double
    let latencyP50Ms, latencyP95Ms: Double
    let observations: [Observation]
}

// One prediction can cover at most one label. On ties, prefer matching the annotated surface.
func match(_ predictions: [String], surfaces: [SceneScreen], expected: [Expectation], aliases: [String: [String]]) -> (hits: Int, surfaces: Int) {
    func best(_ index: Int, _ used: Set<Int>) -> (Int, Int) {
        guard index < predictions.count else { return (0, 0) }
        let name = SceneProfile.nameKey(predictions[index])
        var result = best(index + 1, used)
        for (i, label) in expected.enumerated() where !used.contains(i) {
            let names = [label.label] + (aliases[label.label] ?? [])
            guard names.contains(where: { name.contains(SceneProfile.nameKey($0)) }) else { continue }
            let (hits, surfaceHits) = best(index + 1, used.union([i]))
            let score = (hits + 1, surfaceHits + (label.surfaces.contains(surfaces[index]) ? 1 : 0))
            if score > result { result = score }
        }
        return result
    }
    return best(0, [])
}

func run(_ args: [String]) async throws {
    guard let path = args.first, (args.count == 2 && args[1] == "--local-rules") ||
            (args.count == 3 && ["--config","--rescore"].contains(args[1])) else { throw EvaluationError.usage }
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let dataset = try JSONDecoder().decode(Dataset.self, from: data), rows = dataset.tasks
    guard (50...100).contains(rows.count), Set(rows.map { SceneProfile.nameKey($0.title) }).count == rows.count,
          dataset.aliases.values.allSatisfy({ $0.allSatisfy { SceneProfile.isText($0, limit: 80) } }),
          rows.allSatisfy({ row in SceneProfile.isText(row.title, limit: 160) && (1...4).contains(row.expected.count) &&
              Set(row.expected.map(\.label)).count == row.expected.count &&
              row.expected.allSatisfy { !$0.surfaces.isEmpty && dataset.aliases[$0.label] != nil } })
    else { throw EvaluationError.dataset }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let config = try args[1] == "--config" ? SemanticConfiguration.load(from: URL(fileURLWithPath: args[2]), use: .text) : nil
    let client = config.map { OpenAISceneClient(configuration: $0) }
    let capture: Report?
    if args[1] == "--rescore" {
        let prior = try JSONDecoder().decode(Report.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        guard prior.observations.map(\.title) == rows.map(\.title),
              prior.observations.allSatisfy({ $0.candidates.count == $0.surfaces.count && $0.candidates.count <= 4 })
        else { throw EvaluationError.dataset }
        capture = prior
    } else { capture = nil }
    var valid = 0, covered = 0, screen = 0, returned = 0, low = 0, times: [Double] = [], records: [Observation] = []
    for (i, row) in rows.enumerated() {
        let names: [String], surfaces: [SceneScreen], confidence: Double?
        if let old = capture?.observations[i] {
            names = old.candidates; surfaces = old.surfaces; confidence = old.confidence
        } else {
            let start = ProcessInfo.processInfo.systemUptime
            var profile: SceneProfile?
            if let client {
                do { profile = try await client.generate(title: row.title) }
                catch SceneInferenceError.http(let status) where [401, 402, 403, 404].contains(status) {
                    throw EndpointFailure(status: status)
                } catch { fputs("样本 \(i + 1) 没有有效响应：\(error)\n", stderr) }
            } else { profile = .local(title: row.title) }
            times.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
            names = profile?.scenarios.map(\.name) ?? []; surfaces = profile?.scenarios.map(\.focusSurface) ?? []
            confidence = profile?.confidence
        }
        let score = match(names, surfaces: surfaces, expected: row.expected, aliases: dataset.aliases)
        if let confidence {
            valid += 1
            if row.lowConfidence == true && confidence < SceneProfile.minimumConfidence { low += 1 }
        }
        covered += score.hits; screen += score.surfaces; returned += names.count
        records.append(.init(title: row.title, candidates: names, surfaces: surfaces, expected: row.expected.count,
                             covered: score.hits, screenHits: score.surfaces, confidence: confidence))
        if client != nil && ((i + 1).isMultiple(of: 10) || i + 1 == rows.count) { fputs("已评测 \(i + 1)/\(rows.count)\n", stderr) }
    }
    times.sort()
    func p(_ fraction: Double) -> Double { times[Int(ceil(Double(times.count) * fraction)) - 1] }
    let expected = rows.reduce(0) { $0 + $1.expected.count }
    let isModel = client != nil || capture?.validJSON != nil
    let report = Report(endpoint: capture?.endpoint ?? config?.endpoint.absoluteString ?? "local-rules",
        model: capture?.model ?? config?.model ?? "presets",
        promptVersion: capture?.promptVersion ?? (isModel ? OpenAISceneClient.promptVersion : SceneProfile.localRulesVersion),
        datasetSHA256: digest, captureDatasetSHA256: capture?.captureDatasetSHA256 ?? capture?.datasetSHA256,
        total: rows.count, expectedScenarios: expected, returnedScenarios: returned, coveredScenarios: covered,
        extraScenarios: returned - covered, screenHits: screen, expectedLowConfidence: rows.filter { $0.lowConfidence == true }.count,
        lowConfidenceHits: low, validJSON: isModel ? valid : nil, jsonRate: isModel ? Double(valid)/Double(rows.count) : nil,
        scenarioCoverage: Double(covered)/Double(expected), extraScenarioRate: returned == 0 ? nil : Double(returned-covered)/Double(returned),
        screenAccuracy: Double(screen)/Double(expected), latencyP50Ms: capture?.latencyP50Ms ?? p(0.5),
        latencyP95Ms: capture?.latencyP95Ms ?? p(0.95), observations: records)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(report), as: UTF8.self))
    if valid == 0 { exit(2) }
}
struct EndpointFailure: LocalizedError {
    let status: Int
    var errorDescription: String? { "评测端点返回 HTTP \(status)，已停止后续请求" }
}
do { try await run(Array(CommandLine.arguments.dropFirst())) }
catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
