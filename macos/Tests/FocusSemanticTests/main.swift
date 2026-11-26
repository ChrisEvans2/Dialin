import Foundation

@MainActor
enum SemanticChecks {
    static var count = 0
    static var failures = 0

    static func check(_ name: String, _ body: () async throws -> Void) async {
        count += 1
        do {
            try await body()
            print("PASS \(name)")
        } catch {
            failures += 1
            fputs("FAIL \(name): \(error)\n", stderr)
        }
    }
}

await CoreScenarios.run()
await TaskAttentionScenarios.run()
await BaselineScenarios.run()
await ImageScenarios.run()
await ConfigurationScenarios.run()
await APIScenarios.run()
await MonitorScenarios.run()
await ContextScenarios.run()
print("\(SemanticChecks.count) semantic scenarios, \(SemanticChecks.failures) failures")
exit(SemanticChecks.failures == 0 ? 0 : 1)
