import Foundation
import QuotaCore

@MainActor
enum AntigravityChecks {
    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "local.quotabar.snapshot-qa." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("/usr/bin/true", forKey: "codexPath")
        defaults.set(5, forKey: "refreshMinutes")
        defaults.set(["codex:10080"], forKey: "selectedWindows")
        let model = AppModel(defaults: defaults, snapshotDirectory: directory) { _ in
            QuotaResult(windows: [QuotaWindow(id: "codex:10080", label: "Weekly", remaining: 80,
                                             resetAt: nil, minutes: 10080)])
        }
        defer {
            model.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw SelfChecks.CheckError.failed(name) }
            print("PASS " + name)
        }
        let session = directory.appendingPathComponent("collector-session.json")
        func control(_ key: String) throws -> Int? {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: session)) as? [String: Any]
            return json?[key] as? Int
        }
        model.start()
        try check(model.antigravity == nil && (try control("minutes")) == 5, "personal collector starts at the saved Codex interval")
        model.refreshMinutes = 1
        try check(try control("minutes") == 1, "changed interval immediately reaches the personal collector")
        model.handleWake()
        try check(try control("wake") == 1, "wake publishes a fresh snapshot check")
        let file = directory.appendingPathComponent("antigravity-quota.json")
        let date = Date()
        let json = """
        {"capturedAt":\(date.timeIntervalSince1970),"groups":[{"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","name":"Weekly","window":"weekly","remainingFraction":0.92,"resetAt":null},
        {"id":"gemini-5h","name":"5h","window":"5h","remainingFraction":0,"resetAt":null}]}]}
        """
        try Data(json.utf8).write(to: file, options: .atomic)
        for _ in 0..<100 {
            if model.antigravity != nil && !model.refreshing { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try check(model.title.contains("Gemini Weekly: 92%") && model.title.contains("Weekly: 80%")
            && !model.title.contains("5h:"), "atomic replacement adds only Gemini Weekly to existing menu selection")
        let rows = model.statusRows(compact: true)
        try check(rows.map(\.provider) == [.codex, .antigravity]
            && rows.map(\.text) == ["80% · Reset unknown", "92% · Reset unknown"]
            && MenuBarImage.render(rows).size.height == 22, "two compact provider rows fit in one menu-bar item")
        model.now = date.addingTimeInterval(100)
        try check(model.antigravityStale && model.title.contains("Stale"), "snapshot ages against the shared interval")
        model.antigravityIDs = []
        try check(!model.title.contains("Gemini"), "Antigravity deselection is independent")
        try check(model.statusRows(compact: true).map(\.provider) == [.codex], "a hidden provider takes no status row")
        model.antigravityIDs = ["antigravity:gemini-5h"]
        model.showQuota = false
        model.showCountdown = false
        try check(model.title.isEmpty, "both sources honor icon-only mode")
        try check(model.statusRows(compact: true).isEmpty, "icon-only mode draws no metric rows")
        model.stop()
        try check(!FileManager.default.fileExists(atPath: session.path), "stopping QuotaBar withdraws the collector session")
        let restarted = AppModel(defaults: defaults, snapshotDirectory: directory)
        restarted.readAntigravity()
        try check(restarted.antigravity?.capturedAt == model.antigravity?.capturedAt
            && restarted.antigravityIDs == ["antigravity:gemini-5h"], "restart restores the capture time and selections from disk")
    }
}
