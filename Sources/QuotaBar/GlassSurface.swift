import AppKit

/// One system material behind the content; no opaque SwiftUI background covers the glass.
@MainActor
enum GlassSurface {
    static func wrap(_ content: NSView, cornerRadius: CGFloat = 20) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = ContentGlassView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            pin(content, to: glass)
            return glass
        }
        let material = ContentMaterialView()
        material.material = .popover
        material.blendingMode = .behindWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = cornerRadius
        material.layer?.masksToBounds = true
        material.addSubview(content)
        pin(content, to: material)
        return material
    }

    private static func pin(_ content: NSView, to container: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

@available(macOS 26.0, *)
private final class ContentGlassView: NSGlassEffectView {
    override var fittingSize: NSSize { contentView?.fittingSize ?? super.fittingSize }
}

private final class ContentMaterialView: NSVisualEffectView {
    override var fittingSize: NSSize { subviews.first?.fittingSize ?? super.fittingSize }
}
