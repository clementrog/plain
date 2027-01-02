#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// What is drawn in place of some characters: a bullet for a list marker, a checkbox for a task
/// box, lines for the pipes and the `---` row of a table drawn as a grid. The characters stay in
/// the text and keep their place; only their glyphs are not drawn. On the revealed line they are
/// drawn as typed. Drawing and the dump both ask here, so the checks see what is drawn.
package enum Shapes {
    package enum Kind: Equatable {
        case bullet(level: Int)
        case box(done: Bool)
        /// A character of a task box the caret is inside: its `[`, what is in it and its `]` are
        /// drawn as typed, dimmed, in the room the box takes.
        case typedBox
        /// A pipe of a grid: the grid's lines are drawn in its place.
        case gridPipe
        /// A character of a grid's `---` row: the row is a thin line.
        case gridRule
        /// The `>` of a quote: a bar down the side of its line.
        case quoteBar
        /// A character of a code block's fence line: nothing drawn on it but its language, at the right.
        case fence
        /// The first character of a note: the note's mark.
        case note
        /// A character of a thematic break or of the row under a heading: a thin rule across the line.
        case rule

        var isBox: Bool {
            switch self {
            case .box, .typedBox: return true
            default: return false
            }
        }
    }

    static func kind(style: Style, grid: Int?, revealed: Bool) -> Kind? {
        guard !revealed else { return nil }
        if style.contains(.noteStart) { return style.contains(.blockNote) ? nil : .note } // a note on a block: in the margin
        if style.contains(.rule) { return .rule }
        if style.contains(.quoteMark) { return .quoteBar }
        if style.contains(.fence) { return .fence }
        if grid == TableLayout.gridRule { return .gridRule }
        if grid == TableLayout.gridPipe { return .gridPipe }
        if style.contains(.bullet) { return .bullet(level: style.level) }
        return nil
    }

    /// Every character of a range that is drawn as a shape, in order.
    package static func characters(in range: NSRange, of storage: NSTextStorage, revealed: Typesetting?) -> [(index: Int, kind: Kind)] {
        var found: [(index: Int, kind: Kind)] = []
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return found }
        storage.enumerateAttributes(in: clamped, options: []) { attributes, run, _ in
            let style = Style.of(attributes[.plainStyle])
            let grid = (attributes[.plainGrid] as? NSNumber)?.intValue
            guard grid != nil || !style.intersection([.bullet, .box, .quoteMark, .fence, .noteStart, .rule]).isEmpty else { return }
            for index in run.location..<NSMaxRange(run) {
                // A task's box is drawn on the revealed line too, but when the caret is inside it.
                if style.contains(.box) {
                    let typed = revealed?.typedBox.map { NSLocationInRange(index, $0) } ?? false
                    found.append((index, typed ? .typedBox : .box(done: style.contains(.done))))
                    continue
                }
                // A note is an inline element: shown as typed only when the caret is in or next to it.
                let isRevealed = style.contains(.noteStart) ? revealed?.shows(index, style) == true
                    : revealed?.revealed.map { NSLocationInRange(index, $0) } ?? false
                if let kind = kind(style: style, grid: grid, revealed: isRevealed) { found.append((index, kind)) }
            }
        }
        return found
    }

    /// The height of a grid's `---` row: with the lines above and below it, a double line under the header.
#if canImport(UIKit)
    package static let ruleHeight: CGFloat = 0
#else
    package static let ruleHeight: CGFloat = 2
#endif
    /// The corners of a code block's band.
#if canImport(UIKit)
    static let bandRadius: CGFloat = 4
#else
    static let bandRadius: CGFloat = 6
#endif
    /// How wide a quote's bar is. Its ends are round where the quote starts and stops.
    static let quoteBarWidth: CGFloat = 2

    /// A bar down the side of a quote's line, at the place of its `>`, the whole height of the line.
    /// The bars of the lines of one quote meet: only the first line's top and the last line's bottom are round.
    static func drawQuoteBar(over glyph: NSRect, top: CGFloat, bottom: CGFloat, roundTop: Bool, roundBottom: Bool) {
        lineColor.setFill()
        let bar = NSRect(x: (glyph.minX + 1).rounded(), y: top, width: quoteBarWidth, height: bottom - top)
        let radius = quoteBarWidth / 2
        guard roundTop || roundBottom else { return bar.fill(using: .sourceOver) }
        // Round where asked, square where the bar goes on: the square part is clipped off a round bar.
        NSGraphicsContext.saveGraphicsState()
        bar.clip()
        NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY - (roundTop ? 0 : radius), width: bar.width,
                                         height: bar.height + (roundTop ? 0 : radius) + (roundBottom ? 0 : radius)),
                     xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    static var lineColor: NSColor { Theme.line }
    static var separatorColor: NSColor { Theme.separator }
    static var headerColor: NSColor { Theme.tableHeaderBackground }

    /// A bullet in the middle of the glyph it stands for, at the height of the middle of a lowercase letter.
    static func drawBullet(level: Int, in glyph: NSRect, lineTop: CGFloat) {
#if canImport(UIKit)
        let diameter:CGFloat = 5
        let font=Theme.font
        let baseline=((Theme.lineHeight-font.lineHeight)/2+font.ascender).rounded()
        let center=CGPoint(x:glyph.midX,y:lineTop+baseline-font.xHeight/2)
#else
        let diameter = Theme.fontSize * 5 / 13
        let center = NSPoint(x: glyph.midX, y: lineTop + Theme.baseline - Theme.mono.xHeight / 2)
#endif
        let rect = NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        Theme.secondary.set()
        switch level {
        case 0:
            NSBezierPath(ovalIn: rect).fill()
        case 1:
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
        default:
            NSBezierPath(rect: rect.insetBy(dx: 0.3, dy: 0.3)).fill()
        }
    }

    /// The `[`, what is in it and the `]` of a box the caret is inside, as typed and dimmed, each in
    /// a third of the room the box takes: two cells when the box takes the place of the bullet,
    /// so nothing on the line moves.
    static func drawTypedBox(_ typed: String, font: NSFont, over glyphs: NSRect, baseline: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.dim]
        let pieces = typed.map(String.init)
        let slot = glyphs.width / CGFloat(max(pieces.count, 1))
        for (index, piece) in pieces.enumerated() {
            let width = (piece as NSString).size(withAttributes: attributes).width
            let x = glyphs.minX + slot * CGFloat(index) + (slot - width) / 2
            (piece as NSString).draw(with: NSRect(x: x, y: baseline, width: width + 1, height: glyphs.height),
                                     options: [], attributes: attributes, context: nil)
        }
    }

    /// Where a checkbox is drawn: in the middle of the three glyphs of `[ ]`, at the height of a capital letter.
    static func boxRect(over glyphs: NSRect, lineTop: CGFloat) -> NSRect {
#if canImport(UIKit)
        let side:CGFloat = 15
#else
        let side = Theme.scaled(12)
#endif
        let center = NSPoint(x: glyphs.midX, y: lineTop + Theme.baseline - Theme.mono.capHeight / 2)
        return NSRect(x: (center.x - side / 2).rounded(), y: (center.y - side / 2).rounded(), width: side, height: side)
    }

    static func drawBox(done: Bool, over glyphs: NSRect, lineTop: CGFloat) {
        let rect = boxRect(over: glyphs, lineTop: lineTop), side = rect.width
        if done {
            Theme.boxFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            // A tick, in the flipped coordinates of the text view: y grows downwards.
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: rect.minX + side * 0.24, y: rect.minY + side * 0.52))
            tick.line(to: NSPoint(x: rect.minX + side * 0.42, y: rect.minY + side * 0.70))
            tick.line(to: NSPoint(x: rect.minX + side * 0.77, y: rect.minY + side * 0.30))
            tick.lineWidth = 1.6
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            Theme.tick.setStroke()
            tick.stroke()
        } else {
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            outline.lineWidth = 1
            Theme.secondary.setStroke()
            outline.stroke()
        }
    }
}
