import AppKit

/// The monochrome Semono mark used by the menu bar in icon-only mode.
///
/// It is a template-style glyph (axis plus the chart line from the app icon),
/// not a scaled app icon: menu bar icons are drawn in the label colour and
/// share the optical weight of the system symbols around them.
enum SemonoMark {
    /// Design box; all coordinates below are expressed inside this square.
    private static let designSize: CGFloat = 20

    static func draw(in rect: CGRect, color: NSColor) {
        guard rect.width > 2, rect.height > 2 else { return }
        let scale = min(rect.width, rect.height) / designSize
        let originX = rect.midX - designSize * scale / 2
        let originY = rect.midY - designSize * scale / 2

        // Design coordinates use y-down for readability; AppKit is y-up.
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: originX + x * scale, y: originY + (designSize - y) * scale)
        }

        let path = NSBezierPath()
        path.lineWidth = max(1.5, 2 * scale)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        // Match the app icon's lower-left origin and rounded elbow.
        path.move(to: point(3, 4))
        path.line(to: point(3, 14.5))
        path.curve(to: point(5.5, 17), controlPoint1: point(3, 16.2), controlPoint2: point(3.8, 17))
        path.line(to: point(17, 17))

        path.move(to: point(6.5, 12))
        path.line(to: point(10, 8.5))
        path.line(to: point(12.5, 11))
        path.line(to: point(17, 6.5))

        color.setStroke()
        path.stroke()
    }
}
