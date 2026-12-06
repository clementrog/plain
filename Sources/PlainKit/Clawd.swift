#if os(macOS)
import AppKit

/// Claude Code's mascot, drawn in its own pixels: a body, two arms, two eyes and four legs, on a grid
/// 14 wide and 12 high. Plain draws it wherever it shows Claude Code as the writer: the tabs, the
/// title, the palette's Agent row. No image file.
package enum Clawd {
    package static let orange = NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1)
    package static let eyes = NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1)

    /// A pose while it walks: which pair of legs is lifted, and whether its eyes are shut.
    package enum Pose: Sendable {
        case still, stepA, stepB, blink
    }

    /// Draws it fitted in `rect`, centred, in the current graphics context. `flipped`: the context's
    /// y goes down.
    package static func draw(in rect: NSRect, flipped: Bool, pose: Pose = .still) {
        let unit = min(rect.width / 14, rect.height / 12)
        let left = rect.midX - 7 * unit, bottom = rect.midY - 6 * unit
        // A cell of the grid, `y` counted down from its top.
        func cell(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            let top = flipped ? rect.midY - 6 * unit + y * unit : bottom + (12 - y - height) * unit
            return NSRect(x: left + x * unit, y: top, width: width * unit, height: height * unit)
        }
        orange.setFill()
        // A lifted leg is one cell shorter: its foot is off the ground.
        for (index, x) in [CGFloat(3), 5, 8, 10].enumerated() {
            let lifted = (pose == .stepA && index % 2 == 0) || (pose == .stepB && index % 2 == 1)
            NSBezierPath(rect: cell(x, 8, 1, lifted ? 2 : 3)).fill()
        }
        NSBezierPath(rect: cell(2, 1, 10, 7)).fill()
        NSBezierPath(rect: cell(0, 4, 2, 2)).fill()
        NSBezierPath(rect: cell(12, 4, 2, 2)).fill()
        eyes.setFill()
        let open: CGFloat = pose == .blink ? 0.4 : 2
        let eyeTop: CGFloat = pose == .blink ? 4.3 : 3
        NSBezierPath(rect: cell(4, eyeTop, 1, open)).fill()
        NSBezierPath(rect: cell(9, eyeTop, 1, open)).fill()
    }

    /// The same, as an image of `size` points, for a layer or a menu.
    package static func image(size: NSSize, pose: Pose = .still) -> NSImage {
        let image = NSImage(size: size, flipped: true) { bounds in
            draw(in: bounds, flipped: true, pose: pose)
            return true
        }
        image.accessibilityDescription = "Claude"
        return image
    }
}

#endif
