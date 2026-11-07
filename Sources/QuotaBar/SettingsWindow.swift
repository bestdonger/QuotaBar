import AppKit
import SwiftUI

/// The system window owns the outer corners; one glass surface spans its entire frame.
@MainActor
final class SettingsWindow: NSWindow {
    let settingsContent: NSView

    init(model: AppModel) {
        settingsContent = NSHostingView(rootView: SettingsPanel(model: model))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 690),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "QuotaBar Settings"
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isReleasedWhenClosed = false
        contentMinSize = NSSize(width: 360, height: 330)
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear

        let canvas = NSView()
        contentView = GlassSurface.wrap(canvas, cornerRadius: 0)
        canvas.addSubview(settingsContent)
        settingsContent.translatesAutoresizingMaskIntoConstraints = false
        let safeContent = contentLayoutGuide as! NSLayoutGuide
        // Only the material extends beneath the title bar. The form starts below it.
        NSLayoutConstraint.activate([
            settingsContent.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            settingsContent.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            settingsContent.topAnchor.constraint(equalTo: safeContent.topAnchor),
            settingsContent.bottomAnchor.constraint(equalTo: canvas.bottomAnchor)
        ])
    }
}
