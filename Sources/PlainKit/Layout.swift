#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import CoreText

/// Lays lines out: which characters are not drawn, and one line height for all.
package final class Typesetting: NSObject, NSLayoutManagerDelegate {
    /// The source line whose markers are drawn. Everywhere else a marker takes no room.
    var revealed: NSRange?
    /// The markers of inline elements drawn on the revealed line; the others there take no room.
    /// Nil: all of them.
    var inlineMarkers: [NSRange]?
    /// The addresses of links on the revealed line drawn as `…`: their first character takes the
    /// room of the `…`, which the layout manager draws; the others take none.
    package var folded: [NSRange] = [] {
        didSet { foldStarts = Set(folded.map(\.location)) }
    }
    private var foldStarts: Set<Int> = []
    /// While markers slide open: each character's full room, and how much of it they have, 0 to 1.
    package var opening: [Int: CGFloat] = [:]
    package var openProgress: CGFloat = 1
    /// The characters of the task box the caret is inside, between its `[` and its `]`: drawn as
    /// typed, dimmed, in the room the box takes. Nil when the caret is in none.
    package var typedBox: NSRange?

    /// The task box on the revealed line whose `[` and `]` the selection is between, if any.
    static func typedBox(on line: NSRange, selection: NSRange, in storage: NSTextStorage) -> NSRange? {
        guard NSLocationInRange(selection.location, line) || selection.location == NSMaxRange(line),
              let box = taskBox(in: line, of: storage) else { return nil }
        // The last three characters of the box are its `[`, what is in it and its `]`.
        let open = NSMaxRange(box) - 3, close = NSMaxRange(box) - 1
        guard selection.location > open, NSMaxRange(selection) <= close else { return nil }
        return box
    }

    /// The task box on a line, if any: from its list marker, or its `[`, to its `]`.
    static func taskBox(in line: NSRange, of storage: NSTextStorage) -> NSRange? {
        let line = NSIntersectionRange(line, NSRange(location: 0, length: storage.length))
        guard line.length > 0 else { return nil }
        var start: Int?, end = 0
        storage.enumerateAttribute(.plainStyle, in: line, options: []) { value, run, stop in
            if Style.of(value).contains(.box) {
                if start == nil { start = run.location }
                end = NSMaxRange(run)
            } else if start != nil {
                stop.pointee = true
            }
        }
        guard let start, end - start >= 3 else { return nil }
        return NSRange(location: start, length: end - start)
    }

    package func isFoldStart(_ character: Int) -> Bool { foldStarts.contains(character) }

    static func ellipsisWidth(_ font: NSFont) -> CGFloat { ("…" as NSString).size(withAttributes: [.font: font]).width }

    /// How far left of the column the first drawn line of the revealed line starts: by the width
    /// of a heading's `#` markers and the blanks after them, so its title stays where it is with
    /// them hidden. Zero elsewhere.
    func hang(at character: Int, in storage: NSTextStorage) -> CGFloat {
        guard let revealed, revealed.location == character else { return 0 }
        let text = storage.string as NSString
        // Up to three spaces may come before the `#`: they keep their room.
        var start = character
        while start < min(character + 3, storage.length), text.character(at: start) == 32 { start += 1 }
        guard start < storage.length, text.character(at: start) == 35 else { return 0 } // #
        var end = start
        let limit = NSMaxRange(revealed)
        while end < limit {
            let style = Style.of(storage.attribute(.plainStyle, at: end, effectiveRange: nil))
            guard style.contains(.marker), !style.contains(.inline) else { break }
            end += 1
        }
        guard end > start else { return 0 }
        return storage.attributedSubstring(from: NSRange(location: start, length: end - start)).size().width
    }

    /// Whether a hidden marker is drawn: on the revealed line, unless it is the marker of an
    /// inline element the caret is neither in nor next to.
    package func shows(_ character: Int, _ style: Style) -> Bool { Self.shows(character, style, revealed, inlineMarkers) }

    static func shows(_ character: Int, _ style: Style, _ revealed: NSRange?, _ inlineMarkers: [NSRange]?) -> Bool {
        // What a task's box hides stays hidden on the revealed line too: the box keeps its room. So
        // does the mark of a note.
        guard let revealed, NSLocationInRange(character, revealed), style.intersection([.box, .foldedNote]).isEmpty else { return false }
        guard style.contains(.inline), let inlineMarkers else { return true }
        return inlineMarkers.contains { NSLocationInRange(character, $0) }
    }

    /// The open conflicts: their boxes take room under their lines.
#if os(macOS)
    weak var conflicts: ConflictBoxes?
#endif
#if canImport(UIKit)
    var phoneConflictRoom: ((NSRange,CGFloat)->CGFloat)?
#endif
    /// While `TableTypesetter` lays out the cells of a row: their lines have no room above or below.
    var layingOutCells = false

    /// A marker outside the revealed line gets a null glyph: it is in the text, it is not drawn,
    /// it takes no room. The text itself is never touched.
    ///
    /// Not at the very start of a line: the text system hangs null glyphs there on the line
    /// before, and then lays the rest of the line out as a wrapped one, from the wrap indent. A
    /// marker there is a control glyph instead, which is not drawn and is given no width.
    package func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        let length = storage.length
        var changed: [NSLayoutManager.GlyphProperty]?
        var run = NSRange(location: 0, length: 0)
        var runStyle = Style()
        // The room of the old words of the change in focus: see ChangeReview.swift.
#if os(macOS)
        let view = layoutManager.firstTextView as? EditorTextView
        let room = view?.changeMarks?.room?.character
        // The images of drawings, off the revealed line: nothing of them is drawn but the drawing.
        let images = count > 0 && view?.content?.diagrams.isEmpty == false
            ? view?.diagrams.hidden(in: NSRange(location: characterIndexes[0], length: max(0, characterIndexes[count - 1] - characterIndexes[0]) + 1), revealed: revealed) ?? []
            : []
#else
        let room: Int? = nil
        // The same on the phone, whose view is found through the text: the layout of a table's
        // cell has neither.
        let view = (storage.delegate as? TextContent)?.view
        let images = count > 0 && view?.content.diagrams.isEmpty == false
            ? view?.diagrams.hidden(in: NSRange(location: characterIndexes[0], length: max(0, characterIndexes[count - 1] - characterIndexes[0]) + 1), revealed: revealed) ?? []
            : []
#endif
        // The last hidden character, and whether only hidden ones come before it on its line: the same
        // goes for the one right after it. Looking back from each would take seconds in a long note.
        var last: (character: Int, starts: Bool)?
        for index in 0..<count {
            let character = characterIndexes[index]
            guard character < length else { continue }
            if images.contains(where: { NSLocationInRange(character, $0) }) {
                if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
                changed![index] = .controlCharacter
                continue
            }
            // The room of the old words, a `…` in place of an address, a marker sliding open.
            if character == room || foldStarts.contains(character) || opening[character] != nil {
                if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
                changed![index] = .controlCharacter
                continue
            }
            if !NSLocationInRange(character, run) {
                runStyle = Style.of(storage.attribute(.plainStyle, at: character, effectiveRange: &run))
            }
            guard runStyle.isHidden, !shows(character, runStyle) else { continue }
            if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
            let starts: Bool
            if let last, last.character == character - 1, ![10, 13].contains((storage.string as NSString).character(at: last.character)) {
                starts = last.starts
            } else {
                starts = Self.startsLine(character, in: storage)
            }
            last = (character, starts)
            // The first character of a note is a control glyph too, given the room of its mark.
            changed![index] = runStyle.contains(.noteStart) || starts ? .controlCharacter : .null
        }
        guard let changed else { return 0 }
        changed.withUnsafeBufferPointer { buffer in
            layoutManager.setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: characterIndexes,
                                    font: font, forGlyphRange: glyphRange)
        }
        return count
    }

    /// Whether only hidden markers come before this character on its line.
    static func startsLine(_ character: Int, in storage: NSTextStorage) -> Bool {
        let text = storage.string as NSString
        var index = character - 1
        while index >= 0 {
            let unit = text.character(at: index)
            if unit == 10 || unit == 13 { return true }
            guard Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).isHidden else { return false }
            index -= 1
        }
        return true
    }

    /// A hidden marker at the start of a line is a control glyph: it takes no room. The first
    /// character of a note takes the room of the note's mark, drawn there by the layout manager.
    package func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = layoutManager.textStorage, charIndex < storage.length else { return action }
#if os(macOS)
        if (layoutManager.firstTextView as? EditorTextView)?.changeMarks?.room?.character == charIndex { return .whitespace }
        if let view = layoutManager.firstTextView as? EditorTextView, view.content?.diagrams.isEmpty == false,
           !view.diagrams.hidden(in: NSRange(location: charIndex, length: 1), revealed: revealed).isEmpty { return .zeroAdvancement }
#else
        if let view = (storage.delegate as? TextContent)?.view, !view.content.diagrams.isEmpty,
           !view.diagrams.hidden(in: NSRange(location: charIndex, length: 1), revealed: revealed).isEmpty { return .zeroAdvancement }
#endif
        if foldStarts.contains(charIndex) || opening[charIndex] != nil { return .whitespace }
        let style = Style.of(storage.attribute(.plainStyle, at: charIndex, effectiveRange: nil))
        guard style.isHidden, !shows(charIndex, style) else { return action }
        // A note on a block has its mark in the margin: its line takes no room.
        return style.contains(.noteStart) && !style.contains(.blockNote) ? .whitespace : .zeroAdvancement
    }

    /// The room of a note's mark.
    package func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                               for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                               glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
#if os(macOS)
        if let room = (layoutManager.firstTextView as? EditorTextView)?.changeMarks?.room, room.character == charIndex {
            return NSRect(x: glyphPosition.x, y: 0, width: room.width, height: Theme.lineHeight)
        }
#endif
        if let full = opening[charIndex] {
            return NSRect(x: glyphPosition.x, y: 0, width: full * openProgress, height: Theme.lineHeight)
        }
        if foldStarts.contains(charIndex), let storage = layoutManager.textStorage, charIndex < storage.length {
            let font = storage.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont ?? Theme.font
            return NSRect(x: glyphPosition.x, y: 0, width: Self.ellipsisWidth(font), height: Theme.lineHeight)
        }
#if os(macOS)
        return NSRect(x: glyphPosition.x, y: 0, width: Notes.markRoom, height: Theme.lineHeight)
#else
        return NSRect(x:glyphPosition.x,y:0,width:18,height:Theme.lineHeight)
#endif
    }

    /// The text sits in a line whose base height, `Theme.lineHeight`, scales with the font size.
    /// Code fences use the same height, and larger headings add their size step above the text.
    /// Unless revealed, a table grid's `---` row is a thin line, and a table of contents marker
    /// or a note on a block takes no room.
    package func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        var height = Theme.lineHeight
        var above: CGFloat = 0, below: CGFloat = 0
        var step: CGFloat = 0
        if glyphRange.length > 0, let storage = layoutManager.textStorage {
            let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
            if character < storage.length {
                let isRevealed = revealed.map { NSLocationInRange(character, $0) } ?? false
                // A drawn line of a level 1 or 2 heading is taller by the step its text is larger.
                let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, _, stop in
                    let size = Style.of(value).sizeStep
                    if size > 0 {
                        step = size
                        stop.pointee = true
                    }
                }
                height += step
                if !isRevealed,
                   (storage.attribute(.plainGrid, at: character, effectiveRange: nil) as? NSNumber)?.intValue == TableLayout.gridRule {
                    height = Shapes.ruleHeight
                }
                // The marker of a table of contents, or a note on a block, takes no room, unless it is the revealed line.
                if !isRevealed {
                    storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, _, stop in
                        if !Style.of(value).intersection([.tocMarker, .blockNote]).isEmpty {
                            height = 0
                            step = 0
                            stop.pointee = true
                        }
                    }
                }
                // Room above the first drawn line of a paragraph and below its last, from its style:
                // a heading, a row of a grid.
                if !layingOutCells, let paragraph = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle,
                   paragraph.paragraphSpacingBefore > 0 || paragraph.paragraphSpacing > 0 {
                    let text = storage.string as NSString
                    let whole = text.paragraphRange(for: NSRange(location: character, length: 0))
                    let last = layoutManager.characterIndexForGlyph(at: NSMaxRange(glyphRange) - 1)
                    if character == whole.location { above = paragraph.paragraphSpacingBefore }
                    if last >= NSMaxRange(whole) - 1 { below = paragraph.paragraphSpacing }
                }
            }
        }
#if canImport(UIKit)
        if let storage=layoutManager.textStorage,glyphRange.length > 0 {
            let at=layoutManager.characterIndexForGlyph(at:glyphRange.location),text=storage.string as NSString
            let line=text.lineRange(for:NSRange(location:min(at,max(0,text.length-1)),length:0))
            let style=Style.of(storage.attribute(.plainStyle,at:at,effectiveRange:nil))
            if !layingOutCells,at == line.location { above=style.spaceBefore }
            if step > 0 { height=Theme.scaled(style.level == 0 ? 30 : 26) }
            if style.contains(.phoneTable),height != Shapes.ruleHeight { height=Theme.scaled(20) }
            if style.contains(.codeBlock) {
                height=style.contains(.fence) && revealed?.location != line.location ? Theme.scaled(4) : Theme.scaled(20)
            }
            let blank=text.substring(with:line).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            if blank,!layingOutCells,(storage.delegate as? TextContent)?.isYAML != true,!style.contains(.mono),!style.contains(.codeBlock),revealed?.location != line.location {
                let next=NSMaxRange(line) < text.length ? Style.of(storage.attribute(.plainStyle,at:NSMaxRange(line),effectiveRange:nil)) : []
                let previous=line.location > 0 ? Style.of(storage.attribute(.plainStyle,at:text.lineRange(for:NSRange(location:line.location-1,length:0)).location,effectiveRange:nil)) : []
                height=Theme.scaled(next.contains(.large) ? 0 : previous.contains(.large) ? 8 : 16)
            }
        }
#endif
#if os(macOS)
        // The drawing of an Excalidraw file, under its line.
        if !layingOutCells, let view = layoutManager.firstTextView as? EditorTextView, view.content?.diagrams.isEmpty == false {
            below += view.diagrams.room(for: layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil), in: textContainer)
        }
        // A wrapped table row gets its conflicts' room once, under the whole row: `TableTypesetter`.
        if !layingOutCells, let conflicts, !conflicts.conflicts.isEmpty {
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            below += conflicts.room(for: characters, width: ConflictBoxes.columnWidth(textContainer))
        }
        // The review bar of the change in focus, under its line.
        if !layingOutCells, let marks = (layoutManager.firstTextView as? EditorTextView)?.changeMarks, marks.cardLine != nil {
            below += marks.cardRoom(for: layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil), in: textContainer)
        }
#endif
#if canImport(UIKit)
        let characters=layoutManager.characterRange(forGlyphRange:glyphRange,actualGlyphRange:nil)
        if let storage=layoutManager.textStorage,(storage.delegate as? TextContent)?.wrappedRow(at:(storage.string as NSString).lineRange(for:characters).location) == nil {
            below += phoneConflictRoom?(characters,textContainer.size.width-2*textContainer.lineFragmentPadding) ?? 0
        }
        // The picture, drawing or movie of an embed, under its line.
        if !layingOutCells, let view = (layoutManager.textStorage?.delegate as? TextContent)?.view, !view.content.diagrams.isEmpty {
            below += view.diagrams.room(for: characters, in: textContainer)
        }
#endif
        lineFragmentRect.pointee.size.height = above + height + below
        // Place the used text rect below any extra space above the line.
        lineFragmentUsedRect.pointee.origin.y = lineFragmentRect.pointee.origin.y + above
        lineFragmentUsedRect.pointee.size.height = height
#if canImport(UIKit)
        let character=glyphRange.length > 0 ? layoutManager.characterIndexForGlyph(at:glyphRange.location) : 0
        let font=layoutManager.textStorage.flatMap { character < $0.length ? $0.attribute(.font,at:character,effectiveRange:nil) as? UIFont : nil } ?? UIFont.systemFont(ofSize:Theme.fontSize+step)
        baselineOffset.pointee=above+min(height,((height-font.lineHeight)/2+font.ascender).rounded())
#else
        baselineOffset.pointee = above + min(Theme.baseline, height) + step
#endif
        return true
    }
}

/// The text container of a view: as wide as the window, less its margins. Each line is laid out in
/// a column about 80 characters of the font of the text wide, centred in it, but the lines of a
/// table, which start at the column's left edge and may take the room up to the right margin, so a
/// wide table has the room of the window. A window narrower than the column is all column.
package final class ColumnContainer: NSTextContainer {
    weak var content: TextContent?
    var showsNotesMargin = false
    /// Room always kept left of the column, for the `#`s of the caret's heading. None in a window, where
    /// a narrow one shows them in the line.
    var hangRoom: CGFloat = 0

    /// Center the text alone, or split the spare space around the text and notes together.
    package var columnLeft: CGFloat {
        let spare = size.width - 2 * lineFragmentPadding - Theme.columnWidth
#if os(macOS)
        if let marginSpace { return min(marginSpace * 0.77, spare / 2 - NoteMargin.gap).rounded(.down) }
#endif
        return max(hangRoom, (spare / 2).rounded(.down))
    }

#if os(macOS)
    private var marginSpace: CGFloat? {
        guard showsNotesMargin, content?.isYAML == false else { return nil }
        let space = size.width - 2 * lineFragmentPadding - Theme.columnWidth - NoteMargin.gap - NoteMargin.width
        // Leave at least 18 points within the container on either side, plus the editor's inset.
        return space >= 78 ? space : nil
    }

    package var notesLeft: CGFloat? {
        guard marginSpace != nil else { return nil }
        return columnLeft + lineFragmentPadding + Theme.columnWidth + NoteMargin.gap
    }

    var tableRight: CGFloat { notesLeft.map { $0 - Notes.markRoom - 6 } ?? size.width }

#else
    var tableRight: CGFloat { size.width }
#endif

    package override var isSimpleRectangularTextContainer: Bool { true }

    package override func lineFragmentRect(forProposedRect proposedRect: NSRect, at characterIndex: Int,
                                           writingDirection baseWritingDirection: NSWritingDirection,
                                           remaining remainingRect: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex,
                                          writingDirection: baseWritingDirection, remaining: remainingRect)
        let left = columnLeft
        guard left > 0, !rect.isEmpty else { return rect }
        let right = content?.isInTable(characterIndex) == true ? tableRight : left + Theme.columnWidth + 2 * lineFragmentPadding
        var minX = max(rect.minX, left)
        let maxX = min(rect.maxX, right)
        // The revealed heading's markers hang in the margin, when it has the room for them.
        if let storage = content?.storage, let hang = (content?.view?.typesetting.hang(at: characterIndex, in: storage)),
           hang > 0, minX - hang >= rect.minX {
            minX -= hang
        }
        rect.origin.x = minX
        rect.size.width = max(maxX - minX, 0)
        return rect
    }
}

/// Draws the faint background of code blocks across the whole line, behind the text, and what is
/// drawn as a shape instead of some characters: bullets, checkboxes, the lines of a table.
package final class EditorLayoutManager: NSLayoutManager {
#if canImport(UIKit)
    lazy var phoneTables = PhoneTableLayout(layout: self)
    package override func usedRect(for container: NSTextContainer) -> CGRect {
        var rect=super.usedRect(for:container)
        rect.size.height=max(rect.height,phoneTables.documentBottom-rect.minY)
        return rect
    }
#else
    /// From the top of the text, the room above a first heading too. AppKit leaves it out until the
    /// whole text is laid out, and draws the page that much higher until then.
    package override func usedRect(for container: NSTextContainer) -> NSRect {
        var rect = super.usedRect(for: container)
        rect.size.height = rect.maxY
        rect.origin.y = 0
        return rect
    }
#endif
    private var revealed: Typesetting? { delegate as? Typesetting }

#if os(macOS)
    /// A line of a table that changes is laid out again whole. The text system goes on from the line
    /// drawn before the change, and in a row whose cells are each in their own column that is the
    /// middle of a cell.
    package override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                         range newCharRange: NSRange, changeInLength delta: Int,
                                         invalidatedRange invalidatedCharRange: NSRange) {
        var range = invalidatedCharRange
        if let content = textStorage.delegate as? TextContent, content.hasWrappedRows,
           content.isInTable(range.location) || content.isInTable(max(range.location, NSMaxRange(range) - 1)) {
            range = (textStorage.string as NSString).lineRange(for: range)
        }
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta, invalidatedRange: range)
    }
#endif

    /// AppKit finds a point's character as if lines ran from top to bottom in the order of the text.
    /// In a wrapped table row each cell starts again at the row's top: the cell nearest the point is
    /// chosen first, then its line nearest the point, then the character on that line.
    private var findingTableHit = false

    private func tableHit(at point: NSPoint, in container: NSTextContainer) -> (character: Int, fraction: CGFloat)? {
        guard !findingTableHit, let storage = textStorage, let content = storage.delegate as? TextContent,
              content.hasWrappedRows, storage.length > 0 else { return nil }
        findingTableHit = true
        defer { findingTableHit = false }
        let approximate = super.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
        guard approximate != NSNotFound, approximate < numberOfGlyphs else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: characterIndexForGlyph(at: approximate), length: 0))
        guard let row = content.wrappedRow(at: line.location) else { return nil }
        let margin = container.lineFragmentPadding + ((container as? ColumnContainer)?.columnLeft ?? 0)
        let parts = row.cells.filter { $0.range.length > 0 }
        guard let cell = parts.min(by: { a, b in
            func distance(_ part: TableLayout.Cell) -> CGFloat {
                max(part.left + margin - point.x, point.x - part.left - margin - part.width, 0)
            }
            return distance(a) < distance(b)
        }) else { return nil }
        let glyphs = glyphRange(forCharacterRange: cell.range, actualCharacterRange: nil)
        let rowGlyphs = glyphRange(forCharacterRange: row.line, actualCharacterRange: nil)
        var rowTop = CGFloat.greatestFiniteMagnitude, rowBottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: rowGlyphs) { rect, used, _, _, _ in
            rowTop = min(rowTop, rect.minY); rowBottom = max(rowBottom, used.maxY)
        }
        let padding = row.rule ? 0 : Theme.tableRowPadding
        guard point.y >= rowTop - padding, point.y < rowBottom + padding else { return nil }
        var chosen: (rect: NSRect, range: NSRange)?
        var closest = CGFloat.greatestFiniteMagnitude
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let distance = max(rect.minY - point.y, point.y - rect.maxY, 0)
            if distance < closest { closest = distance; chosen = (rect, range) }
        }
        guard let chosen else { return nil }
        let characters = NSIntersectionRange(characterRange(forGlyphRange: chosen.range, actualGlyphRange: nil), cell.range)
        var intervals: [(start: CGFloat, end: CGFloat, before: Int, after: Int)] = []
        var at = characters.location
        while at < NSMaxRange(characters) {
            let composed = text.rangeOfComposedCharacterSequence(at: at)
            defer { at = NSMaxRange(composed) }
            func visible(_ index: Int) -> Bool {
                let style = Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil))
                return !style.isHidden || revealed?.shows(index, style) == true
            }
            guard visible(at) else { continue }
            let glyph = glyphIndexForCharacter(at: at)
            guard NSLocationInRange(glyph, chosen.range) else { continue }
            var cluster = NSRange()
            _ = glyphRange(forCharacterRange: composed, actualCharacterRange: &cluster)
            cluster = NSIntersectionRange(cluster, characters)
            // A ligature can stand for several characters: its advance is split between them. An
            // accent on its letter and an emoji stay one step of the caret.
            var members: [Int] = []
            var member = cluster.location
            while member < NSMaxRange(cluster) {
                if visible(member) { members.append(member) }
                member = NSMaxRange(text.rangeOfComposedCharacterSequence(at: member))
            }
            let ordinal = CGFloat(members.firstIndex(of: at) ?? 0)
            let count = CGFloat(max(members.count, 1))
            var level: UInt8 = 0
            _ = getGlyphs(in: NSRange(location: glyph, length: 1), glyphs: nil, properties: nil,
                          characterIndexes: nil, bidiLevels: &level)
            let rtl = level % 2 == 1
            let x = chosen.rect.minX + location(forGlyphAt: glyph).x
            let width = glyphAdvance(at: glyph)
            let start = rtl ? 1 - ordinal / count : ordinal / count
            let end = rtl ? 1 - (ordinal + 1) / count : (ordinal + 1) / count
            intervals.append((x + width * start, x + width * end, at, NSMaxRange(composed)))
        }
        var nearest: (distance: CGFloat, character: Int)?
        for interval in intervals {
            let low = min(interval.start, interval.end), high = max(interval.start, interval.end)
            if high > low, point.x >= low, point.x <= high {
                return (interval.before, (point.x - interval.start) / (interval.end - interval.start))
            }
            for (x, character) in [(interval.start, interval.before), (interval.end, interval.after)] {
                let distance = abs(point.x - x)
                if nearest == nil || distance < nearest!.distance { nearest = (distance, character) }
            }
        }
        return (nearest?.character ?? cell.range.location, 0)
    }

#if canImport(UIKit)
    /// On a wrapped line that starts with a hidden marker, as a link's `[`, UIKit's box of what comes after
    /// is further right by the width of the line above. A link's underline was a point at the right edge.
    private func boxAfterHiddenStart(_ glyphs: NSRange) -> CGRect? {
        guard glyphs.length > 0, glyphs.location != NSNotFound, NSMaxRange(glyphs) <= numberOfGlyphs else { return nil }
        var line = NSRange(location: 0, length: 0)
        let fragment = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line), end = NSMaxRange(glyphs)
        guard end <= NSMaxRange(line), propertyForGlyph(at: line.location).contains(.null) else { return nil }
        let left = fragment.minX + location(forGlyphAt: glyphs.location).x
        let right = end < NSMaxRange(line) ? fragment.minX + location(forGlyphAt: end).x : lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).maxX
        return right >= left ? CGRect(x: left, y: fragment.minY, width: right - left, height: fragment.height) : nil
    }

    package override func drawUnderline(forGlyphRange glyphs: NSRange, underlineType: NSUnderlineStyle, baselineOffset: CGFloat, lineFragmentRect: CGRect,
                                        lineFragmentGlyphRange: NSRange, containerOrigin: CGPoint) {
        guard let box = boxAfterHiddenStart(glyphs), let storage = textStorage else {
            return super.drawUnderline(forGlyphRange: glyphs, underlineType: underlineType, baselineOffset: baselineOffset, lineFragmentRect: lineFragmentRect,
                                       lineFragmentGlyphRange: lineFragmentGlyphRange, containerOrigin: containerOrigin)
        }
        let looks = storage.attributes(at: characterIndexForGlyph(at: glyphs.location), effectiveRange: nil)
        let font = (looks[.font] as? UIFont ?? Theme.font) as CTFont
        let baseline = box.minY + location(forGlyphAt: glyphs.location).y + containerOrigin.y
        // Where UIKit puts it: half as far under the text as the font says, on whole pixels.
        let pixel = 1 / max(UIGraphicsGetCurrentContext()?.ctm.a.magnitude ?? 1, 1)
        func whole(_ length: CGFloat) -> CGFloat { (length / pixel).rounded() * pixel }
        ((looks[.underlineColor] ?? looks[.foregroundColor]) as? UIColor ?? .label).setFill()
        UIRectFill(CGRect(x: box.minX + containerOrigin.x, y: whole(baseline - CTFontGetUnderlinePosition(font) / 2),
                          width: max(box.width - 1, 0), height: max(whole(CTFontGetUnderlineThickness(font)), pixel)))
    }
#endif

    /// How far a glyph advances, from its font. AppKit's bounds of a run can take in a hidden marker
    /// of a neighbouring line when a cell starts again at the row's top.
    private func glyphAdvance(at glyph: Int) -> CGFloat {
        guard let storage = textStorage else { return 0 }
        let character = characterIndexForGlyph(at: glyph)
        guard character < storage.length, !propertyForGlyph(at: glyph).contains(.null) else { return 0 }
        let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont ?? Theme.font
        return font.advancement(forGlyph: NSGlyph(self.glyph(at: glyph))).width
    }

    package override func boundingRect(forGlyphRange glyphRange: NSRange, in container: NSTextContainer) -> NSRect {
#if canImport(UIKit)
        if let box = boxAfterHiddenStart(glyphRange) { return box }
#endif
        guard glyphRange.length == 1, glyphRange.location != NSNotFound, let storage = textStorage,
              let content = storage.delegate as? TextContent, content.hasWrappedRows
        else { return super.boundingRect(forGlyphRange: glyphRange, in: container) }
        let character = characterIndexForGlyph(at: glyphRange.location)
        let line = (storage.string as NSString).lineRange(for: NSRange(location: character, length: 0))
        guard content.wrappedRow(at: line.location) != nil else { return super.boundingRect(forGlyphRange: glyphRange, in: container) }
        let used = lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let fragment = lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let point = location(forGlyphAt: glyphRange.location)
        return NSRect(x: fragment.minX + point.x, y: used.minY, width: glyphAdvance(at: glyphRange.location), height: used.height)
    }

    /// AppKit finds the glyphs in a rectangle as if lines ran from top to bottom in the order of
    /// the text, and stops at the first one under it. In a wrapped table row a later cell starts
    /// again at the row's top: a row cut by the edge of what is drawn is taken whole, so no cell of
    /// it is left out.
    private func wholeRows(_ glyphs: NSRange) -> NSRange {
        guard glyphs.location != NSNotFound, glyphs.length > 0, let storage = textStorage,
              let content = storage.delegate as? TextContent, content.hasWrappedRows else { return glyphs }
        let text = storage.string as NSString
        var characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard characters.length > 0 else { return glyphs }
        let first = text.lineRange(for: NSRange(location: characters.location, length: 0))
        let last = text.lineRange(for: NSRange(location: NSMaxRange(characters) - 1, length: 0))
        var start = characters.location, end = NSMaxRange(characters)
        if let row = content.wrappedRow(at: first.location) { start = min(start, row.line.location) }
        if let row = content.wrappedRow(at: last.location) { end = max(end, NSMaxRange(row.line)) }
        guard start != characters.location || end != NSMaxRange(characters) else { return glyphs }
        characters = NSRange(location: start, length: end - start)
        return glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    }

    package override func glyphRange(forBoundingRect bounds: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRect: bounds, in: container))
    }

    package override func glyphRange(forBoundingRectWithoutAdditionalLayout bounds: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRectWithoutAdditionalLayout: bounds, in: container))
    }

    package override func characterIndex(for point: NSPoint, in container: NSTextContainer,
                                         fractionOfDistanceBetweenInsertionPoints fraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        if let hit = tableHit(at: point, in: container) {
            fraction?.pointee = hit.fraction
            return hit.character
        }
        return super.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: fraction)
    }

    package override func glyphIndex(for point: NSPoint, in container: NSTextContainer,
                                     fractionOfDistanceThroughGlyph fraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        if let hit = tableHit(at: point, in: container) {
            fraction?.pointee = hit.fraction
            return glyphIndexForCharacter(at: min(hit.character, max((textStorage?.length ?? 1) - 1, 0)))
        }
        return super.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: fraction)
    }

    /// Where a grid's vertical lines are, and where its horizontal lines start and stop, in the
    /// coordinates of the text container.
    package func lines(of grid: TableLayout.Grid) -> (verticals: [CGFloat], left: CGFloat, right: CGFloat) {
        // A table's lines start at the left edge of the column.
        let padding = (textContainers.first?.lineFragmentPadding ?? 0) + ((textContainers.first as? ColumnContainer)?.columnLeft ?? 0)
        return (grid.verticals.map { $0 + padding }, grid.left + padding, grid.right + padding)
    }

    /// The rows of a grid that meet a range of characters, with where each is drawn: its top and
    /// bottom. Only those rows are asked for their layout, so drawing what is on screen never lays
    /// out the rest of a long table.
    func rows(of grid: TableLayout.Grid, meeting characters: NSRange) -> [(index: Int, top: CGFloat, bottom: CGFloat)] {
        guard let storage = textStorage, let last = grid.rows.last, NSMaxRange(last) <= storage.length else { return [] }
        // The first row that ends after the range starts. Rows are in order and do not overlap.
        var low = 0, high = grid.rows.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(grid.rows[middle]) <= characters.location { low = middle + 1 } else { high = middle }
        }
        var found: [(index: Int, top: CGFloat, bottom: CGFloat)] = []
        var index = low
        while index < grid.rows.count, grid.rows[index].location <= NSMaxRange(characters) {
            let glyphs = glyphRange(forCharacterRange: grid.rows[index], actualCharacterRange: nil)
            if glyphs.length > 0, let content = storage.delegate as? TextContent,
               let wrapped = content.wrappedRow(at: grid.rows[index].location) {
                // Its cells each start at the row's top, under its room above; the line of its line
                // ending reaches its bottom.
                var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    top = min(top, rect.minY)
                    bottom = max(bottom, rect.maxY)
                }
                found.append((index, top - (wrapped.rule ? 0 : Theme.tableRowPadding), bottom))
            } else if glyphs.length > 0 {
                found.append((index, lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY,
                              lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY))
            }
            index += 1
        }
        return found
    }

    /// The language of a fence line that is not revealed, its info string: drawn dimmed at the right
    /// of the code band, left of the copy button when the line has it. Where, in the coordinates
    /// of the text container. Nil for a line without one, or with no room for it.
    package func fenceLabel(at lineStart: Int) -> (text: String, rect: NSRect, font: NSFont)? {
        guard let storage = textStorage, let container = textContainers.first, lineStart < storage.length else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: lineStart, length: 0))
        guard line.location == lineStart else { return nil }
        var index = lineStart
        let end = NSMaxRange(line)
        while index < end, !Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).contains(.fenceText) { index += 1 }
        guard index < end else { return nil }
        let fence = text.character(at: index)
        while index < end, text.character(at: index) == fence { index += 1 }
        let info = text.substring(with: NSRange(location: index, length: end - index)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !info.isEmpty else { return nil }
        let glyph = glyphIndexForCharacter(at: lineStart)
        let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        var right = fragment.maxX - container.lineFragmentPadding - CopyButton.margin
        if let block = (storage.delegate as? TextContent)?.codeBlock(at: lineStart), block.range.location == lineStart, block.hasCode {
            right -= CopyButton.side + CopyButton.margin
        }
        let font = NSFont.systemFont(ofSize: Theme.scaled(11))
        let width = ceil((info as NSString).size(withAttributes: [.font: font]).width)
        // Never over the start of the line: a long info string is not drawn.
        let left = fragment.minX + container.lineFragmentPadding + Theme.codeInset
        guard right - width >= left + (right - left) / 2 else { return nil }
        let height = ceil(font.ascender - font.descender + font.leading)
        return (info, NSRect(x: right - width, y: (used.midY - height / 2).rounded(), width: width, height: height), font)
    }

    /// What the revealed line draws by hand: the `…` of a folded address, and markers sliding open,
    /// faded in and cut to the room they have so far.
    private func drawRevealed(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let typesetting = revealed, !typesetting.folded.isEmpty || !typesetting.opening.isEmpty,
              let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let progress = typesetting.opening.isEmpty ? 1 : typesetting.openProgress
        var drawn = Set(typesetting.opening.keys)
        drawn.formUnion(typesetting.folded.map(\.location))
        for character in drawn.sorted() where NSLocationInRange(character, characters) && character < storage.length {
            let glyph = glyphIndexForCharacter(at: character)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = location(forGlyphAt: glyph)
            var attributes = storage.attributes(at: character, effectiveRange: nil)
            let isFold = typesetting.isFoldStart(character)
            let room = (typesetting.opening[character] ?? 0) * (typesetting.opening[character] == nil ? 1 : progress)
            let piece = isFold ? "…" : (storage.string as NSString).substring(with: NSRange(location: character, length: 1))
            let color = (attributes[.foregroundColor] as? NSColor) ?? Theme.dim
            let alpha = typesetting.opening[character] == nil ? 1 : progress
            attributes[.foregroundColor] = color.withAlphaComponent(color.alphaComponent * alpha)
            let x = fragment.minX + location.x + origin.x
            NSGraphicsContext.saveGraphicsState()
            if typesetting.opening[character] != nil {
                NSRect(x: x, y: fragment.minY + origin.y, width: room, height: fragment.height).clip()
            }
            (piece as NSString).draw(with: NSRect(x: x, y: fragment.minY + location.y + origin.y, width: 1000, height: fragment.height),
                                     options: [], attributes: attributes, context: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    package override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
#if canImport(UIKit)
        defer {
            (textStorage?.delegate as? TextContent)?.view?.drawBlockNotes()
            (textStorage?.delegate as? TextContent)?.view?.didDrawText()
        }
#endif
        defer { drawRevealed(forGlyphRange: glyphsToShow, at: origin) }
        guard let storage = textStorage, let container = textContainers.first else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
#if canImport(UIKit)
        if let context=UIGraphicsGetCurrentContext() {
            context.saveGState()
            let clip=context.boundingBoxOfClipPath
            context.clip(to:CGRect(x:origin.x,y:clip.minY,width:container.size.width,height:clip.height))
        }
        defer { UIGraphicsGetCurrentContext()?.restoreGState() }
#endif
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let shaped = Shapes.characters(in: characters, of: storage, revealed: revealed)
        guard !shaped.isEmpty else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        // The glyphs of shaped characters are not drawn; everything else is, in pieces between them.
        var skipped = IndexSet()
        for (index, _) in shaped {
            let glyphs = glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            if glyphs.length > 0 { skipped.insert(integersIn: glyphs.location..<NSMaxRange(glyphs)) }
        }
        var start = glyphsToShow.location
        for glyph in glyphsToShow.location..<NSMaxRange(glyphsToShow) where skipped.contains(glyph) {
            if glyph > start { super.drawGlyphs(forGlyphRange: NSRange(location: start, length: glyph - start), at: origin) }
            start = glyph + 1
        }
        if start < NSMaxRange(glyphsToShow) {
            super.drawGlyphs(forGlyphRange: NSRange(location: start, length: NSMaxRange(glyphsToShow) - start), at: origin)
        }
        // Then the shapes. The three characters of a box make one box.
        var index = 0
        while index < shaped.count {
            let (character, kind) = shaped[index]
            var last = character
            if kind.isBox {
                while index + 1 < shaped.count, shaped[index + 1].index == last + 1, shaped[index + 1].kind == kind {
                    index += 1
                    last += 1
                }
            }
            index += 1
            let glyphs = glyphRange(forCharacterRange: NSRange(location: character, length: last - character + 1), actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let rect = boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            // The top of the text's own line, under any room above it (an item that follows another).
            let top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY + origin.y
            switch kind {
            case .bullet(let level): Shapes.drawBullet(level: level, in: rect, lineTop: top)
            case .box(let done): Shapes.drawBox(done: done, over: rect, lineTop: top)
            case .typedBox:
                // Its `[`, what is in it and its `]`, on the baseline of the `]`.
                let close = glyphIndexForCharacter(at: last)
                let baseline = lineFragmentRect(forGlyphAt: close, effectiveRange: nil).minY + location(forGlyphAt: close).y + origin.y
                let typed = (storage.string as NSString).substring(with: NSRange(location: last - 2, length: 3))
                Shapes.drawTypedBox(typed, font: storage.attribute(.font, at: last, effectiveRange: nil) as? NSFont ?? Theme.mono,
                                    over: rect, baseline: baseline)
            case .quoteBar:
                // From the top of the source line's first drawn line to the bottom of its last.
                let text = storage.string as NSString
                let line = glyphRange(forCharacterRange: text.lineRange(for: NSRange(location: character, length: 0)),
                                      actualCharacterRange: nil)
                guard line.length > 0 else { break }
                let first = lineFragmentRect(forGlyphAt: line.location, effectiveRange: nil)
                let last = lineFragmentRect(forGlyphAt: NSMaxRange(line) - 1, effectiveRange: nil)
                // It meets the bar of the same quote on the line above and on the line below.
                let source = text.lineRange(for: NSRange(location: character, length: 0))
                let depth = quoteBars(before: character + 1, from: source.location, in: storage)
                let above = source.location > 0 ? text.lineRange(for: NSRange(location: source.location - 1, length: 0)) : nil
                let below = NSMaxRange(source) < text.length ? text.lineRange(for: NSRange(location: NSMaxRange(source), length: 0)) : nil
                Shapes.drawQuoteBar(over: rect, top: first.minY + origin.y, bottom: last.maxY + origin.y,
                                    roundTop: above.map { !drawsQuoteBar(depth, on: $0, in: storage) } ?? true,
                                    roundBottom: below.map { !drawsQuoteBar(depth, on: $0, in: storage) } ?? true)
            case .note:
                // Anchor the note mark to the top of the text, below any extra space above the line.
                let textTop = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY + origin.y
#if os(macOS)
                (firstTextView as? EditorTextView)?.noteMarks.drawTextMark(character, over: rect, lineTop: textTop)
#else
                (textStorage?.delegate as? TextContent)?.view?.drawNoteMark(over:rect,lineTop:textTop)
#endif
            case .rule:
                // Once for the line, across the column from where its first character is.
                if index > 1, shaped[index - 2].kind == .rule, shaped[index - 2].index == character - 1 { break }
                let used = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let left = (used.minX + location(forGlyphAt: glyphs.location).x + origin.x).rounded()
                let right = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).maxX - container.lineFragmentPadding + origin.x
                Shapes.lineColor.setFill()
                NSRect(x: left, y: (used.midY + origin.y - 0.5).rounded(), width: max(right - left, 0), height: 1)
                    .fill(using: .sourceOver)
            case .fence:
#if canImport(UIKit)
                break // Phone reading bands omit the fence's language label.
#else
                // Its language, once for the line.
                guard let label = fenceLabel(at: character) else { break }
                (label.text as NSString).draw(at: NSPoint(x: label.rect.minX + origin.x, y: label.rect.minY + origin.y),
                                              withAttributes: [.font: label.font, .foregroundColor: Theme.fenceLabel])
#endif
            case .gridPipe, .gridRule: break // drawn with the background
            }
        }
    }

    /// How many `>` of quotes there are on a line from its start up to `end`.
    private func quoteBars(before end: Int, from start: Int, in storage: NSTextStorage) -> Int {
        let text = storage.string as NSString
        var count = 0, index = start
        while index < end {
            let unit = text.character(at: index)
            if Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).contains(.quoteMark) {
                count += 1
            } else if unit != 32 && unit != 9 {
                break
            }
            index += 1
        }
        return count
    }

    /// Whether a line draws the bar of the `depth`-th quote around it: it has that many `>` and is not revealed.
    private func drawsQuoteBar(_ depth: Int, on line: NSRange, in storage: NSTextStorage) -> Bool {
        guard depth > 0, revealed?.revealed.map({ NSLocationInRange(line.location, $0) }) != true else { return false }
        return quoteBars(before: NSMaxRange(line), from: line.location, in: storage) >= depth
    }

    /// Behind inline code, a faint band the height of the line, from its first character to its
    /// last on each drawn line it covers. Its markers, shown or not, have none.
    private func drawCodeBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        Theme.codeBackground.setFill()
        storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, range, _ in
            let style = Style.of(value)
            guard style.contains(.code), !style.contains(.marker) else { return }
            fillBands(behind: range, at: origin)
        }
    }

    /// Behind the words a note is about, a soft amber band, whole across the bold or the code in them.
    private func drawNotedWords(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        var words: [NSRange] = []
        storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, range, _ in
            guard Style.of(value).contains(.noted) else { return }
            if let last = words.last, NSMaxRange(last) == range.location { words[words.count - 1].length += range.length } else { words.append(range) }
        }
        guard !words.isEmpty else { return }
        Theme.noteTint.setFill()
        for range in words { fillBands(behind: range, at: origin, toLastWord: true) }
    }

    /// A rounded band behind these characters on each drawn line they are on, where that line wraps up
    /// to its edge or to its last word.
    private func fillBands(behind range: NSRange, at origin: NSPoint, toLastWord: Bool = false) {
        guard let container = textContainers.first, let text = textStorage?.string as NSString? else { return }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        // The height of the text: a drawn line with room above or below it (a heading, a row
        // of a grid) has that room outside its used part.
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, fragmentGlyphs, _ in
            var part = NSIntersectionRange(glyphs, fragmentGlyphs)
            if toLastWord, NSMaxRange(part) == NSMaxRange(fragmentGlyphs) {
                while part.length > 0, [32, 9, 10, 13].contains(text.character(at: self.characterIndexForGlyph(at: NSMaxRange(part) - 1))) { part.length -= 1 }
            }
            guard part.length > 0 else { return }
            var bounds = self.boundingRect(forGlyphRange: part, in: container)
            guard bounds.width > 0 else { return }
#if os(macOS)
            // The bounds grow with a letter drawn thicker, or far past its own place: the band stays on the characters.
            if Theme.reachesOut {
                let drawn = (part.location..<NSMaxRange(part)).filter { !self.propertyForGlyph(at: $0).contains(.null) }
                if let first = drawn.first, let last = drawn.last {
                    let left = max(bounds.minX, fragment.minX + self.location(forGlyphAt: first).x)
                    let right = min(bounds.maxX, fragment.minX + self.location(forGlyphAt: last).x + self.glyphAdvance(at: last))
                    if right > left { (bounds.origin.x, bounds.size.width) = (left, right - left) }
                }
            }
#endif
            let band = NSRect(x: bounds.minX + origin.x, y: used.minY + origin.y, width: bounds.width, height: used.height)
            NSBezierPath(roundedRect: band.insetBy(dx: 0, dy: 1), xRadius: 3, yRadius: 3).fill()
        }
    }

#if os(macOS)
    /// The selection is drawn as in a window in front: the editor in a terminal pane has none.
    package var selectsAsInFront = false

    /// A selection on a wrapped line of a table row's last cell starts where that line's text
    /// does: the text system fills a wrapped line from its left edge, under the cells before it.
    package override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                                  forCharacterRange charRange: NSRange, color: NSColor) {
        // AppKit dims the selection of a window that is not in front.
        var color = color
        if selectsAsInFront, color == .unemphasizedSelectedContentBackgroundColor {
            color = .selectedTextBackgroundColor
            color.setFill()
        }
        guard rectCount > 0, let storage = textStorage, let container = textContainers.first,
              (storage.delegate as? TextContent)?.tables.isEmpty == false else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let text = storage.string as NSString
        let origin = firstTextView?.textContainerOrigin ?? .zero
        var rects = Array(UnsafeBufferPointer(start: rectArray, count: rectCount))
        for index in rects.indices {
            let rect = rects[index]
            let point = NSPoint(x: rect.midX - origin.x, y: rect.midY - origin.y)
            // Without laying out what is above it, in a large text: the page would move while it is drawn.
            let glyph = glyphRange(forBoundingRectWithoutAdditionalLayout: NSRect(x: point.x, y: point.y, width: 1, height: 1), in: container).location
            guard glyph < numberOfGlyphs else { continue }
            var line = NSRange(location: 0, length: 0)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            let character = characterIndexForGlyph(at: line.location)
            // A wrapped line, not the first, of a row whose last cell wraps (its wrapped lines are indented).
            guard fragment.minY <= point.y, point.y < fragment.maxY, character < storage.length,
                  storage.attribute(.plainTableRow, at: character, effectiveRange: nil) != nil,
                  (storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0 > 0,
                  text.paragraphRange(for: NSRange(location: character, length: 0)).location < character else { continue }
            let left = fragment.minX + location(forGlyphAt: line.location).x + origin.x
            if rect.minX < left - 0.5 {
                rects[index] = NSRect(x: left, y: rect.minY, width: max(rect.maxX - left, 0), height: rect.height)
            }
        }
        rects.withUnsafeBufferPointer { buffer in
            super.fillBackgroundRectArray(buffer.baseAddress!, count: rectCount, forCharacterRange: charRange, color: color)
        }
    }
#endif

    package override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        // The rows of each grid that are being drawn, and where their lines go.
        var grids: [(lines: (verticals: [CGFloat], left: CGFloat, right: CGFloat), count: Int,
                     rows: [(index: Int, top: CGFloat, bottom: CGFloat, card: CGFloat)])] = []
        if let storage = textStorage, let content = storage.delegate as? TextContent {
#if canImport(UIKit)
            let tableGrids=content.phoneGrids
#else
            let tableGrids=content.grids
#endif
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            for grid in tableGrids {
                guard let first = grid.rows.first, let last = grid.rows.last, first.location <= NSMaxRange(characters),
                      NSMaxRange(last) > characters.location else { continue }
                let rows = rows(of: grid, meeting: characters)
                guard !rows.isEmpty else { continue }
                let lines = lines(of: grid)
                // Under a row whose change is in focus is the room of the review bar: the grid stops
                // above it and starts again under it. Not when a conflict's box hangs there too.
                func card(_ index: Int) -> CGFloat {
#if os(macOS)
                    guard let view = firstTextView as? EditorTextView, let marks = view.changeMarks, let container = textContainers.first,
                          (view.conflictBoxes?.room(for: grid.rows[index], width: ConflictBoxes.columnWidth(container)) ?? 0) == 0 else { return 0 }
                    return marks.cardRoom(for: grid.rows[index], in: container)
#else
                    return 0
#endif
                }
                grids.append((lines, grid.rows.count, rows.map { ($0.index, $0.top, $0.bottom, card($0.index)) }))
                // The header row on a faint band.
                if let header = rows.first(where: { $0.index == 0 }) {
                    Shapes.headerColor.setFill()
                    NSRect(x: lines.left + origin.x, y: header.top + origin.y,
                           width: lines.right - lines.left, height: header.bottom - header.top - card(0)).fill(using: .sourceOver)
                }
            }
        }
        if let storage = textStorage, let container = textContainers.first {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            // One fill per line, however many style runs the line holds, and whether the block
            // starts or stops on it.
            var lines: [CGFloat: (rect: NSRect, top: Bool, bottom: Bool)] = [:]
            let codeBlock = Style.codeBlock.rawValue
            func isCode(_ index: Int) -> Bool {
                index >= 0 && index < storage.length
                    && Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).rawValue & codeBlock != 0
            }
            storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, range, _ in
                guard Style.of(value).contains(.codeBlock) else { return }
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, fragment, _ in
                    let line = self.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
                    lines[rect.minY] = (rect, !isCode(line.location - 1), !isCode(NSMaxRange(line)))
                }
            }
            // From the left edge of the text to its right edge, the column's, with round corners
            // where the block starts and stops. Lines next to each other make one band.
            Theme.codeBlockBackground.setFill()
            let padding = container.lineFragmentPadding
            var bands: [(rect: NSRect, top: Bool, bottom: Bool)] = []
            for line in lines.values.sorted(by: { $0.rect.minY < $1.rect.minY }) {
                let rect = NSRect(x: line.rect.minX + origin.x + padding, y: line.rect.minY + origin.y,
                                  width: line.rect.width - 2 * padding, height: line.rect.height)
                if let last = bands.last, !last.bottom, abs(last.rect.maxY - rect.minY) < 0.5, last.rect.minX == rect.minX,
                   last.rect.width == rect.width {
                    bands[bands.count - 1] = (last.rect.union(rect), last.top, line.bottom)
                } else {
                    bands.append((rect, line.top, line.bottom))
                }
            }
            let radius = Shapes.bandRadius
            for band in bands {
                // A band cut by the edge of what is drawn goes on past it, square: the round corner is
                // drawn only where the block really starts or stops, and the band is filled once.
                NSGraphicsContext.saveGraphicsState()
                band.rect.clip()
                let whole = NSRect(x: band.rect.minX, y: band.rect.minY - (band.top ? 0 : radius), width: band.rect.width,
                                   height: band.rect.height + (band.top ? 0 : radius) + (band.bottom ? 0 : radius))
                NSBezierPath(roundedRect: whole, xRadius: radius, yRadius: radius).fill()
#if os(macOS)
                if Theme.inPane {
                    Theme.line.setStroke()
                    NSBezierPath(roundedRect: whole.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5).stroke()
                }
#endif
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        drawCodeBackground(forGlyphRange: glyphsToShow, at: origin)
        drawNotedWords(forGlyphRange: glyphsToShow, at: origin)
#if os(macOS)
        (firstTextView as? EditorTextView)?.changeMarks?.draw(glyphs: glyphsToShow, at: origin, in: self)
        (firstTextView as? EditorTextView)?.conflictBoxes?.drawUnderlines(glyphs: glyphsToShow, at: origin, in: self)
#endif
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        // The lines of each grid, row by row: between its columns, around it, and above each row
        // and under the last.
        Shapes.lineColor.setFill()
        for grid in grids {
            let left = (grid.lines.left + origin.x - 0.5).rounded(), right = (grid.lines.right + origin.x - 0.5).rounded() + 1
            for row in grid.rows {
#if canImport(UIKit)
                if row.index == 1,abs(row.bottom-row.top) < 0.5 { continue }
#endif
                let top = row.top + origin.y, bottom = row.bottom + origin.y - row.card
                for x in grid.lines.verticals {
                    NSRect(x: (x + origin.x - 0.5).rounded(), y: top, width: 1, height: bottom - top).fill(using: .sourceOver)
                }
                var edges = [top]
                if row.index == grid.count - 1 || row.card > 0 { edges.append(bottom) }
                for y in edges {
                    NSRect(x: left, y: (y - 0.5).rounded(), width: right - left, height: 1).fill(using: .sourceOver)
                }
            }
        }
    }
}

