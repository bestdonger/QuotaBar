import AppKit
import Sparkle

// A separate, synthetic app. This code is never linked into QuotaBar.
@MainActor
final class Harness: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    private let info = Bundle.main.infoDictionary!
    private var controller: SPUStandardUpdaterController!
    private var timer: Timer?
    private var clicked = Set<String>()
    private var appeared: [String: Date] = [:]
    private var manualCheckStarted = false
    private var finished = false
    private var started = Date()

    private var directory: URL { URL(fileURLWithPath: info["QBTestDirectory"] as! String) }
    private var scenario: String { info["QBTestScenario"] as! String }

    func record(_ event: String, _ extra: [String: Any] = [:]) {
        var data = extra
        data["event"] = event
        data["time"] = Date().timeIntervalSince1970
        let line = try! JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) + Data([10])
        let url = directory.appendingPathComponent("events.ndjson")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let file = try! FileHandle(forWritingTo: url)
        try! file.seekToEnd()
        try! file.write(contentsOf: line)
        try! file.close()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        precondition(Bundle.main.bundleIdentifier!.hasPrefix("local.quotabar.update-test."))
        NSApp.setActivationPolicy(.accessory)
        if info["CFBundleVersion"] as? String == "101" {
            let preserved = UserDefaults.standard.string(forKey: "fixtureMarker") == "preserve-me"
                && UserDefaults.standard.integer(forKey: "refreshMinutes") == 10
                && UserDefaults.standard.bool(forKey: "showQuota") == false
                && UserDefaults.standard.string(forKey: "codexPath") == "/fixture/codex"
            record("relaunched", ["preferencesPreserved": preserved])
            NSApp.terminate(nil)
            return
        }
        UserDefaults.standard.set("preserve-me", forKey: "fixtureMarker")
        UserDefaults.standard.set(10, forKey: "refreshMinutes")
        UserDefaults.standard.set(false, forKey: "showQuota")
        UserDefaults.standard.set("/fixture/codex", forKey: "codexPath")
        UserDefaults.standard.synchronize()
        record("launched")
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do { try controller.updater.start() }
        catch { record("start-error", ["message": error.localizedDescription]); NSApp.terminate(nil); return }
        timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { true }
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { [] }

    private func buttons(_ view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }

    private func capture(_ window: NSWindow, name: String) {
        guard let view = window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    private func tick() {
        if Date().timeIntervalSince(started) > 70 {
            record("timeout", ["buttons": NSApp.windows.filter(\.isVisible).flatMap { $0.contentView.map(buttons) ?? [] }.map(\.title)])
            NSApp.terminate(nil)
            return
        }
        for window in NSApp.windows where window.isVisible {
            for button in window.contentView.map(buttons) ?? [] where button.isEnabled && !button.isHidden {
                let title = button.title
                // Use actual Sparkle windows/buttons, with deliberate pauses proving no pre-consent download.
                if ["Don’t Check", "Install Update", "Install and Relaunch"].contains(title), !clicked.contains(title) {
                    if appeared[title] == nil {
                        appeared[title] = Date()
                        capture(window, name: title == "Don’t Check" ? "permission" : "update")
                        record("prompt", ["button": title])
                    }
                    if Date().timeIntervalSince(appeared[title]!) > 1.5 {
                        clicked.insert(title)
                        record("click", ["button": title])
                        button.performClick(nil)
                        return
                    }
                }
                if ["OK", "Cancel Update"].contains(title), manualCheckStarted {
                    record("acknowledge", ["button": title])
                    button.performClick(nil)
                    return
                }
            }
        }
        if clicked.contains("Don’t Check"), !manualCheckStarted, controller.updater.canCheckForUpdates {
            manualCheckStarted = true
            record("manual-check")
            controller.checkForUpdates(nil)
        }
    }

    private func errorCodes(_ error: NSError) -> [Int] {
        var codes = error.domain == SUSparkleErrorDomain ? [error.code] : []
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { codes += errorCodes(underlying) }
        for underlying in error.userInfo["NSMultipleUnderlyingErrorsKey"] as? [NSError] ?? [] {
            codes += errorCodes(underlying)
        }
        return codes
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard manualCheckStarted, !finished else { return }
        finished = true
        var details: [String: Any] = [:]
        if let error = error as NSError? {
            details["domain"] = error.domain
            details["code"] = error.code
            details["errorCodes"] = errorCodes(error)
            details["message"] = error.debugDescription
        }
        record("finished", details)
        if scenario != "success" { NSApp.terminate(nil) }
    }
}

@main
struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let harness = Harness()
        app.delegate = harness
        app.run()
        withExtendedLifetime(harness) {}
    }
}
