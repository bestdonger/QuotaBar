import SwiftUI

struct UpdateSettings: View {
    @ObservedObject var updates: UpdateController

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: updates.policy.version)
            if updates.policy.enabled {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { updates.automaticallyChecks }, set: updates.setAutomaticallyChecks))
                Text("Checks once a day. Downloads and installation require your confirmation.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Check for Updates…", action: updates.checkForUpdates).disabled(!updates.canCheck)
                if let version = updates.availableVersion {
                    Text("Version \(version) is available.").foregroundStyle(.tint)
                }
                if let date = updates.lastChecked {
                    Text("Last checked: \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let status = updates.status {
                    Text(status).font(.caption).textSelection(.enabled)
                }
            } else {
                Text(updates.policy.isRelease ? "Update configuration is incomplete." :
                     "Development build — official updates are disabled to preserve local changes.")
                    .font(.callout).foregroundStyle(.secondary)
                Link("View GitHub Releases", destination: URL(string: "https://github.com/bestdonger/QuotaBar/releases")!)
            }
        }
    }
}
