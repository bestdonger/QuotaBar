import AppKit
import QuotaCore

@MainActor
enum UpdateChecks {
    static func run() throws {
        func check(_ condition: Bool, _ label: String) throws {
            guard condition else { throw SelfChecks.CheckError.failed(label) }
            print("PASS " + label)
        }
        let valid: [String: Any] = [
            "QBDistribution": "release", "SUFeedURL": UpdatePolicy.feed,
            "SUPublicEDKey": Data(repeating: 7, count: 32).base64EncodedString(),
            "CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "3"
        ]
        try check(UpdatePolicy(info: valid).enabled, "release metadata enables the official updater")
        try check(UpdatePolicy(info: valid).version == "0.2.0 (3)", "settings version comes from bundle metadata")
        var development = valid
        development["QBDistribution"] = "development"
        let disabled = UpdateController(info: development)
        disabled.start()
        disabled.checkForUpdates()
        disabled.setAutomaticallyChecks(true)
        try check(!disabled.policy.enabled && !disabled.canCheck && !disabled.automaticallyChecks
                  && disabled.lastChecked == nil, "source builds never start an official update session")
        try check(!UpdatePolicy(info: [:]).enabled, "unbundled runs disable official updates")
        var invalid = valid
        invalid["SUFeedURL"] = "http://example.invalid/appcast.xml"
        try check(!UpdatePolicy(info: invalid).enabled, "noncanonical update feed is rejected")
        invalid = valid
        invalid["SUPublicEDKey"] = "invalid"
        try check(!UpdatePolicy(info: invalid).enabled, "missing or malformed update key is rejected")
        let updater = UpdateController(info: valid)
        try check(!updater.canCheck && updater.lastChecked == nil, "construction alone does not start update requests")
        print("7 update-policy checks passed.")
    }
}
