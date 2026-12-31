#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The copy button of a code block: an icon at the right end of the block's band, level with its
/// first line of code. A click puts the block's code on the pasteboard, without its fences, and
/// the icon is a tick for a moment. It is drawn over the text and changes nothing in it.
package enum CopyButton {
    /// The square that takes the click, and the room between it and the right end of the band.
    static let side: CGFloat = 20
    package static let margin: CGFloat = 4
    /// How long the tick shows after a copy.
    package static let tickSeconds = 1.5

#if os(macOS)
    private static func symbol(_ name: String, color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: "Copy code")?.withSymbolConfiguration(configuration)
    }

    /// Drawn in the flipped coordinates of the text view. The square is first filled with the colour
    /// of the band, so a long first line of code goes under the button instead of through the icon.
    /// `clear`: the page has no background, so what is under the square is taken away instead.
    static func draw(in rect: NSRect, hovered: Bool, copied: Bool, clear: Bool = false) {
        // In a pane the block has an edge: the square stays under it, whatever the size of the text.
        let line = NSRect(x: rect.minX, y: rect.midY - Theme.lineHeight / 2 + 1, width: rect.width, height: Theme.lineHeight - 1)
        let square = NSBezierPath(roundedRect: Theme.inPane ? rect.intersection(line) : rect, xRadius: 4, yRadius: 4)
        if clear {
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .clear
            square.fill()
            NSGraphicsContext.current?.restoreGraphicsState()
        } else {
            NSColor.textBackgroundColor.setFill()
            square.fill()
        }
        (hovered ? NSColor.quaternaryLabelColor : Theme.codeBlockBackground).setFill()
        square.fill()
        let color: NSColor = hovered || copied ? .labelColor : Theme.copyIcon
        guard let image = symbol(copied ? "checkmark" : "doc.on.doc", color: color) else { return }
        let size = image.size
        let place = NSRect(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        image.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
#else
    static func draw(in rect: CGRect, hovered: Bool, copied: Bool) {
        let image=UIImage(systemName: copied ? "checkmark" : "doc.on.doc",withConfiguration:UIImage.SymbolConfiguration(pointSize:12))?.withTintColor(.secondaryLabel,renderingMode:.alwaysOriginal)
        image?.draw(in:rect.insetBy(dx:3,dy:3))
    }
#endif
}
