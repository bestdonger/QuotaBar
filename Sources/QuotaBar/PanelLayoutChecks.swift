import AppKit
import SwiftUI
import QuotaCore

@MainActor
enum PanelLayoutChecks {
    static func run(model: AppModel) async throws {
        let previousWindows = model.windows
        let previousCredits = model.credits
        let previousError = model.errorMessage
        let previousAllowed = model.allowed
        let previousAntigravity = model.antigravity
        defer {
            model.windows = previousWindows
            model.credits = previousCredits
            model.errorMessage = previousError
            model.allowed = previousAllowed
            model.antigravity = previousAntigravity
        }
        model.windows = (0..<3).map { index in
            QuotaWindow(id: "fixture-\(index)", label: "Fixture \(index)", remaining: 10,
                        resetAt: Date().addingTimeInterval(86400), minutes: 10080)
        }
        model.credits = CreditsSnapshot(hasCredits: true, unlimited: false, balance: "56321.44")
        model.errorMessage = QuotaError.authentication.localizedDescription
        model.allowed = false
        model.antigravity = AntigravityReading(capturedAt: Date(), groups: [
            AntigravityReading.Group(name: "Gemini Models", buckets: [
                AntigravityReading.Bucket(id: "gemini-weekly", name: "Weekly", window: "weekly",
                                          remainingFraction: 0.89, resetAt: Date().addingTimeInterval(86400)),
                AntigravityReading.Bucket(id: "gemini-5h", name: "5h", window: "5h",
                                          remainingFraction: 0.96, resetAt: Date().addingTimeInterval(3600))
            ])
        ])
        for availableHeight in [CGFloat(434), 300] {
            var actions = CGRect.zero
            let hosting = NSHostingController(rootView: QuotaPanel(model: model, openSettings: {},
                onActionsLayout: { actions = $0 }))
            hosting.sizingOptions = []
            let proposed = NSSize(width: 380, height: availableHeight)
            let fitting = hosting.sizeThatFits(in: proposed)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: fitting), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = GlassSurface.wrap(hosting.view)
            defer { window.orderOut(nil) }
            window.orderBack(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
            guard fitting.height <= availableHeight && window.frame.height <= availableHeight else {
                throw SelfChecks.CheckError.failed("panel ignores proposed \(availableHeight)-point height: \(window.frame)")
            }
            print("PASS crowded panel respects \(Int(availableHeight))-point height")
            guard actions.width > 100 && actions.height > 10 && actions.minY >= 0
                    && actions.maxY <= window.contentView!.bounds.height else {
                throw SelfChecks.CheckError.failed("actions clipped at \(availableHeight): actions=\(actions), panel=\(window.frame)")
            }
            print("PASS Refresh / Settings / Quit remain visible at \(Int(availableHeight)) points")
        }
        print("4 constrained panel layout checks passed with actual SwiftUI geometry.")
    }
}
