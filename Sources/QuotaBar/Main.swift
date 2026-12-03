import AppKit
import SwiftUI
import Combine
import QuotaCore
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(cacheDirectory: AntigravityCache.defaultDirectory)
    private var statusItem: NSStatusItem!
    private lazy var panels = PanelController(model: model)
    private var lastRows: [StatusRow]?
    private var subscription: AnyCancellable?
    private var terminationSignals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let gate = model.antigravityGate
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let signalQueue = DispatchQueue(label: "local.quotabar.signal-shutdown", qos: .userInteractive)
        terminationSignals = [SIGTERM, SIGINT].map { sig in
            let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            source.setEventHandler {
                gate.terminateAll(preventFutureLaunches: true)
                Darwin.exit(128 + sig)
            }
            source.resume()
            return source
        }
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
        terminationSignals.forEach { $0.cancel() }
        terminationSignals = []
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
        if CommandLine.arguments.contains("--ingest-antigravity-statusline") {
            let dirIndex = CommandLine.arguments.firstIndex(of: "--cache-dir")
            let directory = dirIndex.flatMap { $0 + 1 < CommandLine.arguments.count ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1], isDirectory: true) : nil }
                ?? AntigravityCache.defaultDirectory
            let maxInputBytes = 1024 * 1024
            var input = Data()
            var chunk = [UInt8](repeating: 0, count: 16384)
            while input.count < maxInputBytes {
                let count = Darwin.read(STDIN_FILENO, &chunk, min(chunk.count, maxInputBytes - input.count))
                if count > 0 {
                    input.append(contentsOf: chunk.prefix(count))
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    exit(1)
                }
            }
            guard !input.isEmpty else { return }
            do {
                _ = try AntigravityCache.ingestStatusLine(
                    input, to: directory, fallbackSessionID: AntigravityCache.callerLaunchIdentifier()
                )
            } catch {
                exit(1)
            }
            return
        }
        if CommandLine.arguments.contains("--check") {
            let iso = ISO8601DateFormatter()
            let savedCodexPath = UserDefaults.standard.string(forKey: "codexPath") ?? ""
            do {
                guard let path = CodexClient.locate(override: savedCodexPath) else { throw QuotaError.missingCodex }
                let result = try CodexClient.fetch(executable: path)
                let now = Date()
                var payload: [String: Any] = [
                    "windows": result.windows.map { window -> [String: Any] in
                        ["id": window.id, "label": window.label, "remainingPercent": window.remaining,
                         "resetAt": window.resetAt.map { iso.string(from: $0) } ?? "unknown"]
                    },
                    "menuBar": QuotaDisplay.title(windows: result.windows, settings: DisplaySettings(), now: now,
                                                   stale: false, hasLoaded: true, loading: false,
                                                   blocked: result.ordinaryUsageAllowed == false,
                                                   credits: result.credits)
                ]
                if let credits = result.credits, credits.isAvailable {
                    payload["credits"] = [
                        "available": true,
                        "unlimited": credits.unlimited,
                        "display": credits.panelValue
                    ]
                }
                let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs("QuotaBar: \((error as? QuotaError)?.localizedDescription ?? "Connection failed")\n", stderr)
                exit(1)
            }
            return
        }
        if CommandLine.arguments.contains("--check-antigravity") {
            let iso = ISO8601DateFormatter()
            let savedAgyPath = UserDefaults.standard.string(forKey: "agyPath")
            let migratedLegacyAgyPath = UserDefaults.standard.string(forKey: "migratedLegacyAgyPath")
            let gate = AntigravityClient.RunGate()
            // Handle SIGINT/SIGTERM off-signal-stack so we can safely kill the isolated agy group and remove its scratch dir.
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)
            let signalQueue = DispatchQueue(label: "local.quotabar.check-signal-shutdown", qos: .userInteractive)
            let signals = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
                let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
                source.setEventHandler {
                    gate.terminateAll(preventFutureLaunches: true)
                    Darwin.exit(128 + sig)
                }
                source.resume()
                return source
            }
            defer { signals.forEach { $0.cancel() } }
            do {
                let candidates = AntigravityClient.locateCandidates(override: savedAgyPath,
                                                                    preferredLegacyPath: migratedLegacyAgyPath)
                guard !candidates.isEmpty else { throw AntigravityError.missingAgy }
                let (reading, _) = try AntigravityClient.fetch(candidates: candidates, gate: gate)
                let now = Date()
                let agySettings = DisplaySettings(selectedIDs: ["antigravity:gemini-weekly"])
                var payload: [String: Any] = [
                    "windows": reading.windows.map { window -> [String: Any] in
                        ["id": window.id, "label": window.label, "remainingPercent": window.remaining,
                         "resetAt": window.resetAt.map { iso.string(from: $0) } ?? "unknown"]
                    },
                    "menuBar": QuotaDisplay.title(windows: reading.windows, settings: agySettings, now: now,
                                                   stale: false, hasLoaded: true, loading: false)
                ]
                let amountBuckets: [[String: Any]] = reading.groups.flatMap { group in
                    group.buckets.compactMap { bucket -> [String: Any]? in
                        guard !bucket.disabled, bucket.remainingFraction == nil,
                              let amount = bucket.remainingAmount else { return nil }
                        return [
                            "id": "antigravity:\(bucket.id)",
                            "group": group.name,
                            "name": bucket.name,
                            "remainingAmount": amount,
                            "resetAt": bucket.resetAt.map { iso.string(from: $0) } ?? "unknown"
                        ]
                    }
                }
                if !amountBuckets.isEmpty {
                    payload["amountBuckets"] = amountBuckets
                }
                let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
            } catch {
                fputs("QuotaBar: \((error as? AntigravityError)?.localizedDescription ?? "Connection failed")\n", stderr)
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
