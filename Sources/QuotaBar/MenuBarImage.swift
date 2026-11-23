import AppKit

enum QuotaProvider: String, CaseIterable {
    case codex, antigravity

    var name: String { self == .codex ? "Codex" : "Antigravity" }

    private static let marks: [Self: NSImage] = Dictionary(uniqueKeysWithValues: allCases.map { provider in
        let name = provider.rawValue
        let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons")
            ?? Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "ProviderIcons")!
        let image = NSImage(contentsOf: url)!
        image.isTemplate = true
        return (provider, image)
    })

    var mark: NSImage { Self.marks[self]! }
}

struct StatusRow: Equatable {
    let provider: QuotaProvider
    let text: String
}

/// One template image keeps both rows inside the standard status button's hit area
/// and lets macOS tint the complete item for the menu bar background and selection.
enum MenuBarImage {
    static func render(_ rows: [StatusRow]) -> NSImage {
        guard !rows.isEmpty else {
            return NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "QuotaBar")!
        }
        let stacked = rows.count == 2
        let rowHeight: CGFloat = stacked ? 11 : 18
        let markSize: CGFloat = stacked ? 10 : 15
        let textX = markSize + 4
        let font = NSFont.monospacedDigitSystemFont(ofSize: stacked ? 10 : 12, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let lines = rows.map { NSAttributedString(string: $0.text, attributes: attributes) }
        let width = lines.map { $0.size().width }.max() ?? 0
        let size = NSSize(width: ceil(textX + width), height: rowHeight * CGFloat(rows.count))
        let image = NSImage(size: size, flipped: false) { _ in
            for (index, row) in rows.enumerated() {
                let bottom = size.height - CGFloat(index + 1) * rowHeight
                row.provider.mark.draw(in: NSRect(x: 0, y: bottom + (rowHeight - markSize) / 2,
                                                  width: markSize, height: markSize))
                let line = lines[index]
                line.draw(at: NSPoint(x: textX, y: bottom + (rowHeight - line.size().height) / 2))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
