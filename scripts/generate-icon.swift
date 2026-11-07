import AppKit

// Original QuotaBar artwork: a quota ring shaped like the letter Q.
let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("quotabar-icon-" + UUID().uuidString)
let iconset = temporary.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat) {
    color.setStroke()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.stroke()
}
func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw NSError(domain: "QuotaBar.Icon", code: Int(process.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "Icon tool failed: \(executable)"])
    }
}

let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
let plate = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 202, yRadius: 202)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
shadow.shadowBlurRadius = 22
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
color(0x2265D8).setFill()
plate.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: color(0x62B4FF), ending: color(0x1645BF))!.draw(in: plate, angle: -65)
stroke(NSBezierPath(ovalIn: NSRect(x: 255, y: 255, width: 514, height: 514)),
       color: NSColor.white.withAlphaComponent(0.23), width: 83)
let arc = NSBezierPath()
arc.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 257, startAngle: 42, endAngle: 321, clockwise: false)
stroke(arc, color: .white, width: 83)
let tail = NSBezierPath()
tail.move(to: NSPoint(x: 589, y: 429))
tail.line(to: NSPoint(x: 744, y: 274))
stroke(tail, color: .white, width: 77)
color(0xD7EEFF).setFill()
NSBezierPath(ovalIn: NSRect(x: 463, y: 463, width: 98, height: 98)).fill()
image.unlockFocus()

let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
let source = temporary.appendingPathComponent("source.png")
try png.write(to: source)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = String(size * scale)
        let suffix = scale == 2 ? "@2x" : ""
        let output = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try run("/usr/bin/sips", ["-z", pixels, pixels, source.path, "--out", output.path])
    }
}
let resources = project.appendingPathComponent("Resources")
let images = project.appendingPathComponent("docs/images")
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path])
try run("/usr/bin/sips", ["-z", "256", "256", source.path, "--out", images.appendingPathComponent("app-icon.png").path])
print("Generated Resources/AppIcon.icns and docs/images/app-icon.png")
