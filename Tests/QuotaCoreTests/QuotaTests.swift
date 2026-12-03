import Foundation
import CoreGraphics
import QuotaCore
import Darwin

final class QuotaTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private func parse(_ json: String) throws -> [QuotaWindow] {
        try QuotaWindow.parse(Data(json.utf8)).windows
    }
    private func window(minutes: Int = 10080, remaining: Double = 83, reset: Date? = nil) -> QuotaWindow {
        QuotaWindow(id: "codex:\(minutes)", label: minutes == 10080 ? "Weekly" : "5h",
                    remaining: remaining, resetAt: reset, minutes: minutes)
    }

    func testActualWeeklyShapeAndMapDeduplication() throws {
        let json = """
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080,"resetsAt":1800000000}},
         "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080,"resetsAt":1800000000},"secondary":null}}}
        """
        let windows = try parse(json)
        expectEqual(windows.count, 1)
        expectEqual(windows[0].label, "Weekly")
        expectEqual(windows[0].percent, "83%")
        expectEqual(windows[0].id, "codex:10080")
    }

    func testLegacyAndMultipleWindows() throws {
        let windows = try parse("""
        {"rateLimits":{"primary":{"usedPercent":10.5,"windowDurationMins":300,"resetsAt":null},
         "secondary":{"usedPercent":70,"windowDurationMins":10080,"resetsAt":1800000000}}}
        """)
        expectEqual(windows.count, 2)
        expectEqual(windows[0].remaining, 89.5)
        expectFalse(DisplaySettings().selects(windows[0]))
        expectTrue(DisplaySettings().selects(windows[1]))
        expectNil(windows[0].resetAt)
    }

    func testMalformedAndEmptyResponsesFailRatherThanZero() {
        for json in ["{}", "{", "{\"rateLimits\":{\"primary\":{\"usedPercent\":101}}}",
                     "{\"rateLimits\":{\"primary\":{\"usedPercent\":-1}}}",
                     "{\"rateLimits\":{\"primary\":{\"windowDurationMins\":10080}}}"] {
            expectThrows(try parse(json), json)
        }
    }

    func testBoundaryPercentages() throws {
        let windows = try parse("""
        {"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300},"secondary":{"usedPercent":0,"windowDurationMins":10080}}}
        """)
        expectEqual(windows.map(\.percent), ["0%", "100%"])
    }

    func testUnknownDurationAndMultipleBuckets() throws {
        let windows = try parse("""
        {"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":10}},"review":{"limitName":"Review","primary":{"usedPercent":20,"windowDurationMins":60}}}}
        """)
        expectEqual(windows.map(\.label), ["Primary", "Review · 1h"])
        expectFalse(windows.contains { DisplaySettings().selects($0) })
    }

    func testCountdownBoundaries() {
        expectEqual(QuotaDisplay.countdown(to: nil, now: now), "Reset unknown")
        expectEqual(QuotaDisplay.countdown(to: now, now: now), "Reset pending")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(-100), now: now), "Reset pending")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(1), now: now), "1m")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(3660), now: now), "1h 1m")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(270000), now: now), "3d 3h")
        expectEqual(QuotaDisplay.countdown(to: Date.distantFuture, now: now), "Reset unknown")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(1e20), now: now), "Reset unknown")
    }

    func testTitleTogglesAndStale() {
        let w = window(reset: now.addingTimeInterval(3600))
        func title(_ settings: DisplaySettings, stale: Bool = false) -> String {
            QuotaDisplay.title(windows: [w], settings: settings, now: now, stale: stale, hasLoaded: true, loading: false)
        }
        expectEqual(title(DisplaySettings()), "Weekly: 83% · 1h 0m")
        expectEqual(title(DisplaySettings(showCountdown: false), stale: true), "Weekly: 83% · Stale")
        expectEqual(title(DisplaySettings(showQuota: false)), "Weekly: 1h 0m")
        expectEqual(title(DisplaySettings(showQuota: false, showCountdown: false)), "")
        expectEqual(title(DisplaySettings(selectedIDs: [])), "")
    }

    func testUnavailableDoesNotInventWeekly() {
        expectEqual(QuotaDisplay.title(windows: [window(minutes: 300)], settings: DisplaySettings(),
                                          now: now, stale: false, hasLoaded: true, loading: false), "Weekly: Unavailable")
        expectEqual(QuotaDisplay.title(windows: [], settings: DisplaySettings(), now: now,
                                          stale: false, hasLoaded: false, loading: false), "Unavailable")
        expectEqual(QuotaDisplay.title(windows: [], settings: DisplaySettings(), now: now,
                                          stale: false, hasLoaded: false, loading: true), "Loading…")
    }

    func testUnavailableStillReportsStaleAndRestriction() {
        let missing = QuotaDisplay.title(windows: [window(minutes: 300)], settings: DisplaySettings(),
            now: now, stale: true, hasLoaded: true, loading: false, blocked: true)
        expectEqual(missing, "Weekly: Unavailable · Restricted · Stale")
        expectEqual(QuotaDisplay.title(windows: [window()], settings: DisplaySettings(selectedIDs: ["missing"]),
            now: now, stale: true, hasLoaded: true, loading: false), "Selected window unavailable · Stale")
        expectEqual(QuotaDisplay.title(windows: [window()], settings: DisplaySettings(selectedIDs: []),
            now: now, stale: true, hasLoaded: true, loading: false, blocked: true), "")
    }

    func testRestrictionIsNotInferredFromPercentage() throws {
        let result = try QuotaWindow.parse(Data("""
        {"ordinaryUsageAllowed":false,"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":10080}}}
        """.utf8))
        expectEqual(result.ordinaryUsageAllowed, false)
        expectTrue(QuotaDisplay.title(windows: result.windows, settings: DisplaySettings(), now: now,
                                         stale: false, hasLoaded: true, loading: false, blocked: true).contains("Restricted"))
    }

    func testCreditsParsingAndFormatting() throws {
        let result = try QuotaWindow.parse(Data("""
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300},
         "credits":{"hasCredits":true,"unlimited":false,"balance":"56321.4375705000"}},
         "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":300},
         "credits":{"hasCredits":true,"unlimited":false,"balance":"56321.4375705000"}}}}
        """.utf8))
        expectEqual(result.credits?.isAvailable, true)
        expectEqual(result.credits?.panelValue, "56,321 credits")
        expectEqual(result.credits?.menuValue, "56,321")
        expectEqual(result.credits?.compactMenuValue, "56,321 cr")
        expectEqual(result.credits?.detailText, "Purchased credits balance: 56,321.44 credits")

        let one = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "1.0")
        expectEqual(one.panelValue, "1 credit")
        expectEqual(one.detailText, "Purchased credits balance: 1 credit")

        let small = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "0.4")
        expectEqual(small.panelValue, "<1 credit")
        expectEqual(small.menuValue, "<1")
        expectEqual(small.compactMenuValue, "<1 cr")

        let zero = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "0")
        expectEqual(zero.panelValue, "0 credits")
        expectEqual(zero.compactMenuValue, "0 cr")

        let hidden = CreditsSnapshot(hasCredits: true, unlimited: false, balance: nil)
        expectEqual(hidden.panelValue, "Available")
        expectEqual(hidden.compactMenuValue, "Credits")

        let unlimited = CreditsSnapshot(hasCredits: false, unlimited: true, balance: nil)
        expectEqual(unlimited.isAvailable, true)
        expectEqual(unlimited.panelValue, "Unlimited")
        expectEqual(unlimited.compactMenuValue, "Unlimited")

        let unavailable = CreditsSnapshot(hasCredits: false, unlimited: false, balance: "100")
        expectEqual(unavailable.isAvailable, false)

        let creditsOnly = try QuotaWindow.parse(Data("""
        {"rateLimits":{"credits":{"hasCredits":true,"unlimited":false,"balance":"42"}}}
        """.utf8))
        expectTrue(creditsOnly.windows.isEmpty)
        expectEqual(creditsOnly.credits?.panelValue, "42 credits")

        let depletedCreditsOnly = try QuotaWindow.parse(Data("""
        {"rateLimits":{"credits":{"hasCredits":false,"unlimited":false,"balance":"0"}}}
        """.utf8))
        expectTrue(depletedCreditsOnly.windows.isEmpty)
        expectEqual(depletedCreditsOnly.credits?.isAvailable, false)

        // Explicit depleted codex bucket credits stay authoritative and are not overridden by other buckets.
        let codexDepletedWithOtherBucket = try QuotaWindow.parse(Data("""
        {"rateLimits":{"limitId":"codex","credits":{"hasCredits":false,"unlimited":false,"balance":"0"}},
         "rateLimitsByLimitId":{
           "codex":{"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"secondary":{"usedPercent":100,"windowDurationMins":10080}},
           "other":{"credits":{"hasCredits":true,"unlimited":false,"balance":"50"}}}}
        """.utf8))
        expectEqual(codexDepletedWithOtherBucket.credits?.isAvailable, false)

        // Numeric balance decodes cleanly, out-of-range/hex balances fall back safely, and a malformed
        // credits object never prevents decoding valid subscription windows.
        let numericBalance = try QuotaWindow.parse(Data("""
        {"rateLimits":{"secondary":{"usedPercent":17,"windowDurationMins":10080},
                       "credits":{"hasCredits":true,"unlimited":false,"balance":12}}}
        """.utf8))
        expectEqual(numericBalance.windows.first?.percent, "83%")
        expectEqual(numericBalance.credits?.panelValue, "12 credits")

        let malformedCredits = try QuotaWindow.parse(Data("""
        {"rateLimits":{"secondary":{"usedPercent":25,"windowDurationMins":10080},
                       "credits":{"hasCredits":"unexpected","balance":["bad"]}}}
        """.utf8))
        expectEqual(malformedCredits.windows.first?.percent, "75%")
        expectNil(malformedCredits.credits)

        expectEqual(CreditsSnapshot(hasCredits: true, unlimited: false, balance: "1e308").panelValue, "Available")
        expectEqual(CreditsSnapshot(hasCredits: true, unlimited: false, balance: "0x1p3").panelValue, "Available")
    }

    func testCreditsMenuBarDisplay() {
        let w = window(reset: now.addingTimeInterval(3600))
        let credits = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "56321.44")
        let unlimited = CreditsSnapshot(hasCredits: false, unlimited: true, balance: nil)

        // Off by default.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: true, credits: credits), "83% · 1h 0m")
        // Weekly + Credits enabled.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: true, credits: credits),
                    "Weekly: 83% · 1h 0m | Credits: 56,321")
        // Weekly + Credits enabled, but account has no credits -> clean Weekly only.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: true, credits: nil), "83% · 1h 0m")
        // Standalone Credits (compact & full).
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: true, credits: credits), "56,321 cr")
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: false, credits: credits), "Credits: 56,321 credits")
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false,
                                       compactSingleWindow: true, credits: unlimited), "Unlimited")
        // Standalone available Credits does not show ordinary-subscription "Restricted" flag.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false, blocked: true,
                                       compactSingleWindow: true, credits: credits), "56,321 cr")
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: true, hasLoaded: true, loading: false, blocked: true,
                                       compactSingleWindow: true, credits: credits), "56,321 cr · Stale")
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(showCredits: true), now: now,
                                       stale: false, hasLoaded: true, loading: false, blocked: true,
                                       compactSingleWindow: true, credits: credits),
                    "Weekly: 83% · 1h 0m | Credits: 56,321 · Restricted")
        // Standalone Credits unavailable retains flags.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(selectedIDs: [], showCredits: true), now: now,
                                       stale: true, hasLoaded: true, loading: false, blocked: true,
                                       compactSingleWindow: true, credits: nil), "Credits: Unavailable · Restricted · Stale")
        // Countdown-only mode omits Credits; icon-only mode returns empty.
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(showQuota: false, showCountdown: true, selectedIDs: [], showCredits: true),
                                       now: now, stale: false, hasLoaded: true, loading: false, credits: credits), "")
        expectEqual(QuotaDisplay.title(windows: [w], settings: DisplaySettings(showQuota: false, showCountdown: false, selectedIDs: nil, showCredits: true),
                                       now: now, stale: false, hasLoaded: true, loading: false, credits: credits), "")
    }

    func testAntigravityParsingAndWindows() throws {
        let json = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly",
             "remaining_fraction":0.886,"reset_time":"2026-12-08T06:03:48Z"},
            {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h",
             "remaining_fraction":0,"reset_time":"2026-12-02T18:00:44.500Z"}]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly",
             "remaining_fraction":0.364,"reset_time":"1970-01-01T00:00:00Z"},
            {"id":"disabled-bucket","name":"Disabled","window":"weekly",
             "remaining_fraction":0.5,"enabled":false},
            {"id":"amount-only","name":"Bonus","window":"other",
             "remaining_amount":42}]}]}}}
        """
        let reading = try AntigravityReading.parse(Data(json.utf8), capturedAt: now)
        expectEqual(reading.capturedAt, now)
        expectEqual(reading.groups.count, 2)
        expectEqual(reading.windows.map(\.id), ["antigravity:gemini-weekly", "antigravity:gemini-5h", "antigravity:3p-weekly"])
        expectEqual(reading.windows.map(\.label), ["Gemini Weekly", "Gemini 5h", "Claude and GPT models Weekly"])
        expectEqual(reading.windows.map(\.percent), ["89%", "0%", "36%"])
        expectTrue(reading.windows[0].resetAt != nil)
        expectTrue(reading.windows[1].resetAt != nil)
        expectNil(reading.windows[2].resetAt)
        expectEqual(reading.groups[1].buckets[1].disabled, true)
        expectEqual(reading.groups[1].buckets[2].remainingAmount, 42)
    }

    func testAntigravityStatusLineAndCache() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Initializing payload without quota returns nil and leaves cache absent.
        let initPayload = Data("{\"email\":\"private@example.com\",\"agent_state\":\"initializing\"}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(initPayload, to: dir, now: now), false)
        expectFalse(FileManager.default.fileExists(atPath: AntigravityCache.fileURL(in: dir).path))

        // Full statusLine payload strips email/cwd/transcript_path and maps canonical groups + windows.
        let payload1 = Data("""
        {
          "email": "secret-user@example.com",
          "plan_tier": "Pro",
          "cwd": "/Users/secret/project",
          "transcript_path": "/Users/secret/transcript.jsonl",
          "conversation_id": "conv-secret-123",
          "quota": {
            "gemini-weekly": {"remaining_fraction": 0.89, "reset_time": "2026-12-08T06:03:48Z", "reset_in_seconds": 500000},
            "gemini-5h": {"remaining_fraction": 0.96, "reset_in_seconds": 7200},
            "3p-weekly": {"remaining_fraction": 0.36, "reset_time": "2026-12-08T09:45:31Z"},
            "3p-5h": {"remaining_fraction": 0.87, "reset_time": "2026-12-02T19:34:14Z"}
          }
        }
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payload1, to: dir, now: now, throttleSeconds: 30), true)

        let rawFile = try String(contentsOf: AntigravityCache.fileURL(in: dir), encoding: .utf8)
        expectFalse(rawFile.contains("secret-user"))
        expectFalse(rawFile.contains("transcript.jsonl"))
        expectFalse(rawFile.contains("conv-secret-123"))
        expectFalse(rawFile.contains("/Users/secret"))

        let attrs = try FileManager.default.attributesOfItem(atPath: AntigravityCache.fileURL(in: dir).path)
        expectEqual((attrs[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)

        let cached = try AntigravityCache.read(from: dir)
        expectEqual(cached.groups.map(\.name), ["Gemini Models", "Claude and GPT models"])
        expectEqual(cached.windows.map(\.id), [
            "antigravity:gemini-weekly", "antigravity:gemini-5h",
            "antigravity:3p-weekly", "antigravity:3p-5h"
        ])
        expectEqual(cached.windows.map(\.percent), ["89%", "96%", "36%", "87%"])
        expectEqual(cached.windows[1].resetAt, now.addingTimeInterval(7200))

        // Unchanged quota from another session within 30s throttle window is skipped (even with minor reset_in_seconds drift).
        let payloadSame = Data("""
        {"quota": {
          "gemini-weekly": {"remaining_fraction": 0.89, "reset_time": "2026-12-08T06:03:48Z"},
          "gemini-5h": {"remaining_fraction": 0.96, "reset_in_seconds": 7198},
          "3p-weekly": {"remaining_fraction": 0.36, "reset_time": "2026-12-08T09:45:31Z"},
          "3p-5h": {"remaining_fraction": 0.87, "reset_time": "2026-12-02T19:34:14Z"}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payloadSame, to: dir, now: now.addingTimeInterval(2), throttleSeconds: 30), false)

        // Repeating unchanged quota from the same session never advances capturedAt (even after throttleSeconds).
        let payloadSameLater = Data("""
        {"quota": {
          "gemini-weekly": {"remaining_fraction": 0.89, "reset_time": "2026-12-08T06:03:48Z"},
          "gemini-5h": {"remaining_fraction": 0.96, "reset_in_seconds": 7165},
          "3p-weekly": {"remaining_fraction": 0.36, "reset_time": "2026-12-08T09:45:31Z"},
          "3p-5h": {"remaining_fraction": 0.87, "reset_time": "2026-12-02T19:34:14Z"}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payloadSameLater, to: dir, now: now.addingTimeInterval(35), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: dir).capturedAt, now)

        // A newly opened session reporting fresh quota after throttleSeconds updates capturedAt.
        let payloadNewSession = Data("""
        {"conversation_id": "conv-fresh-session", "quota": {
          "gemini-weekly": {"remaining_fraction": 0.89, "reset_time": "2026-12-08T06:03:48Z"},
          "gemini-5h": {"remaining_fraction": 0.96, "reset_in_seconds": 7165},
          "3p-weekly": {"remaining_fraction": 0.36, "reset_time": "2026-12-08T09:45:31Z"},
          "3p-5h": {"remaining_fraction": 0.87, "reset_time": "2026-12-02T19:34:14Z"}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payloadNewSession, to: dir, now: now.addingTimeInterval(35), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).capturedAt, now.addingTimeInterval(35))

        // Quota value change writes immediately even within the throttle window.
        let payloadChanged = Data("""
        {"quota": {"gemini-weekly": {"remaining_fraction": 0.88, "reset_time": "2026-12-08T06:03:48Z"}}}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payloadChanged, to: dir, now: now.addingTimeInterval(36), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "88%")

        // Empty quota payload does not overwrite the existing cached reading.
        expectEqual(try AntigravityCache.ingestStatusLine(initPayload, to: dir, now: now.addingTimeInterval(40)), false)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "88%")

        // Older statusLine or manual cache writes with different values never overwrite a newer cached reading.
        let payloadOlder = Data("""
        {"quota": {"gemini-weekly": {"remaining_fraction": 0.90, "reset_time": "2026-12-08T06:03:48Z"}}}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(payloadOlder, to: dir, now: now.addingTimeInterval(10), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "88%")

        let olderManual = try AntigravityReading.parseStatusLine(payloadOlder, capturedAt: now.addingTimeInterval(20))!
        expectEqual(try AntigravityCache.write(olderManual, to: dir), false)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "88%")

        // Concurrent writers serialize via file lock and keep the newest timestamp.
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "quotabar.test.cache.race", attributes: .concurrent)
        let baseDate = now
        for offset in stride(from: 40, through: 55, by: 1) {
            group.enter()
            queue.async {
                let fraction = Double(offset) / 100.0
                let payload = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":\(fraction)}}}".utf8)
                _ = try? AntigravityCache.ingestStatusLine(payload, to: dir, now: baseDate.addingTimeInterval(TimeInterval(offset)), throttleSeconds: 0)
                group.leave()
            }
        }
        group.wait()
        let finalCached = try AntigravityCache.read(from: dir)
        expectEqual(finalCached.capturedAt, now.addingTimeInterval(55))
        expectEqual(finalCached.windows.first?.percent, "55%")

        // Clock rollback recovery: a cache timestamp far in the future is replaced by fresh statusLine and manual writes.
        let futurePayload = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.90}}}".utf8)
        let futureTime = now.addingTimeInterval(3600)
        expectEqual(try AntigravityCache.ingestStatusLine(futurePayload, to: dir, now: futureTime, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "90%")

        let recoveredPayload = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.20}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(recoveredPayload, to: dir, now: now.addingTimeInterval(60), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "20%")
        expectEqual(try AntigravityCache.read(from: dir).capturedAt, now.addingTimeInterval(60))

        // Even an identical value heals a future-dated timestamp back to current time.
        let futureSame = try AntigravityReading.parseStatusLine(recoveredPayload, capturedAt: futureTime)!
        expectEqual(try AntigravityCache.write(futureSame, to: dir, now: futureTime), true)
        expectEqual(try AntigravityCache.ingestStatusLine(recoveredPayload, to: dir, now: now.addingTimeInterval(70), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).capturedAt, now.addingTimeInterval(70))

        // Manual write also recovers from a future-dated cache.
        expectEqual(try AntigravityCache.write(futureSame, to: dir, now: futureTime), true)
        let manualRecovered = try AntigravityReading.parseStatusLine(Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.33}}}".utf8),
                                                                    capturedAt: now.addingTimeInterval(80))!
        expectEqual(try AntigravityCache.write(manualRecovered, to: dir, now: now.addingTimeInterval(80)), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "33%")

        // Idle session repeating its unchanged quota after a fresh CLI refresh must not overwrite the CLI balance.
        let sessionAPayload = Data("""
        {"conversation_id":"conv-idle-secret","quota":{"gemini-weekly":{"remaining_fraction":0.85}}}
        """.utf8)
        let t100 = now.addingTimeInterval(100)
        expectEqual(try AntigravityCache.ingestStatusLine(sessionAPayload, to: dir, now: t100, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "85%")

        // Privacy: sidecar session state uses hashed keys (0600) and never stores raw conversation_id.
        let stateURL = dir.appendingPathComponent(".antigravity-statusline-state.json")
        let stateText = try String(contentsOf: stateURL, encoding: .utf8)
        expectFalse(stateText.contains("conv-idle-secret"))
        let stateAttrs = try FileManager.default.attributesOfItem(atPath: stateURL.path)
        expectEqual((stateAttrs[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)

        let cliFreshTime = now.addingTimeInterval(160)
        let cliFresh = try AntigravityReading.parseStatusLine(
            Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80}}}".utf8),
            capturedAt: cliFreshTime
        )!
        expectEqual(try AntigravityCache.write(cliFresh, to: dir, now: cliFreshTime), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "80%")

        // Later UI state change in Session A re-emits unchanged 85% -> ignored, 80% CLI reading & timestamp preserved.
        expectEqual(try AntigravityCache.ingestStatusLine(sessionAPayload, to: dir, now: now.addingTimeInterval(220), throttleSeconds: 30), false)
        let afterIdleRepeat = try AntigravityCache.read(from: dir)
        expectEqual(afterIdleRepeat.windows.first?.percent, "80%")
        expectEqual(afterIdleRepeat.capturedAt, cliFreshTime)

        // When Session A genuinely fetches a new quota value (74%), it updates the cache immediately.
        let sessionANew = Data("""
        {"conversation_id":"conv-idle-secret","quota":{"gemini-weekly":{"remaining_fraction":0.74}}}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(sessionANew, to: dir, now: now.addingTimeInterval(230), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "74%")

        // Failed cache write (e.g. immutable target file) must not record session state before save succeeds.
        let cachePath = AntigravityCache.fileURL(in: dir).path
        let lockedPayload = Data("""
        {"conversation_id":"conv-idle-secret","quota":{"gemini-weekly":{"remaining_fraction":0.66}}}
        """.utf8)
        if chflags(cachePath, UInt32(UF_IMMUTABLE)) == 0 {
            defer { _ = chflags(cachePath, 0) }
            expectThrows(try AntigravityCache.ingestStatusLine(lockedPayload, to: dir, now: now.addingTimeInterval(240), throttleSeconds: 30))
            _ = chflags(cachePath, 0)
            // Retrying the same payload once writable must succeed instead of being rejected as a stale repeat.
            expectEqual(try AntigravityCache.ingestStatusLine(lockedPayload, to: dir, now: now.addingTimeInterval(245), throttleSeconds: 30), true)
            expectEqual(try AntigravityCache.read(from: dir).windows.first?.percent, "66%")
        }

        // Bucket order differences between manual CLI refresh and statusLine still compare equal.
        let reversedManualTime = now.addingTimeInterval(260)
        let reversedManual = AntigravityReading(capturedAt: reversedManualTime, groups: [
            AntigravityReading.Group(name: "Gemini Models", buckets: [
                AntigravityReading.Bucket(id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h",
                                          remainingFraction: 0.91, resetAt: nil),
                AntigravityReading.Bucket(id: "gemini-weekly", name: "Weekly Limit Remaining", window: "weekly",
                                          remainingFraction: 0.66, resetAt: nil)
            ])
        ])
        expectEqual(try AntigravityCache.write(reversedManual, to: dir, now: reversedManualTime), true)
        let twoBucketSession = Data("""
        {"conversation_id":"conv-order-test","quota":{
          "gemini-weekly":{"remaining_fraction":0.66},
          "gemini-5h":{"remaining_fraction":0.91}
        }}
        """.utf8)
        // First sample matches reversedManual despite reversed order -> throttled within 30s and registered.
        expectEqual(try AntigravityCache.ingestStatusLine(twoBucketSession, to: dir, now: now.addingTimeInterval(265), throttleSeconds: 30), false)
        // Replaying the same unchanged session every 30s for 6 minutes never advances capturedAt.
        for offset in stride(from: 295, through: 625, by: 30) {
            expectEqual(try AntigravityCache.ingestStatusLine(twoBucketSession, to: dir, now: now.addingTimeInterval(Double(offset)), throttleSeconds: 30), false)
        }
        expectEqual(try AntigravityCache.read(from: dir).capturedAt, reversedManualTime)

        // Out-of-range reset_in_seconds and corrupted huge cached resetAt are sanitized safely to nil ("Reset unknown").
        let hugeResetDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: hugeResetDir) }
        let hugeResetPayload = Data("""
        {"quota":{"gemini-weekly":{"remaining_fraction":0.5,"reset_in_seconds":1e30}}}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(hugeResetPayload, to: hugeResetDir, now: now, throttleSeconds: 30), true)
        let hugeResetCached = try AntigravityCache.read(from: hugeResetDir)
        expectNil(hugeResetCached.windows.first?.resetAt)
        expectEqual(QuotaDisplay.countdown(to: hugeResetCached.windows.first?.resetAt, now: now), "Reset unknown")

        let poisonedCache = Data("""
        {"capturedAt":\(now.timeIntervalSince1970),"groups":[{"name":"Gemini Models","buckets":[
          {"id":"gemini-weekly","name":"Weekly","window":"weekly","remainingFraction":0.5,"disabled":false,"resetAt":1e20}
        ]}]}
        """.utf8)
        try poisonedCache.write(to: AntigravityCache.fileURL(in: hugeResetDir))
        let sanitizedPoison = try AntigravityCache.read(from: hugeResetDir)
        expectNil(sanitizedPoison.windows.first?.resetAt)
        expectEqual(QuotaDisplay.countdown(to: sanitizedPoison.windows.first?.resetAt, now: now), "Reset unknown")

        // Reaching reset_in_seconds == 0 preserves the elapsed resetAt ("Reset pending") without advancing capturedAt,
        // even when replayed many seconds later or after a newer CLI balance is saved.
        let zeroResetDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: zeroResetDir) }
        let resetOne = Data("{\"conversation_id\":\"conv-zero\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":1}}}".utf8)
        let resetZero = Data("{\"conversation_id\":\"conv-zero\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":0}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(resetOne, to: zeroResetDir, now: now, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(resetZero, to: zeroResetDir, now: now.addingTimeInterval(1), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.ingestStatusLine(resetZero, to: zeroResetDir, now: now.addingTimeInterval(15), throttleSeconds: 30), false)
        let zeroCached = try AntigravityCache.read(from: zeroResetDir)
        expectEqual(zeroCached.capturedAt, now)
        expectEqual(zeroCached.windows.first?.resetAt, now.addingTimeInterval(1))
        expectEqual(QuotaDisplay.countdown(to: zeroCached.windows.first?.resetAt, now: now.addingTimeInterval(15)), "Reset pending")

        let cliAfterZeroTime = now.addingTimeInterval(20)
        let cliAfterZero = try AntigravityReading.parseStatusLine(
            Data("{\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.80,\"reset_in_seconds\":0}}}".utf8),
            capturedAt: cliAfterZeroTime
        )!
        expectEqual(try AntigravityCache.write(cliAfterZero, to: zeroResetDir, now: cliAfterZeroTime), true)
        expectEqual(try AntigravityCache.ingestStatusLine(resetZero, to: zeroResetDir, now: now.addingTimeInterval(40), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: zeroResetDir).windows.first?.percent, "80%")
        expectEqual(try AntigravityCache.read(from: zeroResetDir).capturedAt, cliAfterZeroTime)

        // A genuine reset with a new future reset_in_seconds updates immediately.
        let resetFresh = Data("{\"conversation_id\":\"conv-zero\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":1.0,\"reset_in_seconds\":18000}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(resetFresh, to: zeroResetDir, now: now.addingTimeInterval(50), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: zeroResetDir).windows.first?.percent, "100%")

        // Replaying an identical positive reset_in_seconds payload never shifts resetAt or overwrites a newer balance,
        // even after the original deadline passes (no payload evidence of a reset).
        let frozenRelDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: frozenRelDir) }
        let frozenRel = Data("{\"session_id\":\"conv-frozen-rel\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":7200}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(frozenRel, to: frozenRelDir, now: now, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(frozenRel, to: frozenRelDir, now: now.addingTimeInterval(12), throttleSeconds: 30), false)
        let frozenCached = try AntigravityCache.read(from: frozenRelDir)
        expectEqual(frozenCached.capturedAt, now)
        expectEqual(frozenCached.windows.first?.resetAt, now.addingTimeInterval(7200))

        let cliMidTime = now.addingTimeInterval(15)
        let cliMid = try AntigravityReading.parseStatusLine(
            Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80,\"reset_in_seconds\":7200}}}".utf8),
            capturedAt: cliMidTime
        )!
        expectEqual(try AntigravityCache.write(cliMid, to: frozenRelDir, now: cliMidTime), true)
        expectEqual(try AntigravityCache.ingestStatusLine(frozenRel, to: frozenRelDir, now: now.addingTimeInterval(7205), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: frozenRelDir).windows.first?.percent, "80%")

        // Equivalent countdown ticks update the stored raw digest so a later frozen repeat cannot drift and overwrite CLI cache,
        // while an observed rollover (counting down to 0 and then jumping back to a full window) IS accepted.
        let driftDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: driftDir) }
        let tick7200 = Data("{\"session_id\":\"conv-drift\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":7200}}}".utf8)
        let tick7190 = Data("{\"session_id\":\"conv-drift\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":7190}}}".utf8)
        let tickZero = Data("{\"session_id\":\"conv-drift\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":0}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(tick7200, to: driftDir, now: now, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(tick7190, to: driftDir, now: now.addingTimeInterval(10), throttleSeconds: 30), false)
        let cliDrift = try AntigravityReading.parseStatusLine(
            Data("{\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.80,\"reset_in_seconds\":7200}}}".utf8),
            capturedAt: now.addingTimeInterval(15)
        )!
        expectEqual(try AntigravityCache.write(cliDrift, to: driftDir, now: now.addingTimeInterval(15)), true)
        expectEqual(try AntigravityCache.ingestStatusLine(tick7190, to: driftDir, now: now.addingTimeInterval(20), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: driftDir).windows.first?.percent, "80%")

        // Counting down to 0 and then rolling over to a new 7200s window is observed as a payload change and updates cache.
        expectEqual(try AntigravityCache.ingestStatusLine(tickZero, to: driftDir, now: now.addingTimeInterval(7200), throttleSeconds: 30), false)
        let rolloverTime = now.addingTimeInterval(7205)
        expectEqual(try AntigravityCache.ingestStatusLine(tick7200, to: driftDir, now: rolloverTime, throttleSeconds: 30), true)
        let rolledCached = try AntigravityCache.read(from: driftDir)
        expectEqual(rolledCached.capturedAt, rolloverTime)
        expectEqual(rolledCached.windows.first?.resetAt, rolloverTime.addingTimeInterval(7200))

        // Declining commit right at rename leaves the target cache untouched and removes the temp file.
        let commitDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: commitDir) }
        let declined = try AntigravityCache.write(reversedManual, to: commitDir, now: reversedManualTime,
                                                  commit: { _ in false })
        expectEqual(declined, false)
        expectFalse(FileManager.default.fileExists(atPath: AntigravityCache.fileURL(in: commitDir).path))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: commitDir.path)) ?? []
        expectFalse(leftovers.contains { $0.hasSuffix(".tmp") })

        // Quiet open session stays tracked across many intervening conversations without being evicted.
        let lruDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: lruDir) }
        let quietOld = Data("""
        {"conversation_id":"conv-quiet-old","quota":{"gemini-weekly":{"remaining_fraction":0.85}}}
        """.utf8)
        var t = now.addingTimeInterval(400)
        expectEqual(try AntigravityCache.ingestStatusLine(quietOld, to: lruDir, now: t, throttleSeconds: 30), true)
        for idx in 1...40 {
            t = t.addingTimeInterval(1)
            let other = Data("""
            {"conversation_id":"conv-other-\(idx)","quota":{"gemini-weekly":{"remaining_fraction":0.70}}}
            """.utf8)
            _ = try AntigravityCache.ingestStatusLine(other, to: lruDir, now: t, throttleSeconds: 30)
        }
        t = t.addingTimeInterval(1)
        expectEqual(try AntigravityCache.ingestStatusLine(quietOld, to: lruDir, now: t, throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.read(from: lruDir).windows.first?.percent, "70%")

        // Alternating unchanged callbacks across multiple tracked sessions throttle sidecar writes too.
        let sidecarURL = lruDir.appendingPathComponent(".antigravity-statusline-state.json")
        let sidecarBefore = try FileManager.default.attributesOfItem(atPath: sidecarURL.path)[.systemFileNumber] as? UInt64
        t = t.addingTimeInterval(1)
        expectEqual(try AntigravityCache.ingestStatusLine(quietOld, to: lruDir, now: t, throttleSeconds: 30), false)
        let lastOther = Data("{\"conversation_id\":\"conv-other-40\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.70}}}".utf8)
        t = t.addingTimeInterval(1)
        expectEqual(try AntigravityCache.ingestStatusLine(lastOther, to: lruDir, now: t, throttleSeconds: 30), false)
        let sidecarAfter = try FileManager.default.attributesOfItem(atPath: sidecarURL.path)[.systemFileNumber] as? UInt64
        expectEqual(sidecarBefore, sidecarAfter)

        // Separate pre-conversation anonymous agy launches (distinct fallbackSessionID) do not collide on one bucket.
        let anonDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: anonDir) }
        let anonPayload = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_time\":\"2026-12-08T06:03:48Z\"}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(anonPayload, to: anonDir, now: now, throttleSeconds: 30,
                                                          fallbackSessionID: "proc:1001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(anonPayload, to: anonDir, now: now.addingTimeInterval(360), throttleSeconds: 30,
                                                          fallbackSessionID: "proc:1001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: anonDir).capturedAt, now)
        let launch2Time = now.addingTimeInterval(365)
        expectEqual(try AntigravityCache.ingestStatusLine(anonPayload, to: anonDir, now: launch2Time, throttleSeconds: 30,
                                                          fallbackSessionID: "proc:2002:465.0"), true)
        expectEqual(try AntigravityCache.read(from: anonDir).capturedAt, launch2Time)
        expectTrue(AntigravityCache.callerLaunchIdentifier()?.hasPrefix("proc:") == true)

        // When a conversation_id appears inside an existing agy launch, its unchanged pre-conversation
        // quota carries deduplication state forward and must not overwrite a fresher reading from another launch.
        let transitionDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: transitionDir) }
        let preConv85 = Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        let other80 = Data("{\"conversation_id\":\"fresh-other-session\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80}}}".utf8)
        let firstConv85 = Data("{\"conversation_id\":\"first-conversation-in-launch\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(preConv85, to: transitionDir, now: now,
                                                          fallbackSessionID: "proc:3003:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(other80, to: transitionDir, now: now.addingTimeInterval(1),
                                                          fallbackSessionID: "proc:3004:101.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(firstConv85, to: transitionDir, now: now.addingTimeInterval(2),
                                                          fallbackSessionID: "proc:3003:100.0"), false)
        expectEqual(try AntigravityCache.read(from: transitionDir).windows.first?.percent, "80%")

        // Switching conversations inside an existing agy launch also preserves launch deduplication state.
        let switchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: switchDir) }
        let origConv85 = Data("{\"conversation_id\":\"original\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        let newConv85 = Data("{\"conversation_id\":\"new\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(origConv85, to: switchDir, now: now,
                                                          fallbackSessionID: "proc:5001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(other80, to: switchDir, now: now.addingTimeInterval(330),
                                                          fallbackSessionID: "proc:5002:200.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(newConv85, to: switchDir, now: now.addingTimeInterval(360),
                                                          fallbackSessionID: "proc:5001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: switchDir).windows.first?.percent, "80%")

        // Returning to a previously visited conversation inside the same launch deduplicates against both
        // the launch's latest sample (80%) and the conversation's own history (85%), and records the
        // deduplicated sample on the active conversation so later switches cannot replay it.
        let convA85 = Data("{\"conversation_id\":\"a\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        let convB80 = Data("{\"conversation_id\":\"b\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80}}}".utf8)
        let convB70 = Data("{\"conversation_id\":\"b\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.70}}}".utf8)
        let convC75 = Data("{\"conversation_id\":\"c\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.75}}}".utf8)
        let convA80 = Data("{\"conversation_id\":\"a\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.80}}}".utf8)

        let returnDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: returnDir) }
        expectEqual(try AntigravityCache.ingestStatusLine(convA85, to: returnDir, now: now, fallbackSessionID: "proc:7001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convB80, to: returnDir, now: now.addingTimeInterval(1), fallbackSessionID: "proc:7001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convC75, to: returnDir, now: now.addingTimeInterval(2), fallbackSessionID: "proc:7002:200.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convA80, to: returnDir, now: now.addingTimeInterval(3), fallbackSessionID: "proc:7001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: returnDir).windows.first?.percent, "75%")
        // After B later updates to 70%, A repeating its already-deduplicated 80% must still be skipped.
        expectEqual(try AntigravityCache.ingestStatusLine(convB70, to: returnDir, now: now.addingTimeInterval(4), fallbackSessionID: "proc:7001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convA80, to: returnDir, now: now.addingTimeInterval(5), fallbackSessionID: "proc:7001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: returnDir).windows.first?.percent, "70%")

        let returnOrigDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: returnOrigDir) }
        expectEqual(try AntigravityCache.ingestStatusLine(convA85, to: returnOrigDir, now: now, fallbackSessionID: "proc:7003:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convB80, to: returnOrigDir, now: now.addingTimeInterval(1), fallbackSessionID: "proc:7003:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convC75, to: returnOrigDir, now: now.addingTimeInterval(2), fallbackSessionID: "proc:7004:200.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convA85, to: returnOrigDir, now: now.addingTimeInterval(3), fallbackSessionID: "proc:7003:100.0"), false)
        expectEqual(try AntigravityCache.read(from: returnOrigDir).windows.first?.percent, "75%")

        // Two separate launches reporting identical relative-reset payloads within 30s are throttled without shifting resetAt,
        // and the throttled launch inherits the original cached deadline if another bucket later changes.
        let crossLaunchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: crossLaunchDir) }
        let relTwoBuckets = Data("""
        {"quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":10},
          "3p-weekly":{"remaining_fraction":0.90,"reset_in_seconds":100}
        }}
        """.utf8)
        let relTwoBucketsUpdated = Data("""
        {"quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":10},
          "3p-weekly":{"remaining_fraction":0.80,"reset_in_seconds":89}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(relTwoBuckets, to: crossLaunchDir, now: now, throttleSeconds: 30,
                                                          fallbackSessionID: "proc:8001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(relTwoBuckets, to: crossLaunchDir, now: now.addingTimeInterval(6), throttleSeconds: 30,
                                                          fallbackSessionID: "proc:8002:106.0"), false)
        let crossCached = try AntigravityCache.read(from: crossLaunchDir)
        expectEqual(crossCached.capturedAt, now)
        expectEqual(crossCached.windows.first { $0.id == "antigravity:gemini-weekly" }?.resetAt, now.addingTimeInterval(10))
        expectEqual(try AntigravityCache.ingestStatusLine(relTwoBucketsUpdated, to: crossLaunchDir, now: now.addingTimeInterval(11), throttleSeconds: 30,
                                                          fallbackSessionID: "proc:8002:106.0"), true)
        let crossAfterPartial = try AntigravityCache.read(from: crossLaunchDir)
        expectEqual(crossAfterPartial.windows.first { $0.id == "antigravity:gemini-weekly" }?.resetAt, now.addingTimeInterval(10))
        expectEqual(crossAfterPartial.windows.first { $0.id == "antigravity:3p-weekly" }?.percent, "80%")

        // A late out-of-order callback rejected behind a newer write still records its sample so its next repeat is skipped.
        let raceDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raceDir) }
        let olderSession85 = Data("{\"conversation_id\":\"older\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(other80, to: raceDir, now: now.addingTimeInterval(1),
                                                          fallbackSessionID: "proc:6002:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(olderSession85, to: raceDir, now: now,
                                                          fallbackSessionID: "proc:6001:100.0"), false)
        expectEqual(try AntigravityCache.ingestStatusLine(olderSession85, to: raceDir, now: now.addingTimeInterval(2),
                                                          fallbackSessionID: "proc:6001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: raceDir).windows.first?.percent, "80%")

        // Resuming the same conversation_id in a new agy launch (new fallbackSessionID) refreshes capturedAt.
        let resumeDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: resumeDir) }
        let resumedPayload = Data("{\"conversation_id\":\"conv-resumed\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_time\":\"2026-12-08T06:03:48Z\"}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(resumedPayload, to: resumeDir, now: now, throttleSeconds: 30,
                                                          fallbackSessionID: "proc:4001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(resumedPayload, to: resumeDir, now: now.addingTimeInterval(360), throttleSeconds: 30,
                                                          fallbackSessionID: "proc:4001:100.0"), false)
        expectEqual(try AntigravityCache.read(from: resumeDir).capturedAt, now)
        let resumedAt = now.addingTimeInterval(365)
        expectEqual(try AntigravityCache.ingestStatusLine(resumedPayload, to: resumeDir, now: resumedAt, throttleSeconds: 30,
                                                          fallbackSessionID: "proc:4002:465.0"), true)
        expectEqual(try AntigravityCache.read(from: resumeDir).capturedAt, resumedAt)

        // Updating one bucket preserves an unchanged sibling bucket's previously resolved relative reset deadline.
        let partialDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: partialDir) }
        let partial1 = Data("""
        {"conversation_id":"conv-partial","quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":7200},
          "3p-weekly":{"remaining_fraction":0.90,"reset_in_seconds":7200}
        }}
        """.utf8)
        let partial2 = Data("""
        {"conversation_id":"conv-partial","quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":7200},
          "3p-weekly":{"remaining_fraction":0.80,"reset_in_seconds":6600}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(partial1, to: partialDir, now: now, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(partial2, to: partialDir, now: now.addingTimeInterval(600), throttleSeconds: 30), true)
        let partialCached = try AntigravityCache.read(from: partialDir)
        let geminiWindow = partialCached.windows.first { $0.id == "antigravity:gemini-weekly" }
        let thirdPartyWindow = partialCached.windows.first { $0.id == "antigravity:3p-weekly" }
        expectEqual(geminiWindow?.resetAt, now.addingTimeInterval(7200))
        expectEqual(thirdPartyWindow?.percent, "80%")
        expectEqual(thirdPartyWindow?.resetAt, now.addingTimeInterval(7200))

        // Switching A -> B -> A inside one launch still checks A's own bucket history before B's launch record.
        let switchPartialDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: switchPartialDir) }
        let convA1 = Data("""
        {"conversation_id":"a","quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":600},
          "3p-weekly":{"remaining_fraction":0.90,"reset_in_seconds":600}
        }}
        """.utf8)
        let convB1 = Data("""
        {"conversation_id":"b","quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":540},
          "3p-weekly":{"remaining_fraction":0.88,"reset_in_seconds":540}
        }}
        """.utf8)
        let convA2 = Data("""
        {"conversation_id":"a","quota":{
          "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":600},
          "3p-weekly":{"remaining_fraction":0.82,"reset_in_seconds":480}
        }}
        """.utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(convA1, to: switchPartialDir, now: now, fallbackSessionID: "proc:9001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convB1, to: switchPartialDir, now: now.addingTimeInterval(60), fallbackSessionID: "proc:9001:100.0"), true)
        expectEqual(try AntigravityCache.ingestStatusLine(convA2, to: switchPartialDir, now: now.addingTimeInterval(120), fallbackSessionID: "proc:9001:100.0"), true)
        let switchPartialCached = try AntigravityCache.read(from: switchPartialDir)
        expectEqual(switchPartialCached.windows.first { $0.id == "antigravity:gemini-weekly" }?.resetAt, now.addingTimeInterval(600))
        expectEqual(switchPartialCached.windows.first { $0.id == "antigravity:3p-weekly" }?.percent, "82%")

        // A report mixing one frozen relative countdown and one ticking relative countdown is still recognized
        // as unchanged and must not advance capturedAt across six minutes of idle callbacks.
        let mixedIdleDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: mixedIdleDir) }
        func mixedIdlePayload(elapsed: Int) -> Data {
            Data("""
            {"conversation_id":"conv-mixed-idle","quota":{
              "gemini-weekly":{"remaining_fraction":0.85,"reset_in_seconds":7200},
              "gemini-5h":{"remaining_fraction":0.95,"reset_in_seconds":\(7200 - elapsed)}
            }}
            """.utf8)
        }
        expectEqual(try AntigravityCache.ingestStatusLine(mixedIdlePayload(elapsed: 0), to: mixedIdleDir, now: now, throttleSeconds: 30), true)
        for elapsed in stride(from: 30, through: 360, by: 30) {
            expectEqual(try AntigravityCache.ingestStatusLine(mixedIdlePayload(elapsed: elapsed), to: mixedIdleDir,
                                                              now: now.addingTimeInterval(Double(elapsed)), throttleSeconds: 30), false)
        }
        let mixedCached = try AntigravityCache.read(from: mixedIdleDir)
        expectEqual(mixedCached.capturedAt, now)
        expectEqual(mixedCached.windows.first { $0.id == "antigravity:gemini-weekly" }?.resetAt, now.addingTimeInterval(7200))

        // Rejecting a late out-of-order callback must preserve that session's original relative reset deadline.
        let lateResetDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: lateResetDir) }
        let abs600 = ISO8601DateFormatter().string(from: now.addingTimeInterval(600))
        let lateA1 = Data("{\"session_id\":\"A\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":600},\"3p-weekly\":{\"remaining_fraction\":0.90}}}".utf8)
        let lateB = Data("{\"session_id\":\"B\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_time\":\"\(abs600)\"},\"3p-weekly\":{\"remaining_fraction\":0.80}}}".utf8)
        let lateA2 = Data("{\"session_id\":\"A\",\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.85,\"reset_in_seconds\":600},\"3p-weekly\":{\"remaining_fraction\":0.70}}}".utf8)
        expectEqual(try AntigravityCache.ingestStatusLine(lateA1, to: lateResetDir, now: now, throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(lateB, to: lateResetDir, now: now.addingTimeInterval(301), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.ingestStatusLine(lateA1, to: lateResetDir, now: now.addingTimeInterval(300), throttleSeconds: 30), false)
        expectEqual(try AntigravityCache.ingestStatusLine(lateA2, to: lateResetDir, now: now.addingTimeInterval(302), throttleSeconds: 30), true)
        expectEqual(try AntigravityCache.read(from: lateResetDir).windows.first { $0.id == "antigravity:gemini-weekly" }?.resetAt,
                    now.addingTimeInterval(600))

        // Bounded lock timeout throws EAGAIN quickly when another process holds the cache lock.
        let lockPath = lruDir.appendingPathComponent(".antigravity-quota.lock").path
        let heldFD = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK, S_IRUSR | S_IWUSR)
        expectTrue(heldFD >= 0)
        defer { if heldFD >= 0 { _ = Darwin.close(heldFD) } }
        let waitStart = ProcessInfo.processInfo.systemUptime
        expectThrows(try AntigravityCache.write(reversedManual, to: lruDir, now: t.addingTimeInterval(10), lockTimeout: 0.15))
        expectTrue(ProcessInfo.processInfo.systemUptime - waitStart < 1.5)
    }

    func testAntigravityMalformedAndErrorPayloads() {
        for bad in ["{", "{}", "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"other\",\"data\":{\"groups\":[]}}}",
                    "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[]}}}",
                    "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[{\"name\":\"G\",\"buckets\":[{\"id\":\"a\",\"name\":\"A\",\"remaining_fraction\":1.5}]}]}}}",
                    "{\"status\":\"SUCCESS\",\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[{\"name\":\"G\",\"buckets\":[{\"id\":\"a\",\"name\":\"A\",\"remaining_fraction\":-0.1}]}]}}}"] {
            expectThrows(try AntigravityReading.parse(Data(bad.utf8)), bad)
        }
        do {
            _ = try AntigravityReading.parse(Data("{\"status\":\"ERROR\",\"error\":\"401 sign in required secret-token\"}".utf8))
            expectTrue(false)
        } catch {
            expectEqual(error as? AntigravityError, .authentication)
            expectFalse(error.localizedDescription.contains("secret-token"))
        }
    }

    func testAntigravityVersionAndLocate() {
        expectEqual(AntigravityClient.parseVersion("1.5.22\n").map(AntigravityClient.isSupportedVersion), true)
        expectEqual(AntigravityClient.parseVersion("agy 1.10.0").map(AntigravityClient.isSupportedVersion), true)
        expectEqual(AntigravityClient.parseVersion("2.0.0").map(AntigravityClient.isSupportedVersion), true)
        expectEqual(AntigravityClient.parseVersion("1.5.21").map(AntigravityClient.isSupportedVersion), false)
        expectEqual(AntigravityClient.parseVersion("1.1.11").map(AntigravityClient.isSupportedVersion), false)
        expectNil(AntigravityClient.parseVersion("not-a-version"))
        expectNil(AntigravityClient.locate(override: "/does/not/exist/agy"))
    }

    func testRetryBackoffIsBounded() {
        expectEqual(QuotaDisplay.retryDelay(minutes: 5, failures: 0), 300)
        expectEqual(QuotaDisplay.retryDelay(minutes: 5, failures: 1), 600)
        expectEqual(QuotaDisplay.retryDelay(minutes: 15, failures: 100), 3600)
        expectEqual(QuotaDisplay.retryDelay(minutes: 0, failures: 0), 60)
        expectEqual(QuotaDisplay.retryDelay(minutes: 1, failures: 0), 60)
        expectEqual(QuotaDisplay.retryDelay(minutes: 1, failures: 1), 120)
    }

    func testExplicitSelectionSurvivesSlotChange() throws {
        let one = try parse("{\"rateLimits\":{\"primary\":{\"usedPercent\":10,\"windowDurationMins\":10080}}}")
        let two = try parse("{\"rateLimits\":{\"secondary\":{\"usedPercent\":20,\"windowDurationMins\":10080}}}")
        expectEqual(one[0].id, two[0].id)
        expectTrue(DisplaySettings(selectedIDs: [one[0].id]).selects(two[0]))
    }

    func testNonMouseActivationFollowsButton() {
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                      CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        let point = WindowPlacement.activationPoint(isMouseEvent: false,
            mouseLocation: CGPoint(x: 2400, y: 1050), buttonFrame: CGRect(x: 1200, y: 876, width: 200, height: 24))
        expectEqual(point, CGPoint(x: 1300, y: 888))
        expectEqual(WindowPlacement.screenIndex(at: point, frames: frames), 0)
    }

    func testMouseActivationKeepsPhysicalScreen() {
        let point = WindowPlacement.activationPoint(isMouseEvent: true,
            mouseLocation: CGPoint(x: 2400, y: 1050), buttonFrame: CGRect(x: 1200, y: 876, width: 200, height: 24))
        expectEqual(point, CGPoint(x: 2400, y: 1050))
    }

    func testDisplaySelectionUsesGlobalCoordinates() {
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                      CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                      CGRect(x: 0, y: 900, width: 2560, height: 1440)]
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: -400, y: 1060), frames: frames), 1)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 2300, y: 2320), frames: frames), 2)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 900, y: 880), frames: frames), 0)
    }

    func testPanelClampsToClickedDisplay() {
        let visible = CGRect(x: -1920, y: 40, width: 1920, height: 1016)
        let frame = WindowPlacement.panel(size: CGSize(width: 380, height: 360),
            anchor: CGPoint(x: -5, y: 1070), visibleFrame: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.maxX, -8)
        expectEqual(frame.maxY, visible.maxY - 8)
    }

    func testPanelTracksSwitchToAnotherDisplay() {
        let size = CGSize(width: 380, height: 360)
        let first = WindowPlacement.panel(size: size, anchor: CGPoint(x: 1200, y: 890),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 836))
        let second = WindowPlacement.panel(size: size, anchor: CGPoint(x: 2500, y: 1070),
            visibleFrame: CGRect(x: 1440, y: 40, width: 1920, height: 1016))
        expectTrue(first.maxX < 1440)
        expectTrue(second.minX > 1440)
        expectEqual(second.midX, 2500)
    }

    func testSettingsCenterOnChosenScreen() {
        let visible = CGRect(x: -1920, y: 40, width: 1920, height: 1016)
        let frame = WindowPlacement.centered(size: CGSize(width: 500, height: 718), visibleFrame: visible)
        expectEqual(frame.midX, visible.midX)
        expectEqual(frame.midY, visible.midY)
        expectTrue(visible.contains(frame))
    }

    func testSmallScreenFitsSettings() {
        let visible = CGRect(x: 0, y: -768, width: 1024, height: 640)
        let frame = WindowPlacement.centered(size: CGSize(width: 500, height: 718), visibleFrame: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.height, 624)
    }

    func testUnpluggedDisplayWindowReturnsOnScreen() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 836)
        let offscreen = CGRect(x: 2400, y: 100, width: 500, height: 718)
        let frame = WindowPlacement.constrained(offscreen, to: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.maxX, visible.maxX - 8)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 2500, y: 1000), frames: [visible]), 0)
    }

    func testMissingExecutableOverrideDoesNotSilentlyUseAnotherAccount() {
        expectNil(CodexClient.locate(override: "/does/not/exist/codex"))
    }
}

private var failures: [String] = []
private func record(_ condition: Bool, _ detail: String, file: StaticString, line: UInt) {
    if !condition { failures.append("\(file):\(line): \(detail)") }
}
func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a == b, "\(a) != \(b)", file: file, line: line)
}
func expectTrue(_ a: Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(a, "Expected true", file: file, line: line)
}
func expectFalse(_ a: Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(!a, "Expected false", file: file, line: line)
}
func expectNil<T>(_ a: T?, file: StaticString = #filePath, line: UInt = #line) {
    record(a == nil, "Expected nil", file: file, line: line)
}
func expectThrows<T>(_ expression: @autoclosure () throws -> T, _ detail: String = "",
                     file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try expression(); record(false, "Expected error: \(detail)", file: file, line: line) }
    catch {}
}

@main
struct Checks {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let tests = QuotaTests()
        let checks: [(String, () throws -> Void)] = [
            ("weekly response and deduplication", tests.testActualWeeklyShapeAndMapDeduplication),
            ("legacy response and multiple windows", tests.testLegacyAndMultipleWindows),
            ("malformed responses", tests.testMalformedAndEmptyResponsesFailRatherThanZero),
            ("percentage boundaries", tests.testBoundaryPercentages),
            ("unknown windows and multiple buckets", tests.testUnknownDurationAndMultipleBuckets),
            ("countdown boundaries", tests.testCountdownBoundaries),
            ("display toggles and stale state", tests.testTitleTogglesAndStale),
            ("unavailable weekly window", tests.testUnavailableDoesNotInventWeekly),
            ("server restriction flag", tests.testRestrictionIsNotInferredFromPercentage),
            ("Codex credits parsing and formatting", tests.testCreditsParsingAndFormatting),
            ("Codex credits menu bar display", tests.testCreditsMenuBarDisplay),
            ("Antigravity JSON parsing and window mapping", tests.testAntigravityParsingAndWindows),
            ("Antigravity statusLine parsing, privacy stripping, and throttled cache", tests.testAntigravityStatusLineAndCache),
            ("Antigravity malformed and error payloads", tests.testAntigravityMalformedAndErrorPayloads),
            ("Antigravity version gating and locate override", tests.testAntigravityVersionAndLocate),
            ("missing window keeps stale/restricted flags", tests.testUnavailableStillReportsStaleAndRestriction),
            ("bounded exponential backoff", tests.testRetryBackoffIsBounded),
            ("selection identity", tests.testExplicitSelectionSurvivesSlotChange),
            ("missing executable override", tests.testMissingExecutableOverrideDoesNotSilentlyUseAnotherAccount),
            ("keyboard/accessibility follows button screen", tests.testNonMouseActivationFollowsButton),
            ("mouse follows physical click screen", tests.testMouseActivationKeepsPhysicalScreen),
            ("display selection in global coordinates", tests.testDisplaySelectionUsesGlobalCoordinates),
            ("panel clamps to clicked display", tests.testPanelClampsToClickedDisplay),
            ("panel tracks another display", tests.testPanelTracksSwitchToAnotherDisplay),
            ("settings center on chosen screen", tests.testSettingsCenterOnChosenScreen),
            ("settings fit small screens", tests.testSmallScreenFitsSettings),
            ("unplugged display window recovery", tests.testUnpluggedDisplayWindowReturnsOnScreen),
            ("RPC handshake and fragmented notifications", tests.testRPCSuccess),
            ("RPC authentication failure", tests.testRPCAuth),
            ("RPC rate limiting", tests.testRPCRateLimit),
            ("RPC deadline and child cleanup", tests.testRPCTimeout),
            ("RPC early process exit", tests.testRPCExit),
            ("Antigravity CLI success and environment guards", tests.testAntigravityClientSuccess),
            ("Antigravity CLI relative executable path resolution", tests.testAntigravityClientRelativePath),
            ("Antigravity CLI version gate rejects < 1.5.22", tests.testAntigravityClientOldVersion),
            ("Antigravity CLI auto-detection skips outdated install", tests.testAntigravityClientSkipsOutdatedCandidate),
            ("Antigravity CLI auto-detection skips broken shim", tests.testAntigravityClientSkipsBrokenShim),
            ("Antigravity CLI candidates share one timeout budget", tests.testAntigravityClientSharedCandidateTimeout),
            ("Antigravity CLI reads legacy LaunchAgent agy path", tests.testAntigravityClientLegacyCollectorPath),
            ("Antigravity CLI accepts read when helper holds pipe open", tests.testAntigravityClientHelperKeepsPipeOpen),
            ("Antigravity CLI auth and rate-limit classification", tests.testAntigravityClientAuthAndRateLimit),
            ("Antigravity CLI timeout and cleanup", tests.testAntigravityClientTimeout),
            ("Antigravity CLI timeout kills helper process group", tests.testAntigravityClientTimeoutKillsProcessGroup),
            ("Antigravity CLI restores default SIGTERM disposition for spawned child", tests.testAntigravityClientRestoresDefaultSignals),
            ("Antigravity CLI terminateActive kills active process and scratch dir", tests.testAntigravityClientTerminateActive),
            ("Antigravity CLI closed RunGate blocks new launches", tests.testAntigravityClientClosedGate),
            ("Antigravity CLI large stderr drains without deadlock", tests.testAntigravityClientLargeStderr)
        ]
        for (name, check) in checks {
            let before = failures.count
            do { try check() } catch { failures.append("\(name): \(error)") }
            print("\(failures.count == before ? "PASS" : "FAIL") \(name)")
        }
        for failure in failures { fputs(failure + "\n", stderr) }
        print("\(checks.count) checks; \(failures.count) failures")
        if !failures.isEmpty { exit(1) }
    }
}

extension QuotaTests {
    private func fakeServer(mode: String, run: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        let source = """
        #!/usr/bin/python3
        import sys,json,time,os
        mode='\(mode)'
        if mode=='exit': sys.exit(1)
        if mode=='timeout': time.sleep(10); sys.exit(0)
        first=json.loads(sys.stdin.readline())
        assert first['method']=='initialize'
        assert first['params']['clientInfo']['name']=='quotabar'
        print(json.dumps({'id':1,'result':{'userAgent':'fixture'}}),flush=True)
        assert json.loads(sys.stdin.readline())['method']=='initialized'
        assert json.loads(sys.stdin.readline())['method']=='account/rateLimits/read'
        if mode=='auth':
            result={'id':2,'error':{'code':-32600,'message':'401 authentication required secret-do-not-show'}}
        elif mode=='rate':
            result={'id':2,'error':{'code':-32603,'message':'429 too many requests'}}
        else:
            print(json.dumps({'method':'notification','params':{}}),flush=True)
            result={'id':2,'result':{'rateLimits':{'primary':{'usedPercent':17,'windowDurationMins':10080,'resetsAt':1800000000},
                'credits':{'hasCredits':True,'unlimited':False,'balance':'56321.44'}}}}
        line=json.dumps(result)+'\\n'
        sys.stdout.write(line[:12]); sys.stdout.flush()
        time.sleep(.02)
        sys.stdout.write(line[12:]); sys.stdout.flush()
        for line in sys.stdin: pass
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try run(script.path)
    }
    func testRPCSuccess() throws {
        try fakeServer(mode: "ok") { path in
            let result = try CodexClient.fetch(executable: path, timeout: 3)
            expectEqual(result.windows.first?.percent, "83%")
            expectEqual(result.credits?.panelValue, "56,321 credits")
        }
    }
    func testRPCAuth() throws {
        try fakeServer(mode: "auth") { path in
            do { _ = try CodexClient.fetch(executable: path, timeout: 3); expectTrue(false) }
            catch {
                expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.authentication.localizedDescription)
                expectFalse(error.localizedDescription.contains("secret-do-not-show"))
            }
        }
    }
    func testRPCRateLimit() throws {
        try fakeServer(mode: "rate") { path in
            do { _ = try CodexClient.fetch(executable: path, timeout: 3); expectTrue(false) }
            catch { expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.rateLimited.localizedDescription) }
        }
    }
    func testRPCTimeout() throws {
        try fakeServer(mode: "timeout") { path in
            let start = ProcessInfo.processInfo.systemUptime
            do { _ = try CodexClient.fetch(executable: path, timeout: 0.2); expectTrue(false) }
            catch { expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.timeout.localizedDescription) }
            expectTrue(ProcessInfo.processInfo.systemUptime - start < 2)
        }
    }
    func testRPCExit() throws {
        try fakeServer(mode: "exit") { path in
            expectThrows(try CodexClient.fetch(executable: path, timeout: 3))
        }
    }

    private func fakeAgy(mode: String, version: String = "1.5.22", run: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/usr/bin/python3
        import sys, json, time, os, shutil
        mode = '\(mode)'
        version = '\(version)'
        if sys.argv[1:] == ['--version']:
            if mode == 'version-timeout':
                time.sleep(10)
            print(version)
            sys.exit(0)
        assert sys.argv[1:] == ['usage', '--json'], f"unexpected args: {sys.argv[1:]}"
        assert os.environ.get('AGY_CLI_DISABLE_AUTO_UPDATE') == 'true'
        assert os.environ.get('BROWSER') == '/usr/bin/false'
        open_bin = shutil.which('open')
        assert open_bin and os.path.realpath(open_bin) == '/usr/bin/false'
        if mode == 'old-version':
            raise AssertionError('usage should not run on unsupported version')
        if mode == 'timeout':
            time.sleep(10)
            sys.exit(0)
        if mode == 'auth':
            sys.stderr.write('Error: Please sign in to view account usage. secret-agy-leak\\n')
            sys.exit(1)
        if mode == 'rate':
            sys.stderr.write('Error: 429 too many requests\\n')
            sys.exit(1)
        if mode == 'large-stderr':
            sys.stderr.write('x' * 131072 + '\\n')
            sys.stderr.flush()
        payload = {
            'status': 'SUCCESS',
            'command': {
                'name': 'usage',
                'data': {
                    'groups': [{
                        'name': 'Gemini Models',
                        'buckets': [{
                            'id': 'gemini-weekly',
                            'name': 'Weekly Limit Remaining',
                            'window': 'weekly',
                            'remaining_fraction': 0.89,
                            'reset_time': '2026-12-08T06:03:48Z'
                        }]
                    }]
                }
            }
        }
        print(json.dumps(payload))
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try run(script.path)
    }

    func testAntigravityClientSuccess() throws {
        try fakeAgy(mode: "ok") { path in
            let reading = try AntigravityClient.fetch(executable: path, timeout: 5)
            expectEqual(reading.windows.first?.id, "antigravity:gemini-weekly")
            expectEqual(reading.windows.first?.percent, "89%")
        }
    }

    func testAntigravityClientRelativePath() throws {
        try fakeAgy(mode: "ok") { path in
            let url = URL(fileURLWithPath: path)
            let parent = url.deletingLastPathComponent().path
            let previous = FileManager.default.currentDirectoryPath
            expectTrue(FileManager.default.changeCurrentDirectoryPath(parent))
            defer { _ = FileManager.default.changeCurrentDirectoryPath(previous) }
            let located = AntigravityClient.locate(override: "agy")
            expectTrue(located?.hasPrefix("/") == true)
            let reading = try AntigravityClient.fetch(executable: "agy", timeout: 5)
            expectEqual(reading.windows.first?.percent, "89%")
        }
    }

    func testAntigravityClientOldVersion() throws {
        try fakeAgy(mode: "old-version", version: "1.5.14") { path in
            do {
                _ = try AntigravityClient.fetch(executable: path, timeout: 5)
                expectTrue(false)
            } catch {
                expectEqual(error as? AntigravityError, .unsupportedVersion)
            }
        }
    }

    func testAntigravityClientSkipsOutdatedCandidate() throws {
        try fakeAgy(mode: "old-version", version: "1.5.14") { oldPath in
            try fakeAgy(mode: "ok", version: "1.5.22") { newPath in
                let oldDir = URL(fileURLWithPath: oldPath).deletingLastPathComponent().path
                let newDir = URL(fileURLWithPath: newPath).deletingLastPathComponent().path
                let candidates = AntigravityClient.locateCandidates(searchDirectories: [oldDir, newDir])
                expectEqual(candidates, [oldPath, newPath])
                let result = try AntigravityClient.fetch(candidates: candidates, timeout: 5)
                expectEqual(result.executable, newPath)
                expectEqual(result.reading.windows.first?.percent, "89%")

                // Explicit override remains strict and never falls back to another install.
                let strict = AntigravityClient.locateCandidates(override: oldPath, searchDirectories: [oldDir, newDir])
                expectEqual(strict, [oldPath])
                do {
                    _ = try AntigravityClient.fetch(candidates: strict, timeout: 5)
                    expectTrue(false)
                } catch {
                    expectEqual(error as? AntigravityError, .unsupportedVersion)
                }
            }
        }
    }

    func testAntigravityClientSkipsBrokenShim() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let brokenShim = folder.appendingPathComponent("agy")
        try "#!/bin/sh\nexit 127\n".write(to: brokenShim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brokenShim.path)
        try fakeAgy(mode: "ok", version: "1.5.22") { workingPath in
            let workingDir = URL(fileURLWithPath: workingPath).deletingLastPathComponent().path
            let candidates = AntigravityClient.locateCandidates(searchDirectories: [folder.path, workingDir])
            expectEqual(candidates, [brokenShim.path, workingPath])
            let result = try AntigravityClient.fetch(candidates: candidates, timeout: 5)
            expectEqual(result.executable, workingPath)
            expectEqual(result.reading.windows.first?.percent, "89%")
        }
    }

    func testAntigravityClientSharedCandidateTimeout() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let slowOld = folder.appendingPathComponent("agy-old")
        try "#!/bin/sh\nsleep 0.45\necho 1.5.21\n".write(to: slowOld, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowOld.path)
        let slowNew = folder.appendingPathComponent("agy-new")
        let newSource = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 1.5.22; exit 0; fi
        sleep 0.45
        printf '%s\\n' '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly","window":"weekly","remaining_fraction":0.5}]}]}}}'
        """
        try newSource.write(to: slowNew, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowNew.path)
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try AntigravityClient.fetch(candidates: [slowOld.path, slowNew.path], timeout: 0.65)
            expectTrue(false)
        } catch {
            expectEqual(error as? AntigravityError, .timeout)
        }
        expectTrue(ProcessInfo.processInfo.systemUptime - start < 2.0)
    }

    func testAntigravityClientLegacyCollectorPath() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let customAgy = folder.appendingPathComponent("agy")
        try "#!/bin/sh\necho 1.5.22\n".write(to: customAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: customAgy.path)
        let plistURL = folder.appendingPathComponent("local.quotabar.antigravity.plist")
        let plist: [String: Any] = [
            "Label": "local.quotabar.antigravity",
            "ProgramArguments": ["/usr/bin/python3", "/tmp/antigravity_collector.py", "--agy", customAgy.path]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL)
        expectEqual(AntigravityClient.legacyCollectorExecutable(plistURL: plistURL), customAgy.path)
        // Unset preference (nil) prioritizes the legacy plist path ahead of standard dirs; explicit Auto-detect ("") excludes it.
        let stdDir = folder.appendingPathComponent("std")
        try FileManager.default.createDirectory(at: stdDir, withIntermediateDirectories: true)
        let stdAgy = stdDir.appendingPathComponent("agy")
        try "#!/bin/sh\necho 1.5.22\n".write(to: stdAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stdAgy.path)
        expectEqual(AntigravityClient.locateCandidates(override: nil, searchDirectories: [stdDir.path], legacyPlistURL: plistURL),
                    [customAgy.path, stdAgy.path])
        expectEqual(AntigravityClient.locateCandidates(override: "", searchDirectories: [stdDir.path], legacyPlistURL: plistURL),
                    [stdAgy.path])
        try FileManager.default.removeItem(at: customAgy)
        expectNil(AntigravityClient.legacyCollectorExecutable(plistURL: plistURL))
    }

    func testAntigravityClientHelperKeepsPipeOpen() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helperPidFile = folder.appendingPathComponent("helper.pid")
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/usr/bin/python3
        import json, os, subprocess, sys
        if sys.argv[1:] == ['--version']:
            print('1.5.22')
            sys.exit(0)
        helper = "import os, sys, time; open(sys.argv[1], 'w').write(str(os.getpid())); time.sleep(30)"
        subprocess.Popen([sys.executable, '-c', helper, '\(helperPidFile.path)'])
        print(json.dumps({
            'status': 'SUCCESS',
            'command': {'name': 'usage', 'data': {'groups': [{'name': 'Gemini Models', 'buckets': [
                {'id': 'gemini-weekly', 'name': 'Weekly', 'window': 'weekly', 'remaining_fraction': 0.75}
            ]}]}}
        }), flush=True)
        sys.exit(0)
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let reading = try AntigravityClient.fetch(executable: script.path, timeout: 3)
        expectEqual(reading.windows.first?.percent, "75%")
        if let raw = try? String(contentsOf: helperPidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let helperPid = pid_t(raw), helperPid > 0 {
            defer { _ = kill(helperPid, SIGKILL) }
            var dead = false
            for _ in 0..<50 {
                if kill(helperPid, 0) != 0 && errno == ESRCH {
                    dead = true
                    break
                }
                usleep(20_000)
            }
            expectTrue(dead)
        }

        // An in-flight CLI fetch uses its start time as capturedAt so an intervening newer statusLine write wins.
        let slowMarker = folder.appendingPathComponent("report-ready")
        let slowCache = folder.appendingPathComponent("intervening-cache", isDirectory: true)
        let slowScript = folder.appendingPathComponent("agy-slow")
        let slowSource = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 1.5.22; exit 0; fi
        printf '%s\\n' '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly","window":"weekly","remaining_fraction":0.80}]}]}}}'
        : > '\(slowMarker.path)'
        sleep 0.4
        """
        try slowSource.write(to: slowScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowScript.path)
        let slowDone = DispatchSemaphore(value: 0)
        var fetchedSlow: AntigravityReading?
        DispatchQueue.global(qos: .utility).async {
            fetchedSlow = try? AntigravityClient.fetch(executable: slowScript.path, timeout: 5)
            slowDone.signal()
        }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: slowMarker.path) { break }
            usleep(10_000)
        }
        expectTrue(FileManager.default.fileExists(atPath: slowMarker.path))
        usleep(20_000)
        _ = try AntigravityCache.ingestStatusLine(
            Data("{\"quota\":{\"gemini-weekly\":{\"remaining_fraction\":0.70}}}".utf8),
            to: slowCache
        )
        expectEqual(slowDone.wait(timeout: .now() + 5), .success)
        if let fetchedSlow {
            expectEqual(try AntigravityCache.write(fetchedSlow, to: slowCache), false)
            expectEqual(try AntigravityCache.read(from: slowCache).windows.first?.percent, "70%")
        } else {
            expectTrue(false)
        }
    }

    func testAntigravityClientAuthAndRateLimit() throws {
        try fakeAgy(mode: "auth") { path in
            do {
                _ = try AntigravityClient.fetch(executable: path, timeout: 5)
                expectTrue(false)
            } catch {
                expectEqual(error as? AntigravityError, .authentication)
                expectFalse(error.localizedDescription.contains("secret-agy-leak"))
            }
        }
        try fakeAgy(mode: "rate") { path in
            do {
                _ = try AntigravityClient.fetch(executable: path, timeout: 5)
                expectTrue(false)
            } catch {
                expectEqual(error as? AntigravityError, .rateLimited)
            }
        }
    }

    func testAntigravityClientTimeout() throws {
        try fakeAgy(mode: "timeout") { path in
            let start = ProcessInfo.processInfo.systemUptime
            do {
                _ = try AntigravityClient.fetch(executable: path, timeout: 0.4)
                expectTrue(false)
            } catch {
                expectEqual(error as? AntigravityError, .timeout)
            }
            expectTrue(ProcessInfo.processInfo.systemUptime - start < 2.5)
        }
    }

    func testAntigravityClientTimeoutKillsProcessGroup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helperPidFile = folder.appendingPathComponent("helper.pid")
        let helperPidTmp = folder.appendingPathComponent("helper.pid.tmp")
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/bin/sh
        if [ "$1" = --version ]; then
            echo 1.5.22
            exit 0
        fi
        trap '' TERM
        (trap '' TERM; exec sleep 30) &
        echo $! > '\(helperPidTmp.path)'
        mv '\(helperPidTmp.path)' '\(helperPidFile.path)'
        sleep 30
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        do {
            _ = try AntigravityClient.fetch(executable: script.path, timeout: 2.0)
            expectTrue(false)
        } catch {
            expectEqual(error as? AntigravityError, .timeout)
        }
        let rawPid = try String(contentsOf: helperPidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let helperPid = pid_t(rawPid), helperPid > 0 else {
            expectTrue(false)
            return
        }
        defer { _ = kill(helperPid, SIGKILL) }
        var dead = false
        for _ in 0..<50 {
            if kill(helperPid, 0) != 0 && errno == ESRCH {
                dead = true
                break
            }
            usleep(20_000)
        }
        expectTrue(dead)
    }

    func testAntigravityClientRestoresDefaultSignals() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let readyPidFile = folder.appendingPathComponent("ready.pid")
        let readyTmpFile = folder.appendingPathComponent("ready.pid.tmp")
        let termMarker = folder.appendingPathComponent("term-handled")
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/usr/bin/python3
        import os, signal, sys, time
        if sys.argv[1:] == ['--version']:
            print('1.5.22')
            sys.exit(0)
        if signal.getsignal(signal.SIGTERM) == signal.SIG_IGN:
            sys.exit(99)
        def on_term(signum, frame):
            with open('\(termMarker.path)', 'w') as f:
                f.write('ok')
            sys.exit(143)
        signal.signal(signal.SIGTERM, on_term)
        with open('\(readyTmpFile.path)', 'w') as f:
            f.write(str(os.getpid()))
        os.replace('\(readyTmpFile.path)', '\(readyPidFile.path)')
        time.sleep(30)
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let previous = signal(SIGTERM, SIG_IGN)
        defer { _ = signal(SIGTERM, previous) }
        let gate = AntigravityClient.RunGate()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            _ = try? AntigravityClient.fetch(executable: script.path, timeout: 10, gate: gate)
            finished.signal()
        }
        // Wait for the child to confirm SIGTERM is default (not SIG_IGN) and its handler is installed.
        var childPid: pid_t = 0
        for _ in 0..<250 {
            if let raw = try? String(contentsOf: readyPidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = pid_t(raw), parsed > 0 {
                childPid = parsed
                break
            }
            usleep(20_000)
        }
        expectTrue(childPid > 0)
        if childPid > 0 {
            _ = kill(-childPid, SIGTERM)
        }
        expectEqual(finished.wait(timeout: .now() + 5), .success)
        gate.terminateAll(preventFutureLaunches: true)
        expectTrue(FileManager.default.fileExists(atPath: termMarker.path))
    }

    func testAntigravityClientTerminateActive() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pidFile = folder.appendingPathComponent("child.pid")
        let workDirFile = folder.appendingPathComponent("workdir.txt")
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/usr/bin/python3
        import os, signal, sys, time
        if sys.argv[1:] == ['--version']:
            print('1.5.22')
            sys.exit(0)
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        open('\(workDirFile.path)', 'w').write(os.getcwd())
        open('\(pidFile.path)', 'w').write(str(os.getpid()))
        time.sleep(30)
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            _ = try? AntigravityClient.fetch(executable: script.path, timeout: 30)
            finished.signal()
        }
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: pidFile.path)
                && FileManager.default.fileExists(atPath: workDirFile.path) {
                break
            }
            usleep(10_000)
        }
        let rawPid = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let workDir = try String(contentsOf: workDirFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let childPid = pid_t(rawPid), childPid > 0 else {
            expectTrue(false)
            return
        }
        defer { _ = kill(childPid, SIGKILL) }

        AntigravityClient.terminateActive()
        expectEqual(finished.wait(timeout: .now() + 2), .success)
        expectTrue(kill(childPid, 0) != 0 && errno == ESRCH)
        expectFalse(FileManager.default.fileExists(atPath: workDir))
    }

    func testAntigravityClientClosedGate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ranMarker = folder.appendingPathComponent("ran")
        let script = folder.appendingPathComponent("agy")
        let source = """
        #!/bin/sh
        touch '\(ranMarker.path)'
        echo 1.5.22
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let gate = AntigravityClient.RunGate()
        gate.terminateAll(preventFutureLaunches: true)
        expectThrows(try AntigravityClient.fetch(executable: script.path, timeout: 5, gate: gate))
        expectFalse(FileManager.default.fileExists(atPath: ranMarker.path))
    }

    func testAntigravityClientLargeStderr() throws {
        try fakeAgy(mode: "large-stderr") { path in
            let reading = try AntigravityClient.fetch(executable: path, timeout: 5)
            expectEqual(reading.windows.first?.percent, "89%")
        }
    }
}
