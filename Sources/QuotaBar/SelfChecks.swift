import AppKit
import SwiftUI
import QuotaCore

/// Explicit opt-in QA command. Uses isolated preferences and labeled fixture data only.
@MainActor
enum SelfChecks {
    static func run(outputDirectory: String?) async throws {
        let suite = "local.quotabar.qa." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("preferences suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/usr/bin/true", forKey: "codexPath")
        defaults.set("/usr/bin/true", forKey: "agyPath")
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let source = SelfCheckQuotaSource()
        let agySource = SelfCheckAntigravitySource()
        let model = AppModel(defaults: defaults,
                             cacheDirectory: cacheDir,
                             fetchQuota: { try await source.fetch($0) },
                             locateAgy: { $0 == "/usr/bin/true" ? $0 : nil },
                             fetchAntigravity: { try await agySource.fetch($0) })
        defer { model.stop() }
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw CheckError.failed(name) }
            print("PASS " + name)
        }
        try check(model.refreshMinutes == 1, "default refresh is one minute")
        try check(model.showQuota && model.showCountdown && !model.showCodexCredits && model.selectedIDs == nil,
                  "default display preferences")
        model.showQuota = false
        model.showCountdown = false
        model.showCodexCredits = true
        model.refreshMinutes = 10
        model.selectedIDs = []
        let restored = AppModel(defaults: defaults,
                                cacheDirectory: cacheDir,
                                fetchQuota: { try await source.fetch($0) },
                                locateAgy: { $0 == "/usr/bin/true" ? $0 : nil },
                                fetchAntigravity: { try await agySource.fetch($0) })
        defer { restored.stop() }
        try check(!restored.showQuota && !restored.showCountdown && restored.showCodexCredits
                  && restored.refreshMinutes == 10 && restored.selectedIDs == [],
                  "preferences survive model recreation")
        model.showQuota = true
        model.showCountdown = true
        model.showCodexCredits = false
        model.selectedIDs = nil
        model.refreshMinutes = 1
        let now = Date()
        model.now = now
        model.windows = [QuotaWindow(id: "codex:10080", label: "Weekly", remaining: 83,
                                    resetAt: now.addingTimeInterval(3 * 86400 + 6 * 3600), minutes: 10080)]
        model.lastUpdated = now
        try check(model.title == "Weekly: 83% · 3d 6h", "weekly default title")
        model.errorMessage = QuotaError.unavailable.localizedDescription
        try check(model.stale && model.title.contains("83%") && model.title.contains("Stale"), "failed refresh retains marked reading")
        model.errorMessage = nil
        model.now = now.addingTimeInterval(400)
        try check(model.stale, "aged reading marked stale")
        model.now = now
        model.select(model.windows[0], enabled: false)
        try check(model.title.isEmpty, "all windows hidden leaves icon only")
        model.selectedIDs = nil
        model.refresh()
        for _ in 0..<200 {
            if !model.refreshing { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let fixtureRequests = await source.calls
        let agyCallsAfterRefresh = await agySource.calls
        try check(fixtureRequests > 0 && agyCallsAfterRefresh == 0 && !model.refreshing
                  && model.errorMessage == nil && model.antigravityError == nil
                  && model.windows.contains { $0.id == "codex:10080" && $0.remaining == 83 }
                  && model.credits?.panelValue == "56,321 credits",
                  "general refresh uses injected Codex fixture and never launches agy CLI")
        // Seed Antigravity via explicit manual CLI refresh for QA fixture rendering.
        model.refreshAntigravityManually()
        for _ in 0..<200 {
            if !model.antigravityRefreshing { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try check(await agySource.calls == 1 && model.antigravity?.windows.first?.percent == "89%",
                  "manual Antigravity refresh updates reading and writes cache")
        let panelContent = NSHostingView(rootView: QuotaPanel(model: model, openSettings: {}))
        let settingsContent = NSHostingView(rootView: SettingsPanel(model: model))
        let panelSurface = GlassSurface.wrap(panelContent)
        let settingsSurface = GlassSurface.wrap(settingsContent)
        if #available(macOS 26.0, *) {
            try check((panelSurface as? NSGlassEffectView)?.contentView === panelContent,
                      "quota panel uses native Liquid Glass with embedded content")
            try check((settingsSurface as? NSGlassEffectView)?.contentView === settingsContent,
                      "settings use native Liquid Glass with embedded content")
        } else {
            try check(panelSurface is NSVisualEffectView, "quota panel uses system material on older macOS")
            try check(settingsSurface is NSVisualEffectView, "settings use system material on older macOS")
        }
        if let directory = outputDirectory {
            let url = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try render(QuotaPanel(model: model, openSettings: {}), size: NSSize(width: 380, height: 490),
                       to: url.appendingPathComponent("panel-fixture.png"))
            let settings = SettingsWindow(model: model)
            settings.orderBack(nil)
            try await Task.sleep(nanoseconds: 100_000_000)
            try saveImage(of: settings.settingsContent, to: url.appendingPathComponent("settings-fixture.png"))
            settings.close()
            model.errorMessage = QuotaError.authentication.localizedDescription
            try render(QuotaPanel(model: model, openSettings: {}), size: NSSize(width: 380, height: 540),
                       to: url.appendingPathComponent("stale-fixture.png"))
            print("Rendered QA fixtures to " + directory)
            let controller = PanelController(model: model)
            defer { controller.stop() }
            for screen in NSScreen.screens {
                controller.toggle(at: CGPoint(x: screen.frame.maxX - 30, y: screen.frame.maxY - 10))
                try await Task.sleep(nanoseconds: 100_000_000)
                try check(controller.visiblePanelFrame.map { screen.visibleFrame.contains($0) && $0.width > 300 && $0.height > 150 } ?? false,
                          "live panel fits the chosen attached screen")
                controller.showSettings()
                try await Task.sleep(nanoseconds: 100_000_000)
                try check(controller.visibleSettingsFrame.map { screen.visibleFrame.contains($0) } ?? false,
                          "live settings follow the panel screen")
                controller.toggle(at: CGPoint(x: screen.frame.maxX - 30, y: screen.frame.maxY - 10))
                controller.dismissPanel()
                try check(controller.visiblePanelFrame == nil, "panel dismissal clears the old anchor window")
            }
        }
        print("10 app-state checks passed. No production preferences were changed.")
        try await PanelLayoutChecks.run(model: model)
        try await SettingsWindowChecks.run(model: model)
        try await RefreshChecks.run()
        try await AntigravityChecks.run()
        try UpdateChecks.run()
    }

    private static func render<V: View>(_ view: V, size: NSSize, to url: URL) throws {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        let hosting = GlassSurface.wrap(controller.view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        let fitting = controller.sizeThatFits(in: size)
        if fitting.width > 0 && fitting.height > 0 {
            window.setContentSize(fitting)
            hosting.frame = NSRect(origin: .zero, size: fitting)
        }
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        try saveImage(of: hosting, to: url)
        window.orderOut(nil)
    }

    private static func saveImage(of view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CheckError.failed("render bitmap")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CheckError.failed("render PNG") }
        try png.write(to: url)
    }

    enum CheckError: Error { case failed(String) }
}

private actor SelfCheckQuotaSource {
    private(set) var calls = 0

    func fetch(_ executable: String) throws -> QuotaResult {
        precondition(executable == "/usr/bin/true")
        calls += 1
        return QuotaResult(
            windows: [
                QuotaWindow(id: "codex:300", label: "5h", remaining: 0,
                            resetAt: Date().addingTimeInterval(2 * 3600 + 15 * 60), minutes: 300),
                QuotaWindow(id: "codex:10080", label: "Weekly", remaining: 83,
                            resetAt: Date().addingTimeInterval(3 * 86400 + 6 * 3600), minutes: 10080)
            ],
            credits: CreditsSnapshot(hasCredits: true, unlimited: false, balance: "56321.4375705000")
        )
    }
}

private actor SelfCheckAntigravitySource {
    private(set) var calls = 0

    func fetch(_ executable: String) throws -> AntigravityReading {
        precondition(executable == "/usr/bin/true")
        calls += 1
        let now = Date()
        return AntigravityReading(capturedAt: now, groups: [
            AntigravityReading.Group(name: "Gemini Models", buckets: [
                AntigravityReading.Bucket(id: "gemini-weekly", name: "Weekly Limit Remaining", window: "weekly",
                                          remainingFraction: 0.89, resetAt: now.addingTimeInterval(5 * 86400 + 15 * 3600)),
                AntigravityReading.Bucket(id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h",
                                          remainingFraction: 0.96, resetAt: now.addingTimeInterval(3 * 3600 + 26 * 60))
            ]),
            AntigravityReading.Group(name: "Claude and GPT models", buckets: [
                AntigravityReading.Bucket(id: "3p-weekly", name: "Weekly Limit Remaining", window: "weekly",
                                          remainingFraction: 0.36, resetAt: now.addingTimeInterval(5 * 86400 + 19 * 3600)),
                AntigravityReading.Bucket(id: "3p-5h", name: "Five Hour Limit Remaining", window: "5h",
                                          remainingFraction: 0.87, resetAt: now.addingTimeInterval(4 * 3600 + 59 * 60))
            ])
        ])
    }
}
