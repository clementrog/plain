import AppKit

/// Notes for an agent: `<!-- note: … -->` in the text, where the parser reads HTML. The styler
/// finds them (`Walker.findNotes`), hides them like markers, and the layout manager draws a small
/// mark in place of each one's first character. The pointer over a mark, or a click on it, shows
/// the note's text on a card. Add Note puts one after the selection, or on a line of its own above
/// a code block or a table, whose mark is then in the right margin. Next and Previous Note go
/// from one to the next, Delete Note takes the one at the caret out. Each is an ordinary edit.
package enum Notes {
    /// The room a note's mark takes in its line, off the revealed line.
    package static let markRoom: CGFloat = 18

    /// A small speech bubble, soft amber, in the middle of its room at the height of a capital.
    static func drawMark(over room: NSRect, lineTop: CGFloat, lit: Bool) {
        let width: CGFloat = 13, height: CGFloat = 10
        let center = NSPoint(x: room.minX + markRoom / 2, y: lineTop + Theme.baseline - Theme.mono.capHeight / 2)
        let body = NSRect(x: (center.x - width / 2).rounded(), y: (center.y - height / 2 - 1).rounded(), width: width, height: height)
        let bubble = NSBezierPath(roundedRect: body, xRadius: 3, yRadius: 3)
        // The tail, under the left of the body: y grows downwards in the text view.
        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: body.minX + 3, y: body.maxY - 0.5))
        tail.line(to: NSPoint(x: body.minX + 3, y: body.maxY + 3))
        tail.line(to: NSPoint(x: body.minX + 7, y: body.maxY - 0.5))
        tail.close()
        bubble.append(tail)
        (lit ? Theme.noteMarkLit : Theme.noteMark).setFill()
        bubble.fill()
        // Two short lines of "text" in the bubble.
        Theme.noteMarkLines.setFill()
        NSRect(x: body.minX + 3, y: body.minY + 3, width: width - 6, height: 1).fill(using: .sourceOver)
        NSRect(x: body.minX + 3, y: body.minY + 6, width: width - 8, height: 1).fill(using: .sourceOver)
    }

    /// The field that takes a note, one at a time.
    @MainActor package static var field: NSPopover?

    /// A note's text as it goes in the file: on one line, without blanks around it. Nil when
    /// nothing is left, or when it holds `--`, which would end the comment or stop the parser
    /// reading it as one.
    package static func cleaned(_ typed: String) -> String? {
        let text = typed.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains("--") else { return nil }
        return text
    }

    /// The comment a note is written as.
    package static func comment(_ text: String) -> String { "<!-- note: \(text) -->" }

    /// A single-line field. Return adds the note, Escape closes it with nothing changed.
    package final class Field: NSViewController, NSTextFieldDelegate {
        package let input = NSTextField()
        private let done: (String) -> Bool

        /// `done` gets the text typed and answers whether the note went in.
        init(done: @escaping (String) -> Bool) {
            self.done = done
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        package override func loadView() {
            let root = NSView()
            input.placeholderString = "Note for the agent"
            input.font = .systemFont(ofSize: NSFont.systemFontSize)
            input.usesSingleLineMode = true
            input.lineBreakMode = .byTruncatingHead
            input.cell?.isScrollable = true
            input.bezelStyle = .roundedBezel
            input.delegate = self
            input.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(input)
            NSLayoutConstraint.activate([
                input.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
                input.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
                input.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
                input.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
                root.widthAnchor.constraint(equalToConstant: 320),
            ])
            view = root
        }

        package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if done(input.stringValue) { Notes.field?.performClose(nil) } else { NSSound.beep() }
            case #selector(NSResponder.cancelOperation(_:)):
                Notes.field?.performClose(nil)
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
    private weak var view: EditorTextView?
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
            if style.contains(.blockNote) {
                if let mark = blockMark(of: note, layout: layout, container: container) {
                    found.append((note, mark.mark.offsetBy(dx: origin.x, dy: origin.y), mark.line.offsetBy(dx: origin.x, dy: origin.y)))
                }
                continue
            }
            let glyph = layout.glyphIndexForCharacter(at: start)
            let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
            let mark = NSRect(x: x + origin.x, y: line.minY + origin.y, width: Notes.markRoom, height: Theme.lineHeight)
            found.append((note, mark, line.offsetBy(dx: origin.x, dy: origin.y)))
        }
        return found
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
        let x = min(max(column, line.maxX) + 6, container.size.width - Notes.markRoom)
        return (NSRect(x: x, y: line.minY, width: Notes.markRoom, height: Theme.lineHeight), line)
    }

    /// Whether a note's mark is lit: the pointer is over it, or its card is open.
    private func isLit(_ note: NoteShape) -> Bool { hovered == note.range.location || cardNote == note.range.location }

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
            Notes.drawMark(over: mark, lineTop: mark.minY, lit: isLit(note))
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

    /// A click. True when it was on a mark: its note shows, and stays.
    func click(at point: NSPoint) -> Bool {
        guard let hit = visibleMarks().first(where: { $0.mark.contains(point) }) else {
            dismiss()
            return false
        }
        showCard(for: hit.note, mark: hit.mark, line: hit.line)
        pinned = true
        return true
    }

    /// A key, a click elsewhere, an edit: the card goes.
    func dismiss() {
        guard card != nil else { return }
        pinned = false
        hideCard()
    }

    private func redraw(_ start: Int?) {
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
        let said = note.said
        let text = NSTextField(wrappingLabelWithString: said.isEmpty ? "An empty note" : said)
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.textColor = said.isEmpty ? .tertiaryLabelColor : .labelColor
        text.preferredMaxLayoutWidth = 340
        text.isSelectable = false
        var views: [NSView] = [text]
        // The lines it names, above its text.
        if let lines = note.lines {
            let label = NSTextField(labelWithString: lines.count == 1 ? "Line \(lines.lowerBound)" : "Lines \(lines.lowerBound)–\(lines.upperBound)")
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            views.insert(label, at: 0)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 8, right: 10)
        let box = NoteCard()
        stack.frame.size = NSSize(width: ceil(stack.fittingSize.width) + 4, height: ceil(stack.fittingSize.height))
        box.addSubview(stack)
        let size = stack.frame.size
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

/// A note's text, on a card over the text, with a soft amber edge.
private final class NoteCard: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.windowBackgroundColor.setFill()
        card.fill()
        Theme.noteMark.setFill()
        NSRect(x: 0, y: 6, width: 3, height: bounds.height - 12).fill(using: .sourceOver)
        NSColor.separatorColor.setStroke()
        card.lineWidth = 1
        card.stroke()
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

/// Where Add Note puts a note, and how.
package struct NotePlace: Equatable {
    /// Where the comment goes: in the line, or at the start of the block's first line.
    package var spot: Int
    /// A note on a block: on a line of its own, with this indent and `>` before the comment. Nil in the line.
    package var lead: String?
    /// The lines of code it names, `line 2:` or `lines 2-3:`.
    package var lines: ClosedRange<Int>?

    package init(spot: Int, lead: String? = nil, lines: ClosedRange<Int>? = nil) {
        self.spot = spot
        self.lead = lead
        self.lines = lines
    }
}

extension EditorTextView {
    /// Notes > Add Note…: a field at the end of the selection, or at the caret. Return puts
    /// `<!-- note: what was typed -->` there, one undo step; Escape changes nothing. In a fenced code
    /// block or a table, or on whole blocks, the note goes on a line of its own above the block.
    /// Beeps where a note would only be text: in YAML, indented code, front matter.
    @objc package func addNote(_ sender: Any?) {
        if let shown = Notes.field, shown.isShown { shown.performClose(nil) }
        guard let place = noteSpot(), window != nil else { return NSSound.beep() }
        let spot = place.spot
        scrollRangeToVisible(NSRange(location: spot, length: 0))
        let popover = NSPopover()
        popover.behavior = .transient
        let generation = content?.generation
        let field = Notes.Field { [weak self] typed in
            guard let self, let text = Notes.cleaned(typed) else { return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            // The text changed while the field was open (a reload): the spot is found again.
            guard let place = self.content?.generation == generation ? place : self.noteSpot() else { return false }
            self.insertNote(text, at: place)
            return true
        }
        popover.contentViewController = field
        Notes.field = popover
        popover.show(relativeTo: rect(at: spot), of: self, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(field.input)
    }

    /// Where Add Note puts a note: after the selection, or at the caret. Nil where it cannot go.
    ///
    /// A selection that ends with a line break: at the end of its last line. Inside a note: after it.
    /// At the start of a line's text, after only an indent, `>`, a list marker or a task box, the
    /// note goes at the end of that line: a comment there would make the line raw HTML.
    /// In a fenced code block or a table, or on a selection of whole blocks over several lines: on
    /// a line of its own above the block (`blockNotePlace`).
    package func noteSpot() -> NotePlace? {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML,
              let styled = content.styledTables() else { return nil }
        let text = string as NSString
        let selection = selectedRange()
        var spot = min(NSMaxRange(selection), text.length)
        func isBreak(_ index: Int) -> Bool { index >= 0 && index < text.length && (text.character(at: index) == 10 || text.character(at: index) == 13) }
        if selection.length > 0, spot > selection.location, isBreak(spot - 1) {
            spot -= 1
            if spot > selection.location, text.character(at: spot) == 10, isBreak(spot - 1), text.character(at: spot - 1) == 13 { spot -= 1 }
        }
        if let place = blockNotePlace(first: min(selection.location, text.length), end: spot, selected: selection.length > 0,
                                      tables: styled.tables, styles: styled.styles, text: text) {
            return place.spot >= styled.body || styled.body == 0 ? place : nil
        }
        if let inside = content.notes.first(where: { $0.range.location < spot && spot < NSMaxRange($0.range) }) {
            spot = NSMaxRange(inside.range)
        }
        let styles = styled.styles
        guard spot >= styled.body || styled.body == 0 else { return nil }
        // Not in code: a code block's line, or between the backticks of inline code.
        let line = text.lineRange(for: NSRange(location: spot, length: 0))
        let block = Style([.codeBlock]).rawValue | Style.fence.rawValue
        if (line.location..<NSMaxRange(line)).contains(where: { $0 < styles.count && styles[$0] & block != 0 }) { return nil }
        let code = Style.code.rawValue
        if spot > 0, spot < styles.count, styles[spot - 1] & code != 0, styles[spot] & code != 0 { return nil }
        // At the start of a line's text: the end of that line instead.
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: spot, length: 0))
        let before = text.substring(with: NSRange(start..<spot))
        let after = text.substring(with: NSRange(spot..<contentsEnd))
        if !after.trimmingCharacters(in: .whitespaces).isEmpty,
           before.range(of: #"^[ \t]*((>[ \t]?)|([-*+][ \t]+)|([0-9]{1,9}[.)][ \t]+)|(\[[ xX]\][ \t]*))*$"#, options: .regularExpression) != nil {
            spot = contentsEnd
        }
        return NotePlace(spot: spot)
    }

    /// A note on a block, or nil for one in the line. `first` is where the selection starts, `end`
    /// where its text ends, without a last line break.
    ///
    /// In a fenced code block or a table: above its opening fence or its header row. A selection of
    /// lines of code names them, counted from the first line after the fence. From a block's start
    /// to another's end over several lines, after a blank line and before one: above the first.
    /// The note's line takes the indent and `>` of the block's first line.
    private func blockNotePlace(first: Int, end: Int, selected: Bool, tables: [TableShape], styles: [UInt64],
                                text: NSString) -> NotePlace? {
        guard let content else { return nil }
        let last = selected ? max(first, end - 1) : first
        func lineStart(_ index: Int) -> Int { text.lineRange(for: NSRange(location: min(index, text.length), length: 0)).location }
        func isBreak(_ index: Int) -> Bool { index >= 0 && index < text.length && (text.character(at: index) == 10 || text.character(at: index) == 13) }
        /// Only blanks and `>` from `start` up to `end`.
        func isBlank(_ start: Int, _ end: Int) -> Bool {
            (start..<max(start, end)).allSatisfy { [32, 9, 62].contains(text.character(at: $0)) }
        }
        func lead(_ start: Int) -> String {
            var index = start
            while index < text.length, [32, 9, 62].contains(text.character(at: index)) { index += 1 }
            return text.substring(with: NSRange(start..<index))
        }
        func contentsEnd(_ index: Int) -> Int {
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: min(index, text.length), length: 0))
            return contentsEnd
        }
        // A fenced code block or a table the selection starts in. A table's range ends before its last line break.
        func holds(_ range: NSRange) -> Bool {
            range.location <= first && (first < NSMaxRange(range) || (first == NSMaxRange(range) && !isBreak(first - 1)))
        }
        if let code = content.codeBlocks.first(where: { $0.fenced && holds($0.range) }) {
            let start = code.range.location
            var lines: ClosedRange<Int>?
            if selected, last < NSMaxRange(code.range) {
                // Lines of the block from its fence, 0; the code is on lines 1 to `count`.
                func number(_ index: Int) -> Int {
                    var count = 0
                    for at in start..<min(index, text.length) where text.character(at: at) == 10 { count += 1 }
                    return count
                }
                var total = number(NSMaxRange(code.range))
                if NSMaxRange(code.range) == text.length, !isBreak(text.length - 1) { total += 1 }
                let count = total - 1 - (code.closed ? 1 : 0)
                let from = max(number(first), 1), to = min(number(last), count)
                // From the opening fence to the closing one, or to the end of an unclosed block: the whole block.
                let whole = number(first) == 0 && number(last) >= count + (code.closed ? 1 : 0)
                if from <= to, !whole { lines = from...to }
            }
            return NotePlace(spot: start, lead: lead(start), lines: lines)
        }
        if let table = tables.first(where: { holds(NSRange(lineStart($0.range.location)..<NSMaxRange($0.range))) }) {
            let start = lineStart(table.range.location)
            return NotePlace(spot: start, lead: lead(start), lines: nil)
        }
        // Whole blocks over several lines.
        let start = lineStart(first)
        guard selected, start != lineStart(last) else { return nil }
        let before = text.substring(with: NSRange(start..<first))
        guard before.range(of: #"^[ \t]*((>[ \t]?)|([-*+][ \t]+)|([0-9]{1,9}[.)][ \t]+)|(\[[ xX]\][ \t]*))*$"#, options: .regularExpression) != nil,
              start == 0 || start == content.body || isBlank(lineStart(start - 1), contentsEnd(start - 1)),
              text.substring(with: NSRange(end..<contentsEnd(end))).trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        let next = NSMaxRange(text.lineRange(for: NSRange(location: min(end, text.length), length: 0)))
        guard next >= text.length || isBlank(next, contentsEnd(next)) else { return nil }
        // Not in indented code: a note there is code.
        let codeBlock = Style([.codeBlock]).rawValue
        guard start >= styles.count || styles[start] & codeBlock == 0 else { return nil }
        return NotePlace(spot: start, lead: lead(start), lines: nil)
    }

    /// Where a character is drawn, as a thin rect, in the view's coordinates.
    private func rect(at index: Int) -> NSRect {
        guard let layoutManager, let textContainer, let storage = textStorage else { return .zero }
        let length = storage.length
        var rect: NSRect
        if length == 0 || (index >= length && layoutManager.extraLineFragmentTextContainer != nil) {
            rect = layoutManager.extraLineFragmentRect
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(index, length - 1))
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            var point = layoutManager.location(forGlyphAt: glyph)
            if index >= length {
                point.x += layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).width
            }
            rect = NSRect(x: line.minX + point.x, y: line.minY, width: 1, height: line.height)
        }
        return rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Puts the note in the text the way typing does: one undo step, "Add Note". The caret goes
    /// after it; after a note on a block, the selection stays on what it was on.
    package func insertNote(_ text: String, at place: NotePlace) {
        guard let storage = textStorage, place.spot <= storage.length else { return }
        let named = place.lines.map { $0.count == 1 ? "line \($0.lowerBound): " : "lines \($0.lowerBound)-\($0.upperBound): " } ?? ""
        let comment = Notes.comment(named + text)
        window?.makeFirstResponder(self)
        guard let lead = place.lead else {
            replace(NSRange(location: place.spot, length: 0), with: comment, named: "Add Note")
            arm(caret: place.spot + (comment as NSString).length)
            scrollRangeToVisible(selectedRange())
            return
        }
        // Its own line, ended as the block's first line is.
        let source = storage.string as NSString
        var end = 0, contentsEnd = 0
        source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: place.spot, length: 0))
        let ending = end > contentsEnd ? source.substring(with: NSRange(contentsEnd..<end)) : "\n"
        let inserted = lead + comment + ending
        let selection = selectedRange()
        replace(NSRange(location: place.spot, length: 0), with: inserted, named: "Add Note")
        let shift = selection.location >= place.spot ? (inserted as NSString).length : 0
        arm(caret: selection.location + shift)
        setSelectedRange(NSRange(location: selection.location + shift, length: selection.length))
        scrollRangeToVisible(selectedRange())
    }

    private func replace(_ range: NSRange, with text: String, named name: String) {
        guard let storage = textStorage else { return }
        breakUndoCoalescing()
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
        let text = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: note.range.location, length: 0))
        let rest = text.substring(with: NSRange(start..<note.range.location)) + text.substring(with: NSRange(NSMaxRange(note.range)..<contentsEnd))
        // Only blanks and the `>` of a quote left: the line goes.
        let range = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t>")).isEmpty ? NSRange(start..<end) : note.range
        replace(range, with: "", named: "Delete Note")
        arm(caret: range.location)
        scrollRangeToVisible(selectedRange())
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
