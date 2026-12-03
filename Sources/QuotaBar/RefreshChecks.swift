import Foundation
import QuotaCore

private actor QuotaServiceStub {
    private var requests: [String] = []
    private var waiting: [Int: CheckedContinuation<QuotaResult, Error>] = [:]

    func fetch(_ path: String) async throws -> QuotaResult {
        requests.append(path)
        let id = requests.count
        return try await withCheckedThrowingContinuation { waiting[id] = $0 }
    }
    func count() -> Int { requests.count }
    func paths() -> [String] { requests }
    func complete(_ id: Int, _ result: Result<QuotaResult, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }
}

@MainActor
enum RefreshChecks {
    private static func result(_ remaining: Double) -> QuotaResult {
        QuotaResult(windows: [QuotaWindow(id: "codex:10080", label: "Weekly", remaining: remaining,
                                        resetAt: Date().addingTimeInterval(86400), minutes: 10080)],
                    credits: CreditsSnapshot(hasCredits: true, unlimited: false, balance: "1200"))
    }
    private static func wait(_ condition: @escaping @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw SelfChecks.CheckError.failed("async refresh timed out")
    }
    private static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw SelfChecks.CheckError.failed(name) }
        print("PASS " + name)
    }
    static func run() async throws {
        let suite = "local.quotabar.refresh-qa." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("/usr/bin/true", forKey: "codexPath")
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = QuotaServiceStub()
        let model = AppModel(defaults: defaults,
                             fetchQuota: { try await service.fetch($0) },
                             locateAgy: { _ in nil })
        defer { model.stop() }
        model.windows = result(90).windows
        model.credits = result(90).credits
        model.lastUpdated = Date()
        model.refresh()
        try await wait { await service.count() == 1 }
        model.codexPath = "/usr/bin/false"
        try check(model.windows.isEmpty && model.credits == nil && model.lastUpdated == nil,
                  "source change immediately clears old snapshot and credits")
        await service.complete(1, .success(result(10)))
        try await wait { await service.count() == 2 }
        try check(model.windows.isEmpty && model.credits == nil && model.lastUpdated == nil,
                  "late source result is discarded and replacement queued")
        await service.complete(2, .success(result(77)))
        try await wait { !model.refreshing }
        let paths = await service.paths()
        try check(model.windows.first?.remaining == 77 && model.credits?.panelValue == "1,200 credits"
                  && paths == ["/usr/bin/true", "/usr/bin/false"],
                  "only replacement source publishes fresh quota")
        try check(model.scheduledRefreshDate == model.nextRefresh
                  && abs(model.nextRefresh.timeIntervalSince(model.lastUpdated!) - 60) < 1,
                  "next refresh has a precise one-shot deadline, not a 15-second polling grid")
        model.stop()

        for lateSuccess in [false, true] {
            let wakeService = QuotaServiceStub()
            let waking = AppModel(defaults: defaults,
                                  fetchQuota: { try await wakeService.fetch($0) },
                                  locateAgy: { _ in nil })
            defer { waking.stop() }
            waking.windows = result(88).windows
            let previous = Date()
            waking.lastUpdated = previous
            waking.refresh()
            try await wait { await wakeService.count() == 1 }
            waking.handleWake()
            await wakeService.complete(1, lateSuccess ? .success(result(9)) : .failure(QuotaError.timeout))
            try await wait { await wakeService.count() == 2 }
            try check(waking.lastUpdated == previous && waking.windows.first?.remaining == 88
                      && waking.errorMessage == nil && waking.stale,
                      "wake discards late \(lateSuccess ? "success" : "failure") and immediately queues a fresh read")
            await wakeService.complete(2, .success(result(65)))
            try await wait { !waking.refreshing }
            try check(waking.windows.first?.remaining == 65 && !waking.stale
                      && abs(waking.nextRefresh.timeIntervalSince(waking.lastUpdated!) - 60) < 1,
                      "post-wake result clears stale without obsolete backoff (\(lateSuccess ? "success" : "failure"))")
        }
        print("8 asynchronous refresh checks passed using injected data; no account requests.")
    }
}
