import Darwin
import Foundation
import QuotaCore

private actor AntigravityServiceStub {
    private var requests: [String] = []
    private var waiting: [Int: CheckedContinuation<AntigravityReading, Error>] = [:]

    func fetch(_ path: String) async throws -> AntigravityReading {
        requests.append(path)
        let id = requests.count
        return try await withCheckedThrowingContinuation { waiting[id] = $0 }
    }
    func count() -> Int { requests.count }
    func paths() -> [String] { requests }
    func complete(_ id: Int, _ result: Result<AntigravityReading, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }
}

@MainActor
enum AntigravityChecks {
    private static func reading(fraction: Double, capturedAt: Date = Date()) -> AntigravityReading {
        AntigravityReading(capturedAt: capturedAt, groups: [
            AntigravityReading.Group(name: "Gemini Models", buckets: [
                AntigravityReading.Bucket(id: "gemini-weekly", name: "Weekly", window: "weekly",
                                          remainingFraction: fraction, resetAt: nil),
                AntigravityReading.Bucket(id: "gemini-5h", name: "5h", window: "5h",
                                          remainingFraction: 0, resetAt: nil)
            ])
        ])
    }

    private static func wait(_ condition: @escaping @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw SelfChecks.CheckError.failed("async Antigravity check timed out")
    }

    private static func check(_ value: Bool, _ name: String) throws {
        guard value else { throw SelfChecks.CheckError.failed(name) }
        print("PASS " + name)
    }

    static func run() async throws {
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let suite = "local.quotabar.antigravity-qa." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("/usr/bin/true", forKey: "codexPath")
        defaults.set("/usr/bin/true", forKey: "agyPath")
        defaults.set(1, forKey: "refreshMinutes")
        defaults.set(["codex:10080"], forKey: "selectedWindows")
        defer { defaults.removePersistentDomain(forName: suite) }

        let credits = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "56321.44")
        let agyService = AntigravityServiceStub()
        let model = AppModel(
            defaults: defaults,
            cacheDirectory: cacheDir,
            fetchQuota: { _ in
                QuotaResult(windows: [QuotaWindow(id: "codex:10080", label: "Weekly", remaining: 80,
                                                  resetAt: nil, minutes: 10080)],
                            credits: credits)
            },
            locateAgy: { path in path.isEmpty ? "/usr/bin/true" : path },
            fetchAntigravity: { try await agyService.fetch($0) }
        )
        defer { model.stop() }

        // Startup, general refresh, and wake NEVER launch agy CLI automatically.
        model.start()
        try await wait { !model.refreshing }
        model.refresh()
        try await wait { !model.refreshing }
        model.handleWake()
        try await wait { !model.refreshing }
        try check(await agyService.count() == 0 && model.antigravity == nil
                  && model.statusRows(compact: true).map(\.provider) == [.codex],
                  "startup, refresh, and wake never launch agy CLI automatically")

        // statusLine ingest updates the local cache and the watcher immediately loads it.
        let statusLineDate = Date()
        let statusLineJSON = Data("""
        {"email":"hidden@example.com","quota":{
          "gemini-weekly":{"remaining_fraction":0.92},
          "gemini-5h":{"remaining_fraction":0}
        }}
        """.utf8)
        try check(try AntigravityCache.ingestStatusLine(statusLineJSON, to: cacheDir, now: statusLineDate),
                  "statusLine ingest writes sanitized Antigravity cache")
        try await wait { model.antigravity?.windows.first?.percent == "92%" }
        try check(model.title.contains("Gemini Weekly: 92%") && model.title.contains("Weekly: 80%")
                  && !model.title.contains("5h:") && !model.title.contains("Credits"),
                  "watched statusLine cache adds Gemini Weekly and keeps Codex Credits off menu bar by default")
        let rows = model.statusRows(compact: true)
        try check(rows.map(\.provider) == [.codex, .antigravity]
                  && rows.map(\.text) == ["80% · Reset unknown", "92% · Reset unknown"]
                  && MenuBarImage.render(rows).size.height == 22,
                  "two compact provider rows fit in one menu-bar item")

        // Opt-in Codex Credits menu bar toggle.
        model.showCodexCredits = true
        try check(model.statusRows(compact: true).first?.text == "Weekly: 80% · Reset unknown | Credits: 56,321",
                  "enabling Codex Credits adds credits to the Codex menu bar row")
        model.selectedIDs = []
        try check(model.statusRows(compact: true).first?.text == "56,321 cr",
                  "standalone Codex Credits uses compact format in menu bar")
        model.selectedIDs = ["codex:10080"]
        model.showCodexCredits = false

        // Cached statusLine reading stays fresh for max(5 min, refreshMinutes + 30s).
        guard let capturedAt = model.antigravity?.capturedAt else {
            throw SelfChecks.CheckError.failed("expected loaded Antigravity statusLine reading")
        }
        func antigravityMenuRow() -> String {
            model.statusRows(compact: false).first(where: { $0.provider == .antigravity })?.text ?? ""
        }
        model.refreshMinutes = 1
        model.now = capturedAt.addingTimeInterval(120)
        try check(!model.antigravityStale && !antigravityMenuRow().contains("Stale"),
                  "statusLine cache keeps 5-minute floor when refresh interval is 1 minute")
        model.now = capturedAt.addingTimeInterval(300)
        try check(!model.antigravityStale, "statusLine cache remains fresh at 5-minute boundary")
        model.now = capturedAt.addingTimeInterval(301)
        try check(model.antigravityStale && antigravityMenuRow().contains("Stale"),
                  "statusLine cache marks stale past 5-minute floor when refresh interval is 1 minute")

        model.refreshMinutes = 5
        model.now = capturedAt.addingTimeInterval(320)
        try check(!model.antigravityStale,
                  "statusLine cache honors 5m + 30s freshness window when refresh interval is 5 minutes")
        model.now = capturedAt.addingTimeInterval(331)
        try check(model.antigravityStale,
                  "statusLine cache marks stale past 5m + 30s when refresh interval is 5 minutes")

        model.refreshMinutes = 10
        model.now = capturedAt.addingTimeInterval(600)
        try check(!model.antigravityStale && !antigravityMenuRow().contains("Stale"),
                  "statusLine cache stays fresh within 10m + 30s when refresh interval is 10 minutes")
        model.now = capturedAt.addingTimeInterval(631)
        try check(model.antigravityStale,
                  "statusLine cache marks stale past 10m + 30s when refresh interval is 10 minutes")

        model.refreshMinutes = 15
        model.now = capturedAt.addingTimeInterval(600)
        try check(!model.antigravityStale && !antigravityMenuRow().contains("Stale"),
                  "statusLine cache stays fresh at 10 minutes when refresh interval is 15 minutes")
        model.now = capturedAt.addingTimeInterval(930)
        try check(!model.antigravityStale,
                  "statusLine cache remains fresh at 15m + 30s boundary")
        model.now = capturedAt.addingTimeInterval(931)
        try check(model.antigravityStale && antigravityMenuRow().contains("Stale"),
                  "aged statusLine cache marks stale past 15m + 30s when refresh interval is 15 minutes")
        model.refreshMinutes = 1

        // Independent deselection and icon-only mode.
        model.antigravityIDs = []
        try check(!model.title.contains("Gemini")
                  && model.statusRows(compact: true).map(\.provider) == [.codex],
                  "Antigravity deselection is independent and hides its status row")
        model.antigravityIDs = ["antigravity:gemini-5h"]
        model.showCodexCredits = true
        model.showQuota = false
        model.showCountdown = false
        try check(model.title.isEmpty && model.statusRows(compact: true).isEmpty,
                  "both sources and Codex Credits honor icon-only mode")
        model.showQuota = true
        model.showCountdown = true

        // Manual CLI refresh updates both memory and disk cache; failure keeps cache and does not clear error on unchanged cache re-read.
        model.refreshAntigravityManually()
        try await wait { await agyService.count() == 1 }
        await agyService.complete(1, .failure(AntigravityError.rateLimited))
        try await wait { !model.antigravityRefreshing }
        try check(model.antigravity?.windows.first?.percent == "92%"
                  && model.antigravityError == AntigravityError.rateLimited.localizedDescription
                  && model.antigravityStale,
                  "failed manual CLI refresh preserves cached reading and shows error")
        model.readAntigravityCache()
        try check(model.antigravityError == AntigravityError.rateLimited.localizedDescription,
                  "re-reading unchanged cache does not erase manual CLI error")

        model.refreshAntigravityManually()
        try await wait { await agyService.count() == 2 }
        await agyService.complete(2, .success(reading(fraction: 0.77)))
        try await wait { !model.antigravityRefreshing }
        try check(model.antigravity?.windows.first?.percent == "77%"
                  && model.antigravityError == nil
                  && (try AntigravityCache.read(from: cacheDir)).windows.first?.percent == "77%",
                  "successful manual CLI refresh updates reading, clears error, and updates cache")

        // Changing agyPath while a manual CLI refresh is in flight discards the late response without auto-launching agy.
        model.refreshAntigravityManually()
        try await wait { await agyService.count() == 3 }
        model.agyPath = "/usr/bin/false"
        await agyService.complete(3, .success(reading(fraction: 0.11)))
        try await wait { !model.antigravityRefreshing }
        let finalCount = await agyService.count()
        try check(model.antigravity?.windows.first?.percent == "77%" && finalCount == 3,
                  "agyPath change discards late manual result without auto-launching agy")
        model.stop()

        // Restart restores cached Antigravity reading and saved preferences from disk without launching agy.
        let restarted = AppModel(defaults: defaults, cacheDirectory: cacheDir, locateAgy: { _ in nil })
        restarted.readAntigravityCache()
        try check(restarted.antigravity?.windows.first?.percent == "77%"
                  && restarted.agyPath == "/usr/bin/false"
                  && restarted.antigravityIDs == ["antigravity:gemini-5h"]
                  && restarted.showCodexCredits == true,
                  "restart restores cached Antigravity reading, agyPath, selections, and Codex Credits toggle")

        // Depleted credits-only account clears previous positive balance without becoming stale.
        let depletedSuite = "local.quotabar.credits-depleted." + UUID().uuidString
        let depletedDefaults = UserDefaults(suiteName: depletedSuite)!
        depletedDefaults.set("/usr/bin/true", forKey: "codexPath")
        depletedDefaults.set([], forKey: "selectedWindows")
        depletedDefaults.set(true, forKey: "showCodexCredits")
        defer { depletedDefaults.removePersistentDomain(forName: depletedSuite) }
        let depletedModel = AppModel(
            defaults: depletedDefaults,
            fetchQuota: { _ in
                try QuotaWindow.parse(Data("""
                {"rateLimits":{"credits":{"hasCredits":false,"unlimited":false,"balance":"0"}}}
                """.utf8))
            },
            locateAgy: { _ in nil }
        )
        defer { depletedModel.stop() }
        depletedModel.credits = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "42")
        depletedModel.lastUpdated = Date()
        depletedModel.refreshCodex()
        try await wait { !depletedModel.refreshing }
        try check(depletedModel.credits?.isAvailable == false
                  && depletedModel.errorMessage == nil && !depletedModel.stale
                  && depletedModel.statusRows(compact: true).first?.text == "Credits: Unavailable",
                  "depleted credits-only update clears previous balance without stale error")

        // Credits-only menu bar row stays fresh even if a hidden subscription window's reset time has elapsed.
        depletedModel.windows = [QuotaWindow(id: "codex:300", label: "5h", remaining: 0,
                                             resetAt: Date().addingTimeInterval(-60), minutes: 300)]
        depletedModel.credits = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "56321")
        depletedModel.lastUpdated = Date()
        depletedModel.now = Date()
        depletedModel.selectedIDs = []
        try check(depletedModel.statusRows(compact: true).first?.text == "56,321 cr",
                  "credits-only menu bar row is not marked stale by a hidden window reset time")
        depletedModel.selectedIDs = nil
        try check(depletedModel.statusRows(compact: true).first?.text == "56,321 cr",
                  "credits-only fallback under default Weekly selection is not marked stale by hidden 5h reset")
        depletedModel.stop()

        // Calling stop() immediately after manual refresh blocks queued agy subprocess from launching.
        let stopFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: stopFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stopFolder) }
        let usageRan = stopFolder.appendingPathComponent("usage-ran")
        let stubAgy = stopFolder.appendingPathComponent("agy")
        let stubScript = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 1.5.22; exit 0; fi
        touch '\(usageRan.path)'
        exit 1
        """
        try stubScript.write(to: stubAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stubAgy.path)
        let stopSuite = "local.quotabar.agy-stop-race." + UUID().uuidString
        let stopDefaults = UserDefaults(suiteName: stopSuite)!
        defer { stopDefaults.removePersistentDomain(forName: stopSuite) }
        let stopModel = AppModel(defaults: stopDefaults, locateCodex: { _ in nil }, locateAgy: { _ in stubAgy.path })
        stopModel.refreshAntigravityManually()
        stopModel.stop()
        try await wait { !stopModel.antigravityRefreshing }
        try check(!FileManager.default.fileExists(atPath: usageRan.path),
                  "stop() blocks queued manual Antigravity subprocess from launching after shutdown")

        // Unwritable cache reports save failure and keeps the newer manual reading from reverting to older cache.
        let roDir = stopFolder.appendingPathComponent("readonly-cache", isDirectory: true)
        let oldReading = reading(fraction: 0.23, capturedAt: Date().addingTimeInterval(-120))
        try AntigravityCache.write(oldReading, to: roDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: roDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: roDir.path) }
        let roSuite = "local.quotabar.agy-ro-cache." + UUID().uuidString
        let roDefaults = UserDefaults(suiteName: roSuite)!
        defer { roDefaults.removePersistentDomain(forName: roSuite) }
        let freshManual = reading(fraction: 0.87, capturedAt: Date())
        let roModel = AppModel(defaults: roDefaults, cacheDirectory: roDir,
                               locateCodex: { _ in nil },
                               locateAgy: { _ in "/usr/bin/true" },
                               fetchAntigravity: { _ in freshManual },
                               terminateAntigravity: {})
        defer { roModel.stop() }
        roModel.readAntigravityCache()
        roModel.refreshAntigravityManually()
        try await wait { !roModel.antigravityRefreshing }
        try check(roModel.antigravity?.windows.first?.percent == "87%"
                  && roModel.antigravityError != nil
                  && !roModel.antigravityStale,
                  "unwritable cache surfaces save warning after manual CLI refresh without marking fresh reading stale")
        roModel.readAntigravityCache()
        try check(roModel.antigravity?.windows.first?.percent == "87%",
                  "re-reading older on-disk cache does not overwrite newer in-memory reading")

        // Unwritable empty cache preserves unsaved reading across a later failed retry and cache re-reads.
        let emptyRODir = stopFolder.appendingPathComponent("empty-readonly-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyRODir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o500])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: emptyRODir.path) }
        let retrySuite = "local.quotabar.agy-unsaved-retry." + UUID().uuidString
        let retryDefaults = UserDefaults(suiteName: retrySuite)!
        defer { retryDefaults.removePersistentDomain(forName: retrySuite) }
        let retryService = AntigravityServiceStub()
        let retryModel = AppModel(defaults: retryDefaults, cacheDirectory: emptyRODir,
                                  locateCodex: { _ in nil },
                                  locateAgy: { _ in "/usr/bin/true" },
                                  fetchAntigravity: { try await retryService.fetch($0) },
                                  terminateAntigravity: {})
        defer { retryModel.stop() }
        retryModel.refreshAntigravityManually()
        try await wait { await retryService.count() == 1 }
        await retryService.complete(1, .success(reading(fraction: 0.87, capturedAt: Date())))
        try await wait { !retryModel.antigravityRefreshing }
        try check(retryModel.antigravity?.windows.first?.percent == "87%" && retryModel.antigravityError != nil,
                  "first manual CLI refresh keeps unsaved reading and surfaces save error when cache cannot be created")

        retryModel.refreshAntigravityManually()
        try await wait { await retryService.count() == 2 }
        await retryService.complete(2, .failure(AntigravityError.rateLimited))
        try await wait { !retryModel.antigravityRefreshing }
        retryModel.readAntigravityCache()
        try check(retryModel.antigravity?.windows.first?.percent == "87%"
                  && retryModel.antigravityError == AntigravityError.rateLimited.localizedDescription,
                  "failed retry and missing-cache re-read do not erase previously unsaved Antigravity reading")

        // Restoring write permissions lets a newer statusLine cache resync and clear the unsaved flag.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: emptyRODir.path)
        let syncedPayload = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.81}}}".utf8)
        _ = try AntigravityCache.ingestStatusLine(syncedPayload, to: emptyRODir, now: Date().addingTimeInterval(5))
        retryModel.readAntigravityCache()
        try check(retryModel.antigravity?.windows.first?.percent == "81%" && retryModel.antigravityError == nil,
                  "newer on-disk statusLine cache replaces unsaved reading and clears error once cache is writable")
        try FileManager.default.removeItem(at: AntigravityCache.fileURL(in: emptyRODir))
        retryModel.readAntigravityCache()
        try check(retryModel.antigravity == nil,
                  "deleting a synced cache file clears Antigravity state normally")

        // Future-dated cached reading (clock rollback) is marked stale and replaced when fresh cache arrives.
        let clockDir = stopFolder.appendingPathComponent("clock-rollback-cache", isDirectory: true)
        let clockSuite = "local.quotabar.agy-clock-rollback." + UUID().uuidString
        let clockDefaults = UserDefaults(suiteName: clockSuite)!
        defer { clockDefaults.removePersistentDomain(forName: clockSuite) }
        let futureTime = Date().addingTimeInterval(3600)
        _ = try AntigravityCache.write(reading(fraction: 0.90, capturedAt: futureTime), to: clockDir, now: futureTime)
        let clockModel = AppModel(defaults: clockDefaults, cacheDirectory: clockDir,
                                  locateCodex: { _ in nil }, locateAgy: { _ in nil })
        defer { clockModel.stop() }
        clockModel.readAntigravityCache()
        try check(clockModel.antigravity?.windows.first?.percent == "90%" && clockModel.antigravityStale,
                  "future-dated cache after backward clock jump is marked stale")
        let recoveredNow = Date()
        _ = try AntigravityCache.ingestStatusLine(Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.20}}}".utf8),
                                                  to: clockDir, now: recoveredNow, throttleSeconds: 30)
        clockModel.readAntigravityCache()
        try check(clockModel.antigravity?.windows.first?.percent == "20%" && !clockModel.antigravityStale,
                  "fresh statusLine cache replaces future-dated in-memory reading and clears stale")

        // Launching upgraded app migrates legacy 0.3.0 custom --agy path as a preferred auto-detect candidate
        // so deleting the plist preserves it while still falling back to standard dirs if the old binary is < 1.5.22.
        let legacyDir = stopFolder.appendingPathComponent("legacy-migration", isDirectory: true)
        let standardDir = legacyDir.appendingPathComponent("standard-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: standardDir, withIntermediateDirectories: true)
        let oldLegacyAgy = legacyDir.appendingPathComponent("custom-agy")
        try "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.5.21; exit 0; fi\nexit 1\n".write(to: oldLegacyAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: oldLegacyAgy.path)
        let newerStandardAgy = standardDir.appendingPathComponent("agy")
        let goodUsageJSON = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.64}]}]}}}"#
        try "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 1.5.22; exit 0; fi\nprintf '%s\\n' '\(goodUsageJSON)'\n".write(to: newerStandardAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: newerStandardAgy.path)
        let legacyPlist = legacyDir.appendingPathComponent("local.quotabar.antigravity.plist")
        let plistObj: [String: Any] = [
            "Label": "local.quotabar.antigravity",
            "ProgramArguments": ["/usr/bin/python3", "/tmp/antigravity_collector.py", "--agy", oldLegacyAgy.path]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistObj, format: .xml, options: 0)
        try plistData.write(to: legacyPlist)
        let migrateSuite = "local.quotabar.agy-legacy-migrate." + UUID().uuidString
        let migrateDefaults = UserDefaults(suiteName: migrateSuite)!
        defer { migrateDefaults.removePersistentDomain(forName: migrateSuite) }
        let migrateModel = AppModel(defaults: migrateDefaults, cacheDirectory: legacyDir,
                                    locateCodex: { _ in nil },
                                    locateAgyCandidates: { override in
                                        AntigravityClient.locateCandidates(override: override, searchDirectories: [standardDir.path],
                                                                           legacyPlistURL: legacyPlist)
                                    },
                                    legacyAgyPlist: legacyPlist)
        migrateModel.start()
        migrateModel.stop()
        try FileManager.default.removeItem(at: legacyPlist)

        let afterCleanupModel = AppModel(defaults: migrateDefaults, cacheDirectory: legacyDir,
                                         locateCodex: { _ in nil },
                                         locateAgyCandidates: { override in
                                             AntigravityClient.locateCandidates(override: override, searchDirectories: [standardDir.path],
                                                                                legacyPlistURL: legacyPlist)
                                         },
                                         legacyAgyPlist: legacyPlist)
        defer { afterCleanupModel.stop() }
        try check(afterCleanupModel.agyPath.isEmpty && afterCleanupModel.agyExecutable == oldLegacyAgy.path,
                  "startup migrates custom 0.3.0 LaunchAgent agy path as preferred candidate without strict override")
        afterCleanupModel.refreshAntigravityManually()
        try await wait { !afterCleanupModel.antigravityRefreshing }
        try check(afterCleanupModel.antigravity?.windows.first?.percent == "64%"
                  && afterCleanupModel.agyExecutable == newerStandardAgy.path
                  && afterCleanupModel.antigravityError == nil,
                  "outdated migrated legacy agy falls back automatically to supported standard install on manual refresh")
        afterCleanupModel.agyPath = ""
        try check(afterCleanupModel.agyExecutable == newerStandardAgy.path
                  && migrateDefaults.string(forKey: "migratedLegacyAgyPath") == nil,
                  "explicit Auto-detect clears migrated legacy path")

        // Amount-only displayed buckets become stale once their reset time elapses, even within 5 minutes.
        let amountSuite = "local.quotabar.agy-amount-stale." + UUID().uuidString
        let amountDefaults = UserDefaults(suiteName: amountSuite)!
        defer { amountDefaults.removePersistentDomain(forName: amountSuite) }
        let amountModel = AppModel(defaults: amountDefaults, locateCodex: { _ in nil }, locateAgy: { _ in nil })
        defer { amountModel.stop() }
        let nowDate = Date()
        amountModel.now = nowDate
        amountModel.antigravity = AntigravityReading(capturedAt: nowDate.addingTimeInterval(-30), groups: [
            AntigravityReading.Group(name: "Extra Models", buckets: [
                AntigravityReading.Bucket(id: "extra-credits", name: "Credits", window: "weekly",
                                          remainingFraction: nil, remainingAmount: 42, disabled: false,
                                          resetAt: nowDate.addingTimeInterval(600))
            ])
        ])
        try check(!amountModel.antigravityStale,
                  "amount-only Antigravity bucket with future reset stays fresh within 5 minutes")
        amountModel.antigravity = AntigravityReading(capturedAt: nowDate.addingTimeInterval(-30), groups: [
            AntigravityReading.Group(name: "Extra Models", buckets: [
                AntigravityReading.Bucket(id: "extra-credits", name: "Credits", window: "weekly",
                                          remainingFraction: nil, remainingAmount: 42, disabled: false,
                                          resetAt: nowDate.addingTimeInterval(-5))
            ])
        ])
        try check(amountModel.antigravityStale,
                  "amount-only Antigravity bucket becomes stale once its reset time elapses")

        // An expired amount-only bucket marks the panel stale without marking a fresh selected menu-bar window stale.
        amountModel.antigravity = AntigravityReading(capturedAt: nowDate.addingTimeInterval(-30), groups: [
            AntigravityReading.Group(name: "Gemini Models", buckets: [
                AntigravityReading.Bucket(id: "gemini-weekly", name: "Weekly", window: "weekly",
                                          remainingFraction: 0.80, resetAt: nowDate.addingTimeInterval(604_800)),
                AntigravityReading.Bucket(id: "extra-credits", name: "Credits", window: "weekly",
                                          remainingFraction: nil, remainingAmount: 42, disabled: false,
                                          resetAt: nowDate.addingTimeInterval(-5))
            ])
        ])
        let menuBarAgyRow = amountModel.statusRows(compact: false).first(where: { $0.provider == .antigravity })?.text ?? ""
        try check(amountModel.antigravityStale && !menuBarAgyRow.contains("Stale"),
                  "expired amount-only bucket marks panel stale without marking fresh menu-bar window stale")

        // A fresh statusLine reading arriving after a manual CLI refresh starts stays fresh even if the CLI request fails.
        let overlapDir = stopFolder.appendingPathComponent("overlap-cli-fail", isDirectory: true)
        let overlapSuite = "local.quotabar.agy-overlap-fail." + UUID().uuidString
        let overlapDefaults = UserDefaults(suiteName: overlapSuite)!
        defer { overlapDefaults.removePersistentDomain(forName: overlapSuite) }
        let overlapService = AntigravityServiceStub()
        let overlapModel = AppModel(defaults: overlapDefaults, cacheDirectory: overlapDir,
                                    locateCodex: { _ in nil },
                                    locateAgy: { _ in "/usr/bin/true" },
                                    fetchAntigravity: { try await overlapService.fetch($0) },
                                    terminateAntigravity: {})
        defer { overlapModel.stop() }
        overlapModel.refreshAntigravityManually()
        try await wait { await overlapService.count() == 1 }
        _ = try AntigravityCache.ingestStatusLine(
            Data("{\"conversation_id\":\"conv-live\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.84,\"reset_in_seconds\":604800}}}".utf8),
            to: overlapDir, now: Date().addingTimeInterval(1)
        )
        overlapModel.readAntigravityCache()
        await overlapService.complete(1, .failure(AntigravityError.rateLimited))
        try await wait { !overlapModel.antigravityRefreshing }
        let overlapMenuRow = overlapModel.statusRows(compact: false).first(where: { $0.provider == .antigravity })?.text ?? ""
        try check(overlapModel.antigravityError == AntigravityError.rateLimited.localizedDescription
                  && !overlapModel.antigravityStale
                  && !overlapMenuRow.contains("Stale"),
                  "manual CLI failure surfaces error in Settings without marking a newer statusLine reading stale")
        amountModel.antigravity = AntigravityReading(capturedAt: nowDate.addingTimeInterval(-30), groups: [
            AntigravityReading.Group(name: "Extra Models", buckets: [
                AntigravityReading.Bucket(id: "extra-disabled", name: "Disabled", window: "weekly",
                                          remainingFraction: nil, remainingAmount: 42, disabled: true,
                                          resetAt: nowDate.addingTimeInterval(-5))
            ])
        ])
        try check(!amountModel.antigravityStale,
                  "disabled Antigravity bucket with past reset time does not mark reading stale")

        // Manual refresh saves cache off the main actor so a contended lock never freezes UI responsiveness.
        let lockDir = stopFolder.appendingPathComponent("contended-lock-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockPath = lockDir.appendingPathComponent(".antigravity-quota.lock").path
        var heldLockFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK, S_IRUSR | S_IWUSR)
        defer { if heldLockFD >= 0 { _ = Darwin.close(heldLockFD) } }
        try check(heldLockFD >= 0, "acquired advisory cache lock for non-blocking main-actor check")
        let lockSuite = "local.quotabar.agy-lock-main." + UUID().uuidString
        let lockDefaults = UserDefaults(suiteName: lockSuite)!
        defer { lockDefaults.removePersistentDomain(forName: lockSuite) }
        let lockedReading = reading(fraction: 0.72, capturedAt: Date())
        let lockModel = AppModel(defaults: lockDefaults, cacheDirectory: lockDir,
                                 locateCodex: { _ in nil },
                                 locateAgy: { _ in "/usr/bin/true" },
                                 fetchAntigravity: { _ in lockedReading },
                                 terminateAntigravity: {})
        defer { lockModel.stop() }
        lockModel.refreshAntigravityManually()
        // If cache write ran on MainActor, this sleep + main-actor tick would stall until the 3s lock timeout.
        let mainCheckStart = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(nanoseconds: 60_000_000)
        let mainElapsed = ProcessInfo.processInfo.systemUptime - mainCheckStart
        let stillRefreshingWhileLocked = lockModel.antigravityRefreshing
        _ = Darwin.close(heldLockFD); heldLockFD = -1
        try await wait { !lockModel.antigravityRefreshing }
        try check(mainElapsed < 0.5 && stillRefreshingWhileLocked
                  && lockModel.antigravity?.windows.first?.percent == "72%"
                  && (try AntigravityCache.read(from: lockDir)).windows.first?.percent == "72%",
                  "manual Antigravity cache save runs off MainActor without blocking UI under lock contention")

        // Changing agyPath while manual cache save waits on a contended lock aborts the save before touching disk.
        heldLockFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK, S_IRUSR | S_IWUSR)
        try check(heldLockFD >= 0, "re-acquired advisory cache lock for invalidation race check")
        let staleRaceReading = reading(fraction: 0.11, capturedAt: Date().addingTimeInterval(2))
        let raceSuite = "local.quotabar.agy-lock-invalidate." + UUID().uuidString
        let raceDefaults = UserDefaults(suiteName: raceSuite)!
        defer { raceDefaults.removePersistentDomain(forName: raceSuite) }
        let raceModel = AppModel(defaults: raceDefaults, cacheDirectory: lockDir,
                                 locateCodex: { _ in nil },
                                 locateAgy: { _ in "/usr/bin/true" },
                                 fetchAntigravity: { _ in staleRaceReading },
                                 terminateAntigravity: {})
        defer { raceModel.stop() }
        raceModel.readAntigravityCache()
        raceModel.refreshAntigravityManually()
        try await Task.sleep(nanoseconds: 50_000_000)
        raceModel.agyPath = "/usr/bin/false"
        try await wait { !raceModel.antigravityRefreshing }
        _ = Darwin.close(heldLockFD); heldLockFD = -1
        raceModel.readAntigravityCache()
        try check(raceModel.antigravity?.windows.first?.percent == "72%"
                  && (try AntigravityCache.read(from: lockDir)).windows.first?.percent == "72%",
                  "switching agyPath while save awaits lock prevents obsolete reading from reaching disk or UI")

        // Real `/bin/sh -c "... --ingest-antigravity-statusline >/dev/null 2>&1 || :"` wrapper (which runs as
        // `bash` on macOS) resolves to the enclosing launch process so idle repeats never overwrite newer readings.
        if let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first {
            let shDir = stopFolder.appendingPathComponent("shell-wrapper-ingest", isDirectory: true)
            try FileManager.default.createDirectory(at: shDir, withIntermediateDirectories: true)
            let quotedExe = "'" + executablePath.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let quotedDir = "'" + shDir.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let wrappedCmd = "\(quotedExe) --ingest-antigravity-statusline --cache-dir \(quotedDir) >/dev/null 2>&1 || :"
            func runIngest(wrapped: Bool, payload: String) throws {
                let proc = Process()
                if wrapped {
                    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                    proc.arguments = ["-c", wrappedCmd]
                } else {
                    proc.executableURL = URL(fileURLWithPath: executablePath)
                    proc.arguments = ["--ingest-antigravity-statusline", "--cache-dir", shDir.path]
                }
                let stdinPipe = Pipe()
                proc.standardInput = stdinPipe
                try proc.run()
                stdinPipe.fileHandleForWriting.write(Data(payload.utf8))
                try stdinPipe.fileHandleForWriting.close()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    throw SelfChecks.CheckError.failed("shell-wrapped ingest exited with \(proc.terminationStatus)")
                }
            }
            try runIngest(wrapped: true, payload: "{\"session_id\":\"orig-shell\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}")
            try runIngest(wrapped: false, payload: "{\"session_id\":\"newer-session\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80}}}")
            try runIngest(wrapped: true, payload: "{\"session_id\":\"orig-shell\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}")
            try check((try AntigravityCache.read(from: shDir)).windows.first?.percent == "80%",
                      "documented /bin/sh -c statusLine wrapper deduplicates idle callbacks across macOS bash shims")
        }
    }
}
