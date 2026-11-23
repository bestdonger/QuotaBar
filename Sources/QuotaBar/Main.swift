import AppKit
import SwiftUI
import Combine
import QuotaCore
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(snapshotDirectory: AntigravityFiles.directory)
    private var statusItem: NSStatusItem!
    private lazy var panels = PanelController(model: model)
    private var lastRows: [StatusRow]?
    private var subscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(togglePanel(_:))
        }
        panels.statusButton = statusItem.button
        subscription = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        updateStatus()
        model.start()
        model.updates.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.updateLoginStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        panels.stop()
        model.stop()
    }

    private func updateStatus() {
        let rows = model.statusRows(compact: true)
        if rows != lastRows {
            statusItem.button?.image = MenuBarImage.render(rows)
            lastRows = rows
        }
        let details = model.statusRows(compact: false).map { "\($0.provider.name): \($0.text)" }.joined(separator: "\n")
        let description = details.isEmpty ? "QuotaBar" : details
        statusItem.button?.toolTip = description
        statusItem.button?.setAccessibilityLabel(description)
        panels.layoutPanel()
    }

    @objc private func togglePanel(_ button: NSStatusBarButton) {
        guard let window = button.window else { return }
        let mouseEvents: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown,
                                                 .rightMouseUp, .otherMouseDown, .otherMouseUp]
        let isMouseEvent = NSApp.currentEvent.map { mouseEvents.contains($0.type) } ?? false
        let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        panels.toggle(at: WindowPlacement.activationPoint(isMouseEvent: isMouseEvent,
            mouseLocation: NSEvent.mouseLocation, buttonFrame: buttonFrame))
    }
}

@main
struct QuotaBarMain {
    @MainActor
    static func main() {
        // A child that exits early must produce an error, not terminate QuotaBar via SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.contains("--check") {
            do {
                guard let path = CodexClient.locate() else { throw QuotaError.missingCodex }
                let result = try CodexClient.fetch(executable: path)
                let data = try JSONSerialization.data(withJSONObject: [
                    "windows": result.windows.map { window -> [String: Any] in
                        ["id": window.id, "label": window.label, "remainingPercent": window.remaining,
                         "resetAt": window.resetAt.map { ISO8601DateFormatter().string(from: $0) } ?? "unknown"]
                    },
                    "menuBar": QuotaDisplay.title(windows: result.windows, settings: DisplaySettings(), now: Date(),
                                                   stale: false, hasLoaded: true, loading: false,
                                                   blocked: result.ordinaryUsageAllowed == false)
                ], options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs("QuotaBar: \((error as? QuotaError)?.localizedDescription ?? "Connection failed")\n", stderr)
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--self-test") {
            app.setActivationPolicy(.accessory)
            let index = CommandLine.arguments.firstIndex(of: "--render-fixtures")
            let output = index.flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
            Task { @MainActor in
                do { try await SelfChecks.run(outputDirectory: output); exit(0) }
                catch { fputs("App-state check failed: \(error)\n", stderr); exit(1) }
            }
            app.run()
            return
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
