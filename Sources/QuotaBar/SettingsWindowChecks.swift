import AppKit

@MainActor
enum SettingsWindowChecks {
    static func run(model: AppModel) async throws {
        let window = SettingsWindow(model: model)
        defer { window.close() }
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw SelfChecks.CheckError.failed(name) }
            print("PASS " + name)
        }
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        try check(window.styleMask.contains(.fullSizeContentView) && window.titlebarAppearsTransparent
                  && window.titlebarSeparatorStyle == .none,
                  "settings title bar uses the full-window background without a separator")
        let surface = window.contentView!
        let glassFrame = surface.convert(surface.bounds, to: nil)
        try check(abs(glassFrame.height - window.frame.height) < 1,
                  "settings material spans the title bar and content")
        if #available(macOS 26.0, *) {
            try check((surface as? NSGlassEffectView)?.cornerRadius == 0,
                      "settings have no independent inner glass corners")
        } else {
            try check(surface.layer?.cornerRadius == 0,
                      "settings have no independent inner material corners")
        }
        for (appearance, size) in [(NSAppearance.Name.aqua, NSSize(width: 500, height: 690)),
                                   (.darkAqua, NSSize(width: 400, height: 420))] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
            guard let scroll = window.settingsContent.settingsScrollView, let bar = scroll.verticalScroller else {
                throw SelfChecks.CheckError.failed("missing settings scrollbar")
            }
            if scroll.scrollerStyle == .legacy {
                let knob = bar.rect(for: .knob)
                let hit = bar.convert(NSPoint(x: knob.minX + 1, y: knob.midY), to: nil)
                try check(knob.height > 20 && bar.testPart(hit) == .knob,
                          "settings thumb retains native length and drag target in \(appearance.rawValue)")
                guard let bitmap = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) else {
                    throw SelfChecks.CheckError.failed("cannot render settings scrollbar")
                }
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                let y = Int(knob.midY * CGFloat(bitmap.pixelsHigh) / bar.bounds.height)
                let ink = (0..<bitmap.pixelsWide).filter { (bitmap.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.05 }
                let width = CGFloat(ink.count) * bar.bounds.width / CGFloat(bitmap.pixelsWide)
                try check(abs(width - 3) < 0.6, "settings scrollbar paints a three-point thumb in \(appearance.rawValue)")
            } else {
                try check(bar.controlSize == .mini, "settings use the compact native overlay scrollbar")
            }
            let form = window.settingsContent.convert(window.settingsContent.bounds, to: nil)
            try check(abs(form.maxY - window.contentLayoutRect.maxY) < 1
                      && form.maxY < window.frame.height && form.width > 300,
                      "settings form stays below title bar in \(appearance.rawValue)")
        }
        try check([NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy {
            window.standardWindowButton($0)?.isHidden == false
        }, "native traffic-light window controls remain visible")
        print("Settings window layout and scrollbar checks passed.")
    }
}
