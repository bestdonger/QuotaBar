import SwiftUI
import ServiceManagement
import QuotaCore

struct QuotaPanel: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void
    var onActionsLayout: ((CGRect) -> Void)? = nil

    private func providerHeader(_ provider: QuotaProvider, date: Date?, stale: Bool, updating: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(nsImage: provider.mark)
                .resizable().scaledToFit().frame(width: 19, height: 19)
                .accessibilityHidden(true)
            Text(provider.name).font(.system(size: 16, weight: .semibold))
            Spacer()
            if updating {
                Text("Updating…").foregroundStyle(.secondary)
            } else if let date {
                if stale { Text("Stale").foregroundStyle(.orange) }
                Text(date, format: .dateTime.hour().minute())
                    .foregroundStyle(.secondary)
                    .help("Last updated " + date.formatted())
                    .accessibilityLabel("Last updated " + date.formatted())
            }
        }
        .font(.caption.monospacedDigit())
    }

    private func quotaRow(_ window: QuotaWindow, label: String, tint: Color) -> some View {
        let reset = window.resetAt
        let countdown = reset.map { QuotaDisplay.countdown(to: $0, now: model.now) }
        let resetText = countdown == "Reset pending" ? "Pending" : countdown ?? "—"
        let resetDetail = reset.map { "Resets " + $0.formatted() } ?? "Reset time unavailable"
        return HStack(spacing: 8) {
            Text(label).lineLimit(2)
            Spacer(minLength: 4)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.10))
                    Capsule().fill(window.remaining <= 10 ? Color.orange : tint)
                        .frame(width: geometry.size.width * window.remaining / 100)
                }
            }
            .frame(width: 42, height: 4).accessibilityHidden(true)
            Text(window.percent)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 46, alignment: .trailing)
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 9))
                Text(resetText).font(.caption.monospacedDigit())
            }
            .foregroundStyle(.secondary)
            .frame(width: 68, alignment: .trailing)
        }
        .font(.system(size: 13))
        .frame(minHeight: 22)
        .help(resetDetail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.label), \(window.percent) remaining. \(resetDetail)")
    }

    private func creditsRow(_ credits: CreditsSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("Credits")
            Spacer(minLength: 4)
            Text(credits.panelValue)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
        }
        .font(.system(size: 13))
        .frame(minHeight: 22)
        .help(credits.detailText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Credits, \(credits.panelValue)")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                providerHeader(.codex, date: model.lastUpdated, stale: model.stale, updating: model.refreshing)
                if model.windows.isEmpty && model.credits?.isAvailable != true {
                    Text(model.refreshing ? "Reading subscription…" : "Quota unavailable")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.windows) { window in
                    quotaRow(window, label: window.label, tint: .blue)
                }
                if let credits = model.credits, credits.isAvailable {
                    creditsRow(credits)
                }
                if model.allowed == false {
                    Label("Subscription usage restricted", systemImage: "exclamationmark.shield")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = model.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.orange)
                    Text("Next retry: \(model.nextRefresh.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                providerHeader(.antigravity, date: model.antigravity?.capturedAt, stale: model.antigravityStale,
                               updating: model.antigravityRefreshing)
                if let reading = model.antigravity {
                    ForEach(reading.groups, id: \.name) { group in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(group.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(group.buckets, id: \.id) { bucket in
                                if let window = group.window(for: bucket) {
                                    let label = bucket.window == "weekly" ? "Weekly" : bucket.window == "5h" ? "5-hour" : bucket.name
                                    quotaRow(window, label: label, tint: .indigo)
                                } else {
                                    LabeledContent(bucket.name) {
                                        if bucket.disabled { Text("Disabled") }
                                        else if let amount = bucket.remainingAmount { Text("\(amount.formatted()) remaining") }
                                        else { Text("Unavailable") }
                                    }.font(.callout)
                                }
                            }
                        }
                    }
                } else if model.antigravityRefreshing {
                    Text("Reading Antigravity…").font(.callout).foregroundStyle(.secondary)
                } else if model.antigravityError != nil {
                    Text("Quota unavailable").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("No cached reading yet. Enable agy statusLine or refresh in Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let error = model.antigravityError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 12) {
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }.scrollIndicators(.hidden)
            }
            Divider()
            HStack(spacing: 12) {
                Button(action: { model.refresh() }) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }.disabled(model.refreshing)
                Text("Every \(model.refreshMinutes) min").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings").help("Settings…")
                Button(action: { NSApp.terminate(nil) }) { Image(systemName: "power") }
                    .accessibilityLabel("Quit QuotaBar").help("Quit QuotaBar")
            }
            .buttonStyle(.borderless)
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
        .padding(16).frame(width: 380)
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
                if model.windows.isEmpty && (model.antigravity?.windows.isEmpty ?? true)
                    && model.credits?.isAvailable != true && !model.showCodexCredits {
                    Text("Available windows appear after a successful refresh.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.windows) { window in
                    Toggle(window.label, isOn: Binding(
                        get: { model.settings.selects(window) },
                        set: { model.select(window, enabled: $0) }
                    ))
                }
                if model.credits?.isAvailable == true || model.showCodexCredits {
                    Toggle("Codex Credits", isOn: $model.showCodexCredits)
                }
                ForEach(model.antigravity?.windows ?? []) { window in
                    Toggle(window.label, isOn: Binding(
                        get: { model.antigravityIDs.contains(window.id) },
                        set: { enabled in
                            if enabled { model.antigravityIDs.insert(window.id) }
                            else { model.antigravityIDs.remove(window.id) }
                        }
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
                    Button("Auto-detect") { model.codexPath = ""; model.refreshCodex() }
                    Button("Refresh Now") { model.refreshCodex() }.disabled(model.refreshing)
                }
                Text("To sign in, run codex login in Terminal. QuotaBar does not copy credentials or modify Pi settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Antigravity connection") {
                LabeledContent("Source", value: "Interactive agy statusLine cache")
                Text(model.agyExecutable ?? "Antigravity CLI (agy) not found")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("Choose executable…") { model.chooseAgyExecutable() }
                    Button("Auto-detect") { model.agyPath = "" }
                    Button("Refresh Now (CLI)") { model.refreshAntigravityManually() }.disabled(model.antigravityRefreshing)
                }
                if let error = model.antigravityError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                Text("Updates locally from interactive agy statusLine with no background CLI polling. Refresh Now (CLI) runs agy usage --json (agy 1.5.22+); avoid running it while another agy turn is active (antigravity-cli#1884).")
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
