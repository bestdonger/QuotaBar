import SwiftUI
import ServiceManagement
import QuotaCore

struct QuotaPanel: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void
    var onActionsLayout: ((CGRect) -> Void)? = nil

    private var detailHeight: CGFloat {
        min(340, CGFloat(max(1, model.windows.count)) * 112
            + (model.errorMessage == nil ? 0 : 96)
            + (model.stale ? 36 : 0)
            + (model.allowed == false ? 60 : 0))
    }

    private func resetDescription(_ window: QuotaWindow) -> String {
        guard let reset = window.resetAt else { return "Reset time unavailable" }
        if reset <= model.now { return "Reset pending · awaiting service update" }
        return "Resets in \(QuotaDisplay.countdown(to: reset, now: model.now))"
    }

    private func englishDate(_ date: Date, includeDate: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = includeDate ? .medium : .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("QuotaBar", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.headline)
                Spacer()
                Text(model.refreshing ? "Updating…" : model.stale ? "Stale" : model.lastUpdated == nil ? "Unavailable" : "Updated")
                    .font(.caption).foregroundStyle(model.stale ? Color.orange : Color.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.windows.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.refreshing ? "Reading your subscription" : "Quota unavailable")
                                .font(.title3.weight(.semibold))
                            Text("Uses your existing Codex sign-in. No API key is needed.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.windows) { window in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(window.label).font(.headline)
                                Spacer()
                                Text(window.percent).font(.system(size: 25, weight: .medium, design: .rounded)).monospacedDigit()
                                Text("remaining").font(.caption).foregroundStyle(.secondary)
                            }
                            ProgressView(value: window.remaining, total: 100)
                                .tint(window.remaining <= 10 ? .orange : .accentColor)
                                .accessibilityLabel("\(window.label) quota remaining")
                                .accessibilityValue(window.percent)
                            Text(resetDescription(window))
                                .font(.callout).foregroundStyle(.secondary)
                            if let reset = window.resetAt {
                                Text(englishDate(reset, includeDate: true))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.allowed == false {
                        Label("Subscription usage is currently restricted by the service.", systemImage: "exclamationmark.shield")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if model.stale {
                        Text("Showing the last successful reading, not current quota.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 0, idealHeight: detailHeight, maxHeight: detailHeight)
            .layoutPriority(-1)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(model.lastUpdated.map { "Last updated: \(englishDate($0))" } ?? "No successful reading yet")
                Text("Refresh interval: \(model.refreshMinutes) min")
                if model.errorMessage != nil {
                    Text("Next retry: \(englishDate(model.nextRefresh))")
                }
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(action: { model.refresh() }) {
                    Label("Refresh Now", systemImage: "arrow.clockwise")
                }.disabled(model.refreshing)
                Spacer()
                Button("Settings…", action: openSettings)
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
            .background {
                if let onActionsLayout {
                    GeometryReader { geometry in
                        let frame = geometry.frame(in: .named("quota-panel"))
                        Color.clear
                            .onAppear { onActionsLayout(frame) }
                            .onChange(of: frame) { _, value in onActionsLayout(value) }
                    }
                }
            }
        }
        .padding(20).frame(width: 380)
        .coordinateSpace(name: "quota-panel")
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}

struct SettingsPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section("Menu bar") {
                Toggle("Remaining quota", isOn: $model.showQuota)
                Toggle("Reset countdown", isOn: $model.showCountdown)
                Text("Turn off both to keep only the menu bar icon.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Windows") {
                if model.windows.isEmpty {
                    Text("Available windows appear after a successful refresh.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.windows) { window in
                    Toggle(window.label, isOn: Binding(
                        get: { model.settings.selects(window) },
                        set: { model.select(window, enabled: $0) }
                    ))
                }
            }
            Section("Refresh & startup") {
                Picker("Refresh interval", selection: $model.refreshMinutes) {
                    ForEach([1, 5, 10, 15], id: \.self) { minutes in
                        Text("Every \(minutes) \(minutes == 1 ? "minute" : "minutes")").tag(minutes)
                    }
                }
                Toggle("Launch at Login", isOn: Binding(
                    get: { model.launchEnabled || model.launchNeedsApproval },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if model.launchNeedsApproval {
                    Button("Approve in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = model.launchError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Codex connection") {
                LabeledContent("Source", value: "Existing Codex subscription sign-in")
                Text(model.executable ?? "Codex executable not found")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("Choose executable…") { model.chooseExecutable() }
                    Button("Auto-detect") { model.codexPath = ""; model.refresh() }
                    Button("Refresh Now") { model.refresh() }.disabled(model.refreshing)
                }
                Text("To sign in, run codex login in Terminal. QuotaBar does not copy credentials or modify Pi settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            UpdateSettings(updates: model.updates)
            Section {
                Text("Account-wide token usage is not available from this data source. Token counts are not estimated or substituted with local usage.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("QuotaBar \(model.updates.policy.version)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(minWidth: 360, idealWidth: 500, maxWidth: .infinity,
               minHeight: 300, idealHeight: 690, maxHeight: .infinity)
        .environment(\.locale, Locale(identifier: "en_US"))
        .onAppear { model.updateLoginStatus() }
    }
}
