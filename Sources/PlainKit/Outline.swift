#if os(macOS)
import AppKit

/// Go to a section: ⇧⌘O opens the ⌘K palette on its list of the text's headings, where typing
/// filters and completes, and Return or a click goes to one. See Commands.swift. Markdown only.
extension EditorTextView {
    /// Edit > Go to Section…: the palette's list of sections, or the palette closed when it is shown.
    /// Beeps in YAML or when the text has no heading.
    @objc package func showHeadings(_ sender: Any?) {
        if let shown = Commands.shown, shown.isShown {
            shown.close(giveBack: true)
            return
        }
        showCommands(sections: true)
    }

    /// Puts the line that starts at `index` at the top of the window, as far as the text allows,
    /// with the caret at its start, its markers shown as after a click. `animated`: the window
    /// scrolls there in 80 ms, at once with Reduce Motion.
    package func goToLine(at index: Int, animated: Bool = false) {
        guard let layoutManager, let textContainer, let storage = textStorage else { return }
        let length = storage.length
        let location = min(max(index, 0), length)
        arm(caret: location)
        guard let scroll = enclosingScrollView else { return }
        var lineTop: CGFloat = 0
        if length > 0 {
            let text = storage.string as NSString
            let line = text.lineRange(for: NSRange(location: min(location, length - 1), length: 0))
            // Everything above, and the line itself, must be laid out for the position to be exact.
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(line)))
            if location >= length, layoutManager.extraLineFragmentTextContainer === textContainer {
                lineTop = layoutManager.extraLineFragmentRect.minY
            } else {
                let glyph = layoutManager.glyphIndexForCharacter(at: line.location)
                lineTop = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            }
            sizeToFit()
        }
        let clip = scroll.contentView
        let top = convert(NSPoint(x: 0, y: lineTop + textContainerOrigin.y), to: clip)
        let wanted = NSRect(origin: NSPoint(x: 0, y: top.y), size: clip.bounds.size)
        let origin = clip.constrainBoundsRect(wanted).origin
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, origin != clip.bounds.origin else {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated { scroll.reflectScrolledClipView(clip) }
        }
    }

    /// Where line `number` starts, counted from 1. A number past the end is the last line: the
    /// last one that holds something when the text ends with a line break. Below 1 is the first.
    package static func start(ofLine number: Int, in text: NSString) -> Int {
        var position = 0, line = 1
        while line < number {
            let next = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
            if next >= text.length { break }
            position = next
            line += 1
        }
        return position
    }
}

extension PlainEditorView {
    /// Shows the go-to list of the text's sections, as Plain does on ⇧⌘O. Picking one puts it at
    /// the top of the view with the caret on it. Nothing in YAML, a beep with no heading.
    public func showHeadings() {
        textView.showHeadings(nil)
    }
}

#endif
