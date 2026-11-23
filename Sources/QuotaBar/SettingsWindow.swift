import AppKit
import SwiftUI

/// Keep AppKit's full-width hit target for paging and dragging. Only the painted thumb is narrower.
private final class SettingsScroller: NSScroller {
    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled else { return }
        let knob = rect(for: .knob)
        guard knob.height > 0 else { return }
        let ink = NSRect(x: floor(knob.midX - 1.5), y: knob.minY, width: 3, height: knob.height)
        NSColor.labelColor.withAlphaComponent(hitPart == .knob ? 0.5 : 0.28).setFill()
        NSBezierPath(roundedRect: ink, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

private final class SettingsFormHost: NSHostingView<SettingsPanel> {
    override func layout() {
        super.layout()
        guard let scroll = settingsScrollView, let scroller = scroll.verticalScroller else { return }
        if scroll.scrollerStyle == .overlay {
            if scroller.controlSize != .mini { scroller.controlSize = .mini }
        } else if !(scroller is SettingsScroller) {
            scroll.verticalScroller = SettingsScroller(frame: scroller.frame)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

extension NSView {
    var settingsScrollView: NSScrollView? {
        if let scroll = self as? NSScrollView { return scroll }
        for child in subviews {
            if let scroll = child.settingsScrollView { return scroll }
        }
        return nil
    }
}

/// The system window owns the outer corners; one glass surface spans its entire frame.
@MainActor
final class SettingsWindow: NSWindow {
    let settingsContent: NSView

    init(model: AppModel) {
        settingsContent = SettingsFormHost(rootView: SettingsPanel(model: model))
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
