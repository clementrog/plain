#if os(macOS)
import AppKit
import QuartzCore

/// Notes for an agent: `<!-- note: … -->` in the text, where the parser reads HTML. The styler
/// finds them (`Walker.findNotes`), hides them like markers, and the layout manager draws a small
/// mark in place of each one's first character. The words a note names, `"these words": …`, are on a
/// soft tint. The pointer over a mark shows the note's text on a card; a click on it opens it to edit
/// or delete (`editNote`). Add Note puts one after the selection, in a table cell too, or on a line of its
/// own above a code block, whose mark is then in the right margin. Next and Previous Note go
/// from one to the next, Delete Note takes the one at the caret out. Each is an ordinary edit.
package enum Notes {
    /// The room a note's mark takes in its line.
    package static let markRoom: CGFloat = 18

    /// A small speech bubble, soft amber, in the middle of its room at the height of a capital.
    static func drawMark(over room: NSRect, lineTop: CGFloat, lit: Bool, opacity: CGFloat? = nil) {
        let width: CGFloat = 13, height: CGFloat = 10
        let center = NSPoint(x: room.minX + markRoom / 2, y: lineTop + Theme.baseline - Theme.mono.capHeight / 2)
        let body = NSRect(x: (center.x - width / 2).rounded(), y: (center.y - height / 2 - 1).rounded(), width: width, height: height)
        let bubble = NSBezierPath(roundedRect: body, xRadius: 3, yRadius: 3)
        // The tail, under the left of the body: y grows downwards in the text view. It turns the same
        // way as the body: the other way, the strip they share is left unpainted.
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: body.minX + 3, y: body.maxY - 0.5))
        tail.line(to: NSPoint(x: body.minX + 7, y: body.maxY - 0.5))
        tail.line(to: NSPoint(x: body.minX + 3, y: body.maxY + 3))
        tail.close()
        bubble.append(tail)
        let ink = lit || opacity != nil ? Theme.noteMarkLit : Theme.noteMark
        (opacity.map { ink.withAlphaComponent($0) } ?? ink).setFill()
        bubble.fill()
        // Two short lines of "text" in the bubble.
        Theme.noteMarkLines.setFill()
        NSRect(x: body.minX + 3, y: body.minY + 3, width: width - 6, height: 1).fill(using: .sourceOver)
        NSRect(x: body.minX + 3, y: body.minY + 6, width: width - 8, height: 1).fill(using: .sourceOver)
    }

    /// The field that takes a note, one at a time.
    @MainActor package static var field: NSPopover?

    @MainActor @discardableResult
    static func closeField() -> Field? {
        guard let popover = field, popover.isShown else { return nil }
        let open = popover.contentViewController as? Field
        // The next note needs the updated text before the closing animation finishes.
        open?.finish()
        popover.performClose(nil)
        return open
    }

    /// A note's text as it goes in the file: on one line, without blanks around it. Nil when
    /// nothing is left, or when it holds `--`, which would end the comment or stop the parser
    /// reading it as one.
    package static func cleaned(_ typed: String) -> String? { NoteEdit.cleaned(typed) }
    package static func comment(_ text: String) -> String { NoteEdit.comment(text) }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func animate(_ duration: TimeInterval, _ changes: (Bool) -> Void, completion: (() -> Void)? = nil) {
        guard duration > 0, !reduceMotion else {
            changes(false)
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
            changes(true)
        } completionHandler: {
            completion?()
        }
    }

    static func paragraph(height: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style
    }

    /// The same wrapping editor serves the popover and the in-place card.
    package final class Field: NSViewController, NSTextViewDelegate, NSPopoverDelegate {
        package let input = NSTextView(usingTextLayoutManager: false)
        package private(set) var trashButton: NSButton?
        private let scroll = NSScrollView()
        private let placeholder = NSTextField(labelWithString: "Note for the agent")
        private let draftUndo = UndoManager()
        private let done: (Field, String) -> Bool
        private let text: String
        private let lines: String?
        private let delete: (() -> Void)?
        private let inMargin: Bool
        fileprivate weak var editor: EditorTextView?
        private weak var popover: NSPopover?
        private weak var dim: NoteDim?
        private var finished = false
        private(set) var returningToEditor = false
        /// The range in the document before this draft was written.
        var editedRange: NSRange?
        var onClose: (() -> Void)?
        var onResize: (() -> Void)?
        /// In a page: the line the field is for.
        private var line: (() -> NSRect)?
        /// The original note after a rewrite, or nil when it can no longer be identified safely.
        var currentNote: (() -> NoteShape?)?

        /// `done` gets the text typed and answers whether Return may close the field.
        init(editor: EditorTextView, text: String = "", lines: String? = nil, inMargin: Bool = false,
             delete: (() -> Void)? = nil, done: @escaping (Field, String) -> Bool) {
            self.editor = editor
            self.done = done
            self.text = text
            self.lines = lines
            self.inMargin = inMargin
            self.delete = delete
            super.init(nibName: nil, bundle: nil)
            if let window = editor.window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                                       name: NSWindow.willCloseNotification, object: window)
            }
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        private final class Content: NSView {
            override var isFlipped: Bool { true }
        }

        /// The opaque popover uses the editor's label ink, including in a vibrant host.
        private static let popoverInk = NSColor(name: nil) { appearance in
            let name = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                                                   .aqua, .darkAqua]) ?? .aqua
            var ink = NSColor.labelColor
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                ink = NSColor.labelColor.usingColorSpace(.sRGB) ?? ink
            }
            return ink
        }

        private var width: CGFloat { inMargin ? NoteMargin.width : 340 }
        private var lineHeight: CGFloat { inMargin ? 18 : 20 }
        private var bottom: CGFloat { inMargin ? 9 : 12 }

        package override func loadView() {
            let left: CGFloat = inMargin ? 10 : 14
            let right: CGFloat = inMargin ? 8 : 12
            let slot: CGFloat = inMargin ? 18 : 20
            let font = NSFont.systemFont(ofSize: inMargin ? 13 : 14)
            let paragraph = Notes.paragraph(height: lineHeight)
            let surface = NoteCard(radius: inMargin ? 8 : 0)
            let body: NSView = inMargin ? surface : Content()
            var y: CGFloat = inMargin ? 8 : 12
            if let lines {
                let label = NSTextField(labelWithString: lines)
                label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                label.textColor = .secondaryLabelColor
                label.sizeToFit()
                label.frame.origin = NSPoint(x: left, y: y)
                body.addSubview(label)
                y += label.frame.height + 4
            }
            if delete != nil {
                let image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete Note") ?? NSImage()
                let button = NSButton(image: image, target: self, action: #selector(trash))
                button.isBordered = false
                button.contentTintColor = .secondaryLabelColor
                button.toolTip = "Delete Note"
                button.frame = NSRect(x: width - right - slot, y: y, width: slot, height: slot)
                body.addSubview(button)
                trashButton = button
            }

            let textWidth = width - left - right - (delete == nil ? 0 : slot + 10)
            input.frame = NSRect(x: 0, y: 0, width: textWidth, height: lineHeight)
            input.isRichText = false
            input.allowsUndo = true
            input.isVerticallyResizable = true
            input.isHorizontallyResizable = false
            input.autoresizingMask = [.width]
            input.drawsBackground = false
            input.textContainerInset = .zero
            input.textContainer?.lineFragmentPadding = 0
            input.textContainer?.widthTracksTextView = true
            input.textContainer?.heightTracksTextView = false
            input.defaultParagraphStyle = paragraph
            let ink = inMargin ? NSColor.labelColor : Self.popoverInk
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
            input.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
            input.typingAttributes = attributes
            input.setAccessibilityLabel(placeholder.stringValue)
            input.delegate = self

            placeholder.font = font
            placeholder.textColor = .placeholderTextColor
            placeholder.setAccessibilityElement(false)
            placeholder.sizeToFit()
            placeholder.frame.origin = NSPoint(x: 0, y: (lineHeight - placeholder.frame.height) / 2)
            input.addSubview(placeholder)

            scroll.frame = NSRect(x: left, y: y, width: textWidth, height: lineHeight)
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            scroll.documentView = input
            body.addSubview(scroll)
            if !inMargin {
                // Paint the window, including the arrow. Keep the controls inside the box.
                body.translatesAutoresizingMaskIntoConstraints = false
                surface.addSubview(body)
                let area = surface.safeAreaLayoutGuide
                NSLayoutConstraint.activate([
                    body.leadingAnchor.constraint(equalTo: area.leadingAnchor),
                    body.trailingAnchor.constraint(equalTo: area.trailingAnchor),
                    body.topAnchor.constraint(equalTo: area.topAnchor),
                    body.bottomAnchor.constraint(equalTo: area.bottomAnchor),
                ])
            }
            view = surface
            resizeEditor()
            view.frame.size = editorSize
        }

        var editorSize: NSSize {
            _ = view // Load the field before measuring its text.
            return NSSize(width: width, height: scroll.frame.maxY + bottom)
        }

        /// Full-size popovers count the space around the body in their content size.
        var popoverSize: NSSize {
            let body = editorSize
            let insets = view.safeAreaInsets
            return NSSize(width: body.width + insets.left + insets.right,
                          height: body.height + insets.top + insets.bottom)
        }

        private func resizePopover(animated: Bool) {
            guard let popover, popover.isShown else { return }
            let size = popoverSize
            guard size != popover.contentSize else { return }
            let animates = popover.animates
            popover.animates = animated && animates
            popover.contentSize = size
            popover.animates = animates
        }

        func focus() {
            view.window?.makeFirstResponder(input)
            let end = NSRange(location: (input.string as NSString).length, length: 0)
            input.setSelectedRange(end)
            input.scrollRangeToVisible(end)
        }

        func show(relativeTo anchor: NSRect, of editor: EditorTextView, mark: Int? = nil) {
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = !Notes.reduceMotion
            popover.hasFullSizeContent = true
            popover.delegate = self
            popover.contentViewController = self
            popover.contentSize = editorSize
            self.popover = popover
            Notes.field = popover
            if let page = editor.enclosingScrollView as? PlainEditorView, !editor.noteMarks.hasMargin {
                let dim = NoteDim(editor: page, popover: popover, mark: mark)
                page.addSubview(dim, positioned: .above, relativeTo: nil)
                self.dim = dim
                dim.place()
                dim.fadeIn()
            }
            popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxY)
            if popover.isShown {
                resizePopover(animated: false)
                focus()
            } else {
                dim?.fadeOut()
            }
        }

        /// In a terminal pane, which has no popover: in the page itself, as in the margin.
        func showInPage(of editor: EditorTextView, for line: @escaping () -> NSRect) {
            editor.pageField = self
            self.line = line
            onClose = { [weak editor] in editor?.closePageField() }
            onResize = { [weak self] in self?.placeInPage() }
            placeInPage()
            focus()
        }

        package func placeInPage() {
            guard let line else { return }
            editor?.putInPage(view, size: editorSize, under: line(), shrinks: false)
        }

        package func popoverDidShow(_ notification: Notification) {
            // AppKit may finish installing the safe area during the opening animation.
            resizePopover(animated: false)
        }

        package func popoverWillClose(_ notification: Notification) {
            finish()
            dim?.fadeOut()
        }

        package func popoverDidClose(_ notification: Notification) {
            if Notes.field === popover { Notes.field = nil }
        }

        // Draft text has its own undo history, even in a margin editor in the document window.
        package func undoManager(for view: NSTextView) -> UndoManager? { draftUndo }

        private func resizeEditor() {
            placeholder.isHidden = !input.string.isEmpty
            guard let layout = input.layoutManager, let container = input.textContainer else { return }
            layout.ensureLayout(for: container)
            let textHeight = max(lineHeight, layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            scroll.frame.size.height = ceil(min(textHeight, 10 * lineHeight))
        }

        package func textDidChange(_ notification: Notification) {
            let previousHeight = scroll.frame.height
            resizeEditor()
            guard scroll.frame.height != previousHeight else { return }
            resizePopover(animated: true)
            onResize?()
            input.scrollRangeToVisible(input.selectedRange())
        }

        private func close() {
            popover?.performClose(nil)
            onClose?()
        }

        @objc private func windowWillClose(_ notification: Notification) { finished = true }

        @discardableResult
        package func finish(keepOpenOnFailure: Bool = false) -> Bool {
            guard !finished, input.window != nil, let editor, editor.window != nil, editor.isEditable else { return true }
            finished = true
            if !done(self, input.string), keepOpenOnFailure {
                finished = false
                return false
            }
            return true
        }

        @objc private func trash() {
            finished = true
            close()
            delete?()
        }

        package func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                returningToEditor = true
                defer { returningToEditor = false }
                if finish(keepOpenOnFailure: true) { close() } else { NSSound.beep() }
            case #selector(NSResponder.cancelOperation(_:)):
                finished = true
                close()
            default:
                return false
            }
            return true
        }
    }
}

// MARK: The marks under the pointer

/// Which note's mark the pointer is over, and the card that shows its text.
package final class NoteMarks {
    private(set) weak var view: EditorTextView?
    /// Where the note under the pointer starts.
    package private(set) var hovered: Int?
    private var card: NSView?
    /// Shown by a click: it stays when the pointer leaves, until a click elsewhere or a key.
    private var pinned = false
    /// Where the note whose card is shown starts.
    private var cardNote: Int?

    init(view: EditorTextView) { self.view = view }

    package var isShowingCard: Bool { card != nil }

    /// The notes whose mark is drawn on screen, with where each mark is, in the view's coordinates.
    package func visibleMarks() -> [(note: NoteShape, mark: NSRect, line: NSRect)] {
        guard let view, let content = view.content, !content.notes.isEmpty, let layout = view.layoutManager,
              let container = view.textContainer, let storage = view.textStorage else { return [] }
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var found: [(NoteShape, NSRect, NSRect)] = []
        for note in content.notes {
            let start = note.range.location
            if start > NSMaxRange(characters) { break }
            // A note on a block: while any line it marks is on screen, its mark beside the first
            // of them, which may be above, so the lines on screen keep their underline.
            guard note.marked.map({ NSMaxRange($0) >= characters.location }) ?? (start >= characters.location),
                  NSMaxRange(note.range) <= storage.length else { continue }
            let style = Style.of(storage.attribute(.plainStyle, at: start, effectiveRange: nil))
            guard style.contains(.noteStart), !view.typesetting.shows(start, style) else { continue }
            if let placement = placement(of: note, in: view, layout: layout, container: container) {
                found.append((note, placement.mark, placement.line))
            }
        }
        return found
    }

    private func placement(of note: NoteShape, in view: EditorTextView, layout: NSLayoutManager,
                           container: NSTextContainer) -> (mark: NSRect, line: NSRect)? {
        let placed: (mark: NSRect, line: NSRect)
        if note.block != nil {
            guard let block = blockMark(of: note, layout: layout, container: container) else { return nil }
            placed = block
        } else {
            let glyph = layout.glyphIndexForCharacter(at: note.range.location)
            let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
            placed = (NSRect(x: x, y: line.minY, width: Notes.markRoom, height: Theme.lineHeight), line)
        }
        let origin = view.textContainerOrigin
        return (placed.mark.offsetBy(dx: origin.x, dy: origin.y), placed.line.offsetBy(dx: origin.x, dy: origin.y))
    }

    /// Notes above the viewport take part in collision layout, even when their comments are showing.
    func marginAnchors(includingPageEnd: Bool) -> [(note: NoteShape, y: CGFloat, mark: NSRect?)] {
        guard let view, let content = view.content, !content.notes.isEmpty, let layout = view.layoutManager,
              let container = view.textContainer else { return [] }
        let storage = content.storage
        let end: Int
        if includingPageEnd {
            // The margin has extended the page below the last glyph. Keep the anchors even
            // when the visible area contains only the lower notes and blank paper.
            end = storage.length
        } else {
            let origin = view.textContainerOrigin
            let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
            end = NSMaxRange(layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        return content.notes.prefix { $0.range.location <= end }.compactMap { note in
            let start = note.range.location
            guard NSMaxRange(note.range) <= storage.length, (note.marked?.location ?? start) <= end,
                  let placed = placement(of: note, in: view, layout: layout, container: container) else { return nil }
            let style = Style.of(storage.attribute(.plainStyle, at: start, effectiveRange: nil))
            let mark = style.contains(.noteStart) && !view.typesetting.shows(start, style) ? placed.mark : nil
            return (note, placed.line.minY, mark)
        }.sorted { ($0.y, $0.note.range.location) < ($1.y, $1.note.range.location) }
    }

    package lazy var margin = NoteMargin(marks: self)
    package var hasMargin: Bool { (view?.textContainer as? ColumnContainer)?.notesLeft != nil && view?.content?.isYAML == false }

    func drawTextMark(_ start: Int, over room: NSRect, lineTop: CGFloat) {
        if hasMargin {
            guard !margin.drawsMark(start, at: lineTop) else { return }
            Notes.drawMark(over: room, lineTop: lineTop, lit: true, opacity: margin.isActive(start) ? 1 : 0.55)
        } else {
            Notes.drawMark(over: room, lineTop: lineTop, lit: hovered == start || cardNote == start)
        }
    }

    /// The mark of a note on a block, in the container's coordinates: in the right margin, just
    /// right of the column (or of a wider table), level with the first line the note marks. In a
    /// window too narrow for a margin, at the right edge.
    private func blockMark(of note: NoteShape, layout: NSLayoutManager, container: NSTextContainer) -> (mark: NSRect, line: NSRect)? {
        guard let marked = note.marked, marked.location < (layout.textStorage?.length ?? 0) else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: marked.location)
        let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let column = (container as? ColumnContainer).map { $0.columnLeft + Theme.columnWidth + 2 * container.lineFragmentPadding }
            ?? container.size.width
        let right = ((container as? ColumnContainer)?.notesLeft ?? container.size.width)
        let x = min(max(column, line.maxX) + 6, right - Notes.markRoom)
        return (NSRect(x: x, y: line.minY, width: Notes.markRoom, height: Theme.lineHeight), line)
    }

    /// Whether a note's mark is lit: the pointer is over it, or its card is open.
    private func isLit(_ note: NoteShape) -> Bool {
        let start = note.range.location
        return hasMargin ? margin.isActive(start) : hovered == start || cardNote == start
    }

    /// The marks of the notes on blocks, and the thin amber line under the text each one marks: always
    /// for named lines, for a whole block only while its mark is lit.
    func drawBlockNotes(in dirtyRect: NSRect) {
        guard let view, let content = view.content, content.notes.contains(where: { $0.block != nil }) else { return }
        let marks = visibleMarks().filter { $0.note.block != nil }
        guard !marks.isEmpty else { return }
        // The text view clips its drawing to the text; the marks are right of it.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.resetClip()
        NSBezierPath(rect: dirtyRect.intersection(view.bounds)).setClip()
        for (note, mark, _) in marks {
            if !note.isOnWholeBlock || isLit(note) { underline(note) }
            drawTextMark(note.range.location, over: mark, lineTop: mark.minY)
        }
    }

    /// Under the text of each line a note marks, from its first character to its last: each cell of
    /// a table row, but not a fence line or the `---` row of a table.
    private func underline(_ note: NoteShape) {
        guard let view, let marked = note.marked, let layout = view.layoutManager, let storage = view.textStorage,
              NSMaxRange(marked) <= storage.length else { return }
        let text = storage.string as NSString
        let origin = view.textContainerOrigin
        let isTable = note.onTable
        Theme.noteLine.setFill()
        func draw(_ piece: NSRange) {
            var start = piece.location, end = NSMaxRange(piece)
            func skipped(_ index: Int) -> Bool {
                let unit = text.character(at: index)
                if unit == 32 || unit == 9 || unit == 124 { return true } // blanks, a pipe
                let style = Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil))
                return style.contains(.quoteMark) || (style.isHidden && !view.typesetting.shows(index, style))
            }
            while start < end, skipped(start) { start += 1 }
            while end > start, skipped(end - 1) { end -= 1 }
            guard end > start else { return }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(start..<end), actualCharacterRange: nil)
            guard glyphs.length > 0, let container = view.textContainer else { return }
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, range, _ in
                let part = NSIntersectionRange(range, glyphs)
                guard part.length > 0 else { return }
                let box = layout.boundingRect(forGlyphRange: part, in: container)
                let y = min(used.minY + Theme.baseline + 3, used.maxY - 1.5)
                NSRect(x: box.minX + origin.x, y: (y + origin.y).rounded(), width: box.width, height: 1.5).fill(using: .sourceOver)
            }
        }
        var location = marked.location
        while location < NSMaxRange(marked) {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            defer { location = max(end, location + 1) }
            let line = NSRange(start..<contentsEnd)
            let style = Style.of(storage.attribute(.plainStyle, at: start, effectiveRange: nil))
            let body = text.substring(with: line)
            if style.contains(.fence) || (isTable && body.allSatisfy { " \t|:->".contains($0) }) { continue }
            guard isTable else {
                draw(line)
                continue
            }
            // Each cell: between the pipes that are not escaped.
            var cell = start
            for index in start..<contentsEnd where text.character(at: index) == 124 && (index == start || text.character(at: index - 1) != 92) {
                draw(NSRange(cell..<index))
                cell = index + 1
            }
            draw(NSRange(cell..<contentsEnd))
        }
    }

    /// The pointer moved, or left the view (nil). True when it is over a mark: its note shows.
    func hover(at point: NSPoint?) -> Bool {
        if hasMargin {
            let note = point.flatMap { point in
                margin.note(at: point) ?? visibleMarks().first { $0.mark.contains(point) }?.note
            }
            hovered = note?.range.location
            margin.hover(hovered)
            return hovered != nil
        }
        let hit = point.flatMap { point in visibleMarks().first { $0.mark.contains(point) } }
        guard let hit else {
            if hovered != nil {
                redraw(hovered)
                hovered = nil
                if !pinned { hideCard() }
            }
            return false
        }
        if hit.note.range.location != hovered {
            redraw(hovered)
            hovered = hit.note.range.location
            redraw(hovered)
            pinned = false
            showCard(for: hit.note, mark: hit.mark, line: hit.line)
        }
        return true
    }

    /// A click. True when it was on a mark: its note opens in the field, to edit. In a view that
    /// cannot be edited, its card shows, and stays.
    func click(at point: NSPoint) -> Bool {
        if hasMargin, let view, let note = margin.note(at: point) {
            if view.isEditable { view.editNote(note, at: .zero) }
            return true
        }
        guard let view, let hit = visibleMarks().first(where: { $0.mark.contains(point) }) else {
            dismiss()
            return false
        }
        guard view.isEditable else {
            if hasMargin { return true }
            showCard(for: hit.note, mark: hit.mark, line: hit.line)
            pinned = true
            return true
        }
        dismiss()
        view.editNote(hit.note, at: hit.mark)
        return true
    }

    /// A key, a click elsewhere, an edit: the card goes.
    func resetHover() {
        let old = hovered
        hovered = nil
        redraw(old)
    }

    func dismiss() {
        guard card != nil else { return }
        pinned = false
        hideCard()
    }

    func redraw(_ start: Int?) {
        guard let start, let view, let layout = view.layoutManager, let storage = view.textStorage, start < storage.length else { return }
        // A note on a block: its mark in the margin, and the line under its block.
        if view.content?.notes.contains(where: { $0.range.location == start && $0.block != nil }) == true {
            return view.setNeedsDisplay(view.visibleRect)
        }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: 1), actualCharacterRange: nil)
        guard let container = view.textContainer else { return }
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        view.setNeedsDisplay(rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y).insetBy(dx: -4, dy: -4))
    }

    private func hideCard() {
        card?.removeFromSuperview()
        card = nil
        let shown = cardNote
        cardNote = nil
        redraw(shown)
    }

    /// Above the mark, or under its line when there is no room above.
    package func showCard(for note: NoteShape, mark: NSRect, line: NSRect) {
        guard let view else { return }
        hideCard()
        cardNote = note.range.location
        redraw(cardNote)
        let content = NoteText(note.said.isEmpty ? "An empty note" : note.said, width: 276)
        let box = NoteCard(radius: 10)
        var top: CGFloat = 10
        var width = content.textWidth
        if let lines = note.lines {
            let label = NSTextField(labelWithString: lines.count == 1 ? "Line \(lines.lowerBound)" : "Lines \(lines.lowerBound)–\(lines.upperBound)")
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.sizeToFit()
            label.frame.origin = NSPoint(x: 12, y: top)
            box.addSubview(label)
            top += label.frame.height + 2
            width = max(width, label.frame.width)
        }
        content.frame = NSRect(x: 12, y: top, width: width, height: content.fullHeight)
        box.addSubview(content)
        let size = NSSize(width: width + 24, height: top + content.fullHeight + 11)
        let visible = view.visibleRect
        let x = min(max(mark.midX - 16, visible.minX + 4), visible.maxX - size.width - 4)
        var y = line.minY - size.height - 4
        if y < visible.minY { y = line.maxY + 4 }
        box.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        view.addSubview(box)
        card = box
    }

    /// For the checks and `--render --note N`: shows the card of the nth note drawn, from the top.
    package func showCard(note number: Int) -> Bool {
        guard let hit = visibleMarks().dropFirst(number).first else { return false }
        hovered = hit.note.range.location
        showCard(for: hit.note, mark: hit.mark, line: hit.line)
        pinned = true
        return true
    }
}

/// The solid surface shared by the note cards and popover.
final class NoteCard: NSView {
    private let radius: CGFloat
    override var isFlipped: Bool { true }

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        if radius > 0 {
            layer?.cornerRadius = radius
            layer?.borderWidth = 0.5
            layer?.shadowColor = NSColor.black.cgColor
            clipsToBounds = false
        }
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer.backgroundColor = (dark ? NSColor(srgbRed: 44/255, green: 44/255, blue: 46/255, alpha: 1) : .white).cgColor
        guard radius > 0 else { return }
        layer.borderColor = (dark ? NSColor.white : .black).withAlphaComponent(0.14).cgColor
        layer.shadowOffset = CGSize(width: 0, height: dark ? 12 : 8)
        layer.shadowRadius = dark ? 16 : 11
        layer.shadowOpacity = dark ? 0.45 : 0.10
    }
}

/// A viewport-sized scrim above the clip view, below the popover's own window.
package final class NoteDim: NSView {
    private weak var editor: PlainEditorView?
    private weak var popover: NSPopover?
    private let mark: Int?
    private var closing = false
    override package var isFlipped: Bool { true }

    init(editor: PlainEditorView, popover: NSPopover, mark: Int?) {
        self.editor = editor
        self.popover = popover
        self.mark = mark
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func place() {
        guard let editor else { return }
        frame = editor.contentView.frame
        needsDisplay = true
    }

    func fadeIn() {
        Notes.animate(0.15) { ($0 ? animator() : self).alphaValue = 1 }
    }

    func fadeOut() {
        guard !closing else { return }
        closing = true
        Notes.animate(0.12) { ($0 ? animator() : self).alphaValue = 0 } completion: { [weak self] in
            self?.removeFromSuperview()
        }
    }

    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override package func mouseDown(with event: NSEvent) { popover?.performClose(nil) }

    override package func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor.black.withAlphaComponent(dark ? 0.18 : 0.06).setFill()
        dirtyRect.fill()
        guard let mark, let view = editor?.textView,
              let hit = view.noteMarks.visibleMarks().first(where: { $0.note.range.location == mark }) else { return }
        let room = convert(hit.mark, from: view)
        Notes.drawMark(over: room, lineTop: room.minY, lit: true, opacity: 1)
    }
}

extension Theme {
    /// Quiet until pointed at: a soft amber, as a sticky note.
    static let noteMark = NSColor(name: "plainNoteMark") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.98, green: 0.76, blue: 0.28, alpha: 0.55)
            : NSColor(srgbRed: 0.96, green: 0.68, blue: 0.10, alpha: 0.50)
    }
    static let noteMarkLit = NSColor(name: "plainNoteMarkLit") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1.00, green: 0.78, blue: 0.30, alpha: 0.95)
            : NSColor(srgbRed: 0.96, green: 0.64, blue: 0.05, alpha: 0.90)
    }
    /// Behind the words a note is about.
    static let noteTint = NSColor(name: "plainNoteTint") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.98, green: 0.76, blue: 0.28, alpha: 0.17)
            : NSColor(srgbRed: 0.98, green: 0.74, blue: 0.16, alpha: 0.20)
    }
    /// The thin line under the text a note on a block marks.
    static let noteLine = NSColor(name: "plainNoteLine") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.94, green: 0.71, blue: 0.33, alpha: 0.85)
            : NSColor(srgbRed: 0.89, green: 0.64, blue: 0.23, alpha: 0.90)
    }
    static let noteMarkLines = NSColor(name: "plainNoteMarkLines") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0.10, alpha: 0.55)
            : NSColor(white: 1.0, alpha: 0.85)
    }
}

// MARK: The commands

extension EditorTextView {
    /// `keepingRefused`: a draft that cannot go in the text (it holds `--`) stays open, to be put right.
    package func closeNoteEditor(keepingRefused: Bool = false) {
        let box = (Notes.field?.contentViewController as? Notes.Field).flatMap { $0.editor === self ? $0 : nil }
        if keepingRefused, let open = noteMarks.margin.field ?? box, !open.finish(keepOpenOnFailure: true) { return }
        closePageField()
        noteMarks.margin.closeEditor()
        if box != nil { Notes.closeField() }
    }

    /// The field of a page goes, its note in the text unless Escape was pressed. The keys go back to the text.
    @discardableResult
    func closePageField() -> Notes.Field? {
        guard let field = pageField else { return nil }
        pageField = nil
        field.finish()
        if window?.firstResponder === field.input { window?.makeFirstResponder(self) }
        field.view.removeFromSuperview()
        return field
    }

    /// Notes > Add Note…: a field at the end of the selection, or at the caret. Closing puts
    /// `<!-- note: what was typed -->` there, one undo step; Escape changes nothing. In a fenced code
    /// block, or on whole blocks, the note goes on a line of its own above the block; the field still
    /// opens at the selection, and the window stays where it is.
    /// Beeps where a note would only be text: in YAML, indented code, front matter.
    @objc package func addNote(_ sender: Any?) {
        closePageField()
        noteMarks.margin.closeEditor()
        Notes.closeField()
        guard let place = noteSpot(), window != nil else { return NSSound.beep() }
        show(NoteEdit.end(of: selectedRange(), in: string as NSString))
        let generation = content?.generation
        let field = Notes.Field(editor: self, inMargin: inPage) { [weak self] field, typed in
            guard let self, let text = Notes.cleaned(typed) else { return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            // The text changed while the field was open (a reload): the spot is found again.
            guard let place = self.content?.generation == generation ? place : self.noteSpot() else { return false }
            field.editedRange = NSRange(location: place.spot, length: 0)
            self.insertNote(text, at: place, focusEditor: field.returningToEditor)
            return true
        }
        if inPage { return field.showInPage(of: self) { [weak self] in self?.noteAnchor() ?? .zero } }
        field.show(relativeTo: noteAnchor(), of: self)
    }

    /// Where the field opens: the end of the selection, or the caret.
    package func noteAnchor() -> NSRect { rect(at: NoteEdit.end(of: selectedRange(), in: string as NSString)) }

    /// Scrolls to a place only when it is out of view.
    private func show(_ index: Int) {
        let rect = rect(at: index)
        if rect.minY < visibleRect.minY || rect.maxY > visibleRect.maxY {
            scrollRangeToVisible(NSRange(location: index, length: 0))
        }
    }

    /// Where Add Note puts a note: after the selection, or at the caret. Nil where it cannot go.
    ///
    /// A selection that ends with a line break: at the end of its last line. Inside a note: after it.
    /// At the start of a line's text, after only an indent, `>`, a list marker or a task box, the
    /// note goes at the end of that line: a comment there would make the line raw HTML.
    /// In a table cell: in that cell (`cellSpot`). In a fenced code block, or on a selection of whole
    /// blocks over several lines: on a line of its own above the block (`blockNotePlace`).
    package func noteSpot() -> NotePlace? {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML,
              let styled = content.styledTables() else { return nil }
        return NoteEdit.place(selection: selectedRange(), text: string as NSString, notes: content.notes,
            codeBlocks: content.codeBlocks, tables: styled.tables, styles: styled.styles, body: styled.body)
    }

    /// Where a character is drawn, as a thin rect, in the view's coordinates. Before a pipe, the end
    /// of the character before it: in a wrapped row the pipe is drawn at the top of the next column.
    private func rect(at index: Int) -> NSRect {
        guard let editor = enclosingScrollView as? PlainEditorView, let storage = textStorage else { return .zero }
        let text = storage.string as NSString
        guard index > 0, index < text.length, text.character(at: index) == 124, let layoutManager, let textContainer else {
            return editor.caretRect(at: index)
        }
        var rect = editor.caretRect(at: index - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: index - 1)
        rect.origin.x = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).maxX + textContainerOrigin.x
        return rect
    }

    /// Puts the note in the text the way typing does: one undo step, "Add Note". The caret goes
    /// after it; after a note on a block, the selection stays on what it was on.
    package func insertNote(_ text: String, at place: NotePlace, focusEditor: Bool = true) {
        guard let storage = textStorage, place.spot <= storage.length else { return }
        let change = NoteEdit.insertion(text, at: place, source: storage.string as NSString, selection: selectedRange())
        if focusEditor { window?.makeFirstResponder(self) }
        content?.noteAdded = place.inCell
        replace(change.range, with: change.text, named: "Add Note")
        arm(caret: change.selection.location)
        setSelectedRange(change.selection)
        show(NoteEdit.end(of: change.selection, in: string as NSString))
    }

    private func replace(_ range: NSRange, with text: String, named name: String) {
        guard isEditable, let storage = textStorage else { return }
        breakUndoCoalescing()
        // Save, Close and Quit can check for edits in this same event. Own the group from the
        // start so closing it updates the edit count now and leaves AppKit's event grouping alone.
        let group = undoManager.flatMap {
            allowsUndo && $0.isUndoRegistrationEnabled && $0.groupsByEvent && $0.groupingLevel == 0 ? $0 : nil
        }
        group?.groupsByEvent = false
        group?.beginUndoGrouping()
        defer {
            group?.endUndoGrouping()
            group?.groupsByEvent = true
        }
        guard shouldChangeText(in: range, replacementString: text) else { return }
        storage.replaceCharacters(in: range, with: text)
        didChangeText()
        undoManager?.setActionName(name)
        breakUndoCoalescing()
        if storage.length <= TextContent.immediateLimit { content?.restyleNow() }
    }

    /// The note the caret or the selection is in, its ends included, as styled last.
    package func noteAtCaret(restyle: Bool = true) -> NoteShape? {
        guard let content, !content.isYAML else { return nil }
        let notes = restyle ? content.styledNotes() : content.notes
        let selection = selectedRange()
        return notes.first { $0.range.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0.range) }
    }

    /// Notes > Delete Note: the note at the caret goes, and its line with it when nothing else is on it.
    @objc package func deleteNote(_ sender: Any?) {
        guard isEditable, !hasMarkedText(), let note = noteAtCaret() else { return NSSound.beep() }
        let range = remove(note)
        arm(caret: range.location)
        scrollRangeToVisible(selectedRange())
    }

    /// Takes a note out, and its line with it when nothing else is on it: one undo step, "Delete
    /// Note". Answers what was taken out.
    @discardableResult
    private func remove(_ note: NoteShape) -> NSRange {
        let range = NoteEdit.removal(note, text: string as NSString)
        replace(range, with: "", named: "Delete Note")
        return range
    }

    /// A click on a note: the field at its mark, holding its words, the caret at their end. Closing
    /// writes the edit into the same comment, one undo step, "Edit Note", keeping the lines it names;
    /// nothing typed leaves it as it was. Escape changes nothing. The trash icon
    /// takes it out as Delete Note does. The selection stays where it was.
    package func editNote(_ clicked: NoteShape, at anchor: NSRect) {
        guard isEditable, window != nil, let content else { return NSSound.beep() }
        let before = content.generation
        let length = content.storage.length
        let marginField = noteMarks.margin.field
        noteMarks.margin.closeEditor()
        let box = Notes.closeField() ?? closePageField()
        let inMargin = noteMarks.hasMargin
        let note: NoteShape
        var anchor = anchor
        if content.generation == before {
            note = clicked
        } else {
            // The previous draft can move this note. Use the actual edit range so two notes with
            // the same words still open the one that was clicked.
            let edit = marginField?.editedRange ?? box?.editedRange
            var start = clicked.range.location
            if let edit, NSMaxRange(edit) <= start { start += content.storage.length - length }
            guard let moved = content.styledNotes().first(where: {
                $0.range.location == start && ($0.text == clicked.text || edit == clicked.range)
            }) else { return }
            note = moved
            if !inMargin {
                anchor = noteMarks.visibleMarks().first { $0.note.range == note.range }?.mark ?? rect(at: start)
            }
        }
        noteMarks.dismiss()
        let generation = content.generation
        let source = content.snapshot()
        var resolvedGeneration = generation
        var resolved: NoteShape? = note
        // Never redirect a draft to a nearby note with the same words. Keep the field open if
        // the original note was changed, removed, or cannot be distinguished from its twin.
        let current: () -> NoteShape? = { [weak self] in
            guard let self, let content = self.content else { return nil }
            if content.generation != resolvedGeneration {
                resolvedGeneration = content.generation
                let range = NoteEdit.reloadedRange(note.range, before: source, after: content.snapshot())
                resolved = range.flatMap { range in content.styledNotes().first { $0.range == range && $0.text == note.text } }
            }
            return resolved
        }
        // The lines it names stay; the field holds only its words.
        let lines = note.lines.map { $0.count == 1 ? "Line \($0.lowerBound)" : "Lines \($0.lowerBound)–\($0.upperBound)" }
        let field = Notes.Field(editor: self, text: note.said, lines: lines, inMargin: inMargin || inPage, delete: { [weak self] in
            guard let self, self.window != nil, let target = current() else { return NSSound.beep() }
            self.window?.makeFirstResponder(self)
            let selection = self.selectedRange()
            let range = self.remove(target)
            self.keep(selection, around: range, becoming: 0)
        }) { [weak self] field, typed in
            guard let self else { return true }
            // Nothing typed: the note as it was. `--` also keeps the field open on Return.
            guard let text = Notes.cleaned(typed) else { return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard text != note.said else { return true }
            guard let target = current() else {
                NSSound.beep()
                return false
            }
            var original = note
            original.range = target.range
            guard let change = NoteEdit.replacement(original, typed: text, selection: self.selectedRange()) else { return true }
            if field.returningToEditor { self.window?.makeFirstResponder(self) }
            field.editedRange = target.range
            self.replace(change.range, with: change.text, named: "Edit Note")
            self.setSelectedRange(change.selection)
            return true
        }
        field.currentNote = current
        if inPage {
            field.showInPage(of: self) { [weak self] in self?.rect(at: (current() ?? note).range.location) ?? .zero }
        } else if inMargin {
            guard content.styledGeneration == generation else { return }
            noteMarks.margin.edit(note, with: field)
        } else {
            field.show(relativeTo: anchor, of: self, mark: note.range.location)
        }
    }

    /// The selection as it was before `range` became `length` characters: moved with the text after
    /// it, and after the new text when it was inside.
    private func keep(_ selection: NSRange, around range: NSRange, becoming length: Int) {
        setSelectedRange(NoteEdit.keeping(selection, around: range, becoming: length))
    }

    /// The note whose comment is drawn as text under a point, its source shown with the caret next
    /// to it, and where the character clicked is drawn. Nil anywhere else.
    func revealedNote(at point: NSPoint) -> (note: NoteShape, rect: NSRect)? {
        guard isEditable, let content, !content.notes.isEmpty, let layoutManager, let textContainer,
              let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let inContainer = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        guard character < storage.length,
              Style.of(storage.attribute(.plainStyle, at: character, effectiveRange: nil)).contains(.note),
              let note = content.styledNotes().first(where: { NSLocationInRange(character, $0.range) }) else { return nil }
        let style = Style.of(storage.attribute(.plainStyle, at: note.range.location, effectiveRange: nil))
        guard style.contains(.noteStart), typesetting.shows(note.range.location, style) else { return nil }
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard box.contains(inContainer) else { return nil }
        return (note, box.offsetBy(dx: origin.x, dy: origin.y))
    }

    /// Notes > Next Note: the caret to the start of the next note, round to the first after the last.
    @objc package func nextNote(_ sender: Any?) { goToNote(forward: true) }

    /// Notes > Previous Note: the caret to the start of the note before, round to the last before the first.
    @objc package func previousNote(_ sender: Any?) { goToNote(forward: false) }

    private func goToNote(forward: Bool) {
        guard let content, !content.isYAML else { return NSSound.beep() }
        let notes = content.styledNotes()
        guard !notes.isEmpty else { return NSSound.beep() }
        let caret = selectedRange().location
        let starts = notes.map(\.range.location)
        let target = forward ? (starts.first { $0 > caret } ?? starts[0]) : (starts.last { $0 < caret } ?? starts[starts.count - 1])
        arm(caret: target)
        scrollRangeToVisible(NSRange(location: target, length: 0))
    }

    /// Whether a Notes item applies here. Nil for any other item.
    func validateNoteItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(addNote(_:)): return isEditable && content?.isYAML != true
        case #selector(nextNote(_:)), #selector(previousNote(_:)): return content?.isYAML != true
        case #selector(deleteNote(_:)): return isEditable && noteAtCaret(restyle: false) != nil
        default: return nil
        }
    }
}

// MARK: What a host app sets and reads

extension PlainEditorView {
    /// The Notes menu, ready for a host app's menu bar: Add Note… ⌥⌘M, Next Note ⌥⌘N, Previous
    /// Note ⇧⌥⌘N, Delete Note. Its items have no target: they go to the PlainKit view that has the
    /// keyboard, as the responder actions `addNote:`, `nextNote:`, `previousNote:`, `deleteNote:`.
    public static func notesMenu() -> NSMenu {
        let menu = NSMenu(title: "Notes")
        let items: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Add Note…", #selector(EditorTextView.addNote(_:)), "m", [.command, .option]),
            ("Next Note", #selector(EditorTextView.nextNote(_:)), "n", [.command, .option]),
            ("Previous Note", #selector(EditorTextView.previousNote(_:)), "n", [.command, .option, .shift]),
            ("Delete Note", #selector(EditorTextView.deleteNote(_:)), "", []),
        ]
        for (index, (title, action, key, modifiers)) in items.enumerated() {
            if index == 1 || index == 3 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
        }
        return menu
    }

    /// The field for a note at the end of the selection, as Notes > Add Note… does. Beeps in YAML and code.
    public func addNote() { textView.addNote(nil) }
    /// The caret to the next note, round to the first after the last. Beeps with none.
    public func nextNote() { textView.nextNote(nil) }
    /// The caret to the note before, round to the last before the first. Beeps with none.
    public func previousNote() { textView.previousNote(nil) }
    /// Takes out the note at the caret, one undo step. Beeps when the caret is in none.
    public func deleteNote() { textView.deleteNote(nil) }

    /// The text of each note, in order: `<!-- note: … -->` where the text reads HTML.
    public var notes: [String] { content.styledNotes().map(\.text) }
}

#endif
