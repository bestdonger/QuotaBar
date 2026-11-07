import AppKit
import SwiftUI
import QuotaCore

private final class QuotaFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Positions windows from the actual menu click, not a cached NSPopover/status-item screen.
@MainActor
final class PanelController: NSObject {
    private let model: AppModel
    weak var statusButton: NSStatusBarButton?
    private var panel: QuotaFloatingPanel?
    private var panelHosting: NSHostingController<QuotaPanel>?
    private var settingsWindow: NSWindow?
    private var anchor: CGPoint = .zero
    private var screenID: NSNumber?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(model: AppModel) {
        self.model = model
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dismissPanel),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dismissPanel),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    private func id(of screen: NSScreen) -> NSNumber? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return WindowPlacement.screenIndex(at: point, frames: screens.map(\.frame)).map { screens[$0] }
    }

    private var anchoredScreen: NSScreen? {
        NSScreen.screens.first { id(of: $0) == screenID }
    }

    var visiblePanelFrame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }
    var visibleSettingsFrame: CGRect? { settingsWindow?.isVisible == true ? settingsWindow?.frame : nil }

    func toggle(at clickedPoint: CGPoint) {
        // The action supplies the physical click or the activated button\u0027s screen position.
        // Do not infer keyboard/accessibility activation from an unrelated mouse location.
        guard let target = screen(at: clickedPoint) else { return }
        if panel?.isVisible == true {
            let sameScreen = screenID == id(of: target)
            dismissPanel()
            if sameScreen { return }
        }
        anchor = clickedPoint
        screenID = id(of: target)
        model.now = Date()
        let hosting = NSHostingController(rootView: QuotaPanel(model: model, openSettings: { [weak self] in
            self?.showSettings()
        }))
        hosting.sizingOptions = []
        panelHosting = hosting
        let window = QuotaFloatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .popUpMenu
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = GlassSurface.wrap(hosting.view)
        panel = window
        layoutPanel()
        window.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    func layoutPanel() {
        guard let panel, let hosting = panelHosting, let target = anchoredScreen else { return }
        let visibleFrame = target.visibleFrame
        let size = hosting.sizeThatFits(in: NSSize(width: 380, height: visibleFrame.height - 16))
        panel.setFrame(WindowPlacement.panel(size: size, anchor: anchor,
                                             visibleFrame: visibleFrame), display: true)
    }

    private func installDismissMonitors() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.dismissPanel(); return nil }
            } else if event.window !== self.panel && event.window !== self.statusButton?.window {
                self.dismissPanel()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.dismissPanel()
        }
    }

    @objc func dismissPanel() {
        panel?.orderOut(nil)
        panel = nil
        panelHosting = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    func showSettings() {
        let target = (panel?.isVisible == true ? anchoredScreen : screen(at: NSEvent.mouseLocation))
        dismissPanel()
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 690),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "QuotaBar Settings"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 360, height: 300)
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = GlassSurface.wrap(NSHostingView(rootView: SettingsPanel(model: model)))
            settingsWindow = window
        }
        if let target, let settingsWindow {
            settingsWindow.setFrame(WindowPlacement.centered(size: settingsWindow.frame.size,
                                                             visibleFrame: target.visibleFrame), display: true)
        }
        model.updateLoginStatus()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.deminiaturize(nil)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func displaysChanged() {
        dismissPanel()
        guard let window = settingsWindow, window.isVisible else { return }
        // Keep an existing position if still visible. If its display disappeared, move it
        // to the pointer's remaining display rather than retaining off-screen coordinates.
        let target = NSScreen.screens.first { $0.frame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) }
            ?? screen(at: NSEvent.mouseLocation)
        if let target {
            window.setFrame(WindowPlacement.constrained(window.frame, to: target.visibleFrame), display: true)
        }
    }

    func stop() {
        dismissPanel()
        settingsWindow?.close()
        settingsWindow = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
