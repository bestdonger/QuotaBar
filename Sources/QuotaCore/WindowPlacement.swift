import Foundation
import CoreGraphics

/// AppKit screen coordinates are global points, not pixels. Displays can have negative origins.
public enum WindowPlacement {
    public static func activationPoint(isMouseEvent: Bool, mouseLocation: CGPoint, buttonFrame: CGRect) -> CGPoint {
        isMouseEvent ? mouseLocation : CGPoint(x: buttonFrame.midX, y: buttonFrame.midY)
    }

    public static func screenIndex(at point: CGPoint, frames: [CGRect]) -> Int? {
        if let index = frames.firstIndex(where: { $0.contains(point) }) { return index }
        return frames.indices.min { a, b in
            distanceSquared(point, to: frames[a]) < distanceSquared(point, to: frames[b])
        }
    }

    private static func distanceSquared(_ point: CGPoint, to frame: CGRect) -> CGFloat {
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return dx * dx + dy * dy
    }

    public static func constrained(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        return CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                      y: min(max(frame.minY, area.minY), area.maxY - height),
                      width: width, height: height)
    }

    public static func panel(size: CGSize, anchor: CGPoint, visibleFrame: CGRect) -> CGRect {
        constrained(CGRect(x: anchor.x - size.width / 2,
                           y: visibleFrame.maxY - size.height - 8,
                           width: size.width, height: size.height), to: visibleFrame)
    }

    public static func centered(size: CGSize, visibleFrame: CGRect) -> CGRect {
        constrained(CGRect(x: visibleFrame.midX - size.width / 2,
                           y: visibleFrame.midY - size.height / 2,
                           width: size.width, height: size.height), to: visibleFrame)
    }
}
