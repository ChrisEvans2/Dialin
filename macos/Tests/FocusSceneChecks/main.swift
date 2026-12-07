import Foundation

@MainActor
enum SceneChecks {
    static var failures = 0
    static var count = 0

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

await SceneChecks.check("read-only replay, migration and repeated opens preserve phase-0 data", checkLegacyDatabase)
await SceneChecks.check("browser domains never carry credentials, non-web URLs or document locations", checkBrowserDomains)
await SceneChecks.check("missing title and automation permissions independently fall back to domain or app", checkDesktopFallbacks)
await SceneChecks.check("only counts and intervals survive input sampling and a quiet second", checkInputCounts)
await SceneChecks.check("sensitive apps and URL-shaped titles cannot persist a document location", checkSensitiveTitles)
await SceneChecks.check("desktop sources degrade, recover and count every foreground activation between ticks", checkCollectorSources)
await SceneChecks.check("a delayed browser permission cannot collect after its source is disabled", checkLateDesktopRead)
await SceneChecks.check("an AX title cannot borrow the domain of a different tab sampled at the same time", checkTabTitleBinding)
await SceneChecks.check("cloud and keyless Ollama / LM Studio accept parallel scenes and send only explicitly typed fields", checkModelTransport)
await SceneChecks.check("independent text and camera configurations enforce loopback-only keyless use", checkModelConfiguration)
await SceneChecks.check("model schema accepts 2–4 candidates and rejects invalid, single-mode or task-generating responses", checkInvalidModelResponses)
await SceneChecks.check("service failure and timeouts never manufacture a model result", checkFailedModelTransport)
await SceneChecks.check("enhanced title classification filters requests, isolates its cache and discards stale replies", checkTitleClassification)
await SceneChecks.check("offline scenes and selectable presets carry coherent surface and input permissions", checkOfflineAndManualProfiles)
await SceneChecks.check("any candidate can allow an app or site and a removed site stays restricted in a shared browser", checkSceneMatchesAnyCandidate)
await SceneChecks.check("editing handwritten names replaces stale in-flight context", checkHandwrittenContextChanges)
await SceneChecks.check("a manual choice takes effect before an outstanding model reply", checkCorrectionDuringRequest)
await SceneChecks.check("same-name requests share work and preserve deletion, selection and a return to global rules", checkSharedRequestsAndCache)
await SceneChecks.check("lowering privacy omits handwritten context and drops the old reply and cache write", checkPrivacyDowngrade)
await SceneChecks.check("missing configuration, timeout, invalid data and low confidence use local rules or manual choices", checkPlannerFallbacks)
await SceneChecks.check("an empty manual selection can resume analysis while keeping exclusions and global rules", checkResumeAutomaticScenes)
await SceneChecks.check("single-mode cache and task links are invalidated without touching recorded history", checkLocalRulesUpgrade)
await SceneChecks.check("a failed model cache write keeps the task association consistent and can be retried", checkRecoveryAfterCacheWriteFailure)
await SceneChecks.check("a subsequent correction persists both deletions after the first SQLite transaction fails", checkRecoveryAfterCorrectionWriteFailure)
print("\(SceneChecks.count) scene scenarios, \(SceneChecks.failures) failures")
exit(SceneChecks.failures == 0 ? 0 : 1)
