#if os(macOS)
import AppKit

/// Lays out a row of a wrapped table (`TableLayout.WrappedRow`) one piece at a time, each in its
/// own column: what comes before the row, each cell, each pipe. Every piece starts at the row's
/// top, wraps inside its column with AppKit's own shaping and line breaking, and the row ends
/// under its tallest cell. The glyphs stay those of the source line: nothing is added to the text.
/// Any other paragraph is laid out as AppKit does.
final class TableTypesetter: NSATSTypesetter {
    private var cell: TableLayout.Cell?
    private var thinRule = false

    override var currentParagraphStyle: NSParagraphStyle? {
        guard cell != nil else { return super.currentParagraphStyle }
        return Theme.paragraph()
    }

    override func getLineFragmentRect(_ fragment: NSRectPointer?, usedRect: NSRectPointer?,
                                      remaining remainingRect: NSRectPointer?, forStartingGlyphAt startingGlyphIndex: Int,
                                      proposedRect: NSRect, lineSpacing: CGFloat,
                                      paragraphSpacingBefore: CGFloat, paragraphSpacingAfter: CGFloat) {
        guard let cell else {
            super.getLineFragmentRect(fragment, usedRect: usedRect, remaining: remainingRect,
                                      forStartingGlyphAt: startingGlyphIndex, proposedRect: proposedRect,
                                      lineSpacing: lineSpacing, paragraphSpacingBefore: paragraphSpacingBefore,
                                      paragraphSpacingAfter: paragraphSpacingAfter)
            return
        }
        // A cell has its own margins, not the container's: positions are from the left margin of
        // the text, which is the container's padding and the column's left edge.
        let container = currentTextContainer
        let margin = (container?.lineFragmentPadding ?? 0) + ((container as? ColumnContainer)?.columnLeft ?? 0)
        let first = layoutManager?.glyphIndexForCharacter(at: cell.range.location) ?? startingGlyphIndex
        let inset = startingGlyphIndex > first ? cell.wrapInset : 0
        let rect = NSRect(x: cell.left + margin + inset, y: proposedRect.minY,
                          width: max(1, cell.width - inset), height: thinRule ? Shapes.ruleHeight : Theme.lineHeight)
        fragment?.pointee = rect
        usedRect?.pointee = rect
        remainingRect?.pointee = .zero
    }

    /// The blanks at the start of a cell stay on its first line.
    override func shouldBreakLine(byWordBeforeCharacterAt charIndex: Int) -> Bool {
        if let cell, cell.content, charIndex > cell.range.location,
           charIndex <= cell.range.location + cell.leadingLength { return false }
        return super.shouldBreakLine(byWordBeforeCharacterAt: charIndex)
    }

    /// Right-to-left letters (Hebrew to N'Ko, Syriac, Thaana, Arabic presentation forms, and the
    /// supplementary right-to-left blocks) or a bidi control. Anything else lays out left to right.
    static func mayChangeDirection(_ text: NSString, in range: NSRange) -> Bool {
        for index in range.location..<NSMaxRange(range) {
            switch text.character(at: index) {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
                 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069,
                 0xD802, 0xD803, 0xD83A, 0xD83B: return true
            default: continue
            }
        }
        return false
    }

    override func layoutParagraph(at origin: NSPointPointer) -> Int {
        guard let layout = layoutManager, let storage = layout.textStorage,
              let content = storage.delegate as? TextContent,
              let row = content.wrappedRow(at: paragraphCharacterRange.location),
              NSMaxRange(row.line) <= storage.length else { return super.layoutParagraph(at: origin) }
        let paragraphCharacters = paragraphCharacterRange
        let separatorCharacters = paragraphSeparatorCharacterRange
        let top = origin.pointee.y
        let typesetting = layout.delegate as? Typesetting
        let revealed = typesetting?.revealed
        thinRule = row.rule && !(revealed.map { NSLocationInRange(row.line.location, $0) } ?? false)
        let padding = row.rule ? 0 : Theme.tableRowPadding
        var bottom = top
        var laidOut: [(range: NSRange, rect: NSRect, used: NSRect)] = []
        let text = storage.string as NSString
        let originalPadding = lineFragmentPadding
        let originalBidi = bidiProcessingEnabled
        lineFragmentPadding = 0
        typesetting?.layingOutCells = true
        defer {
            typesetting?.layingOutCells = false
            lineFragmentPadding = originalPadding
            bidiProcessingEnabled = originalBidi
            cell = nil
            thinRule = false
            let whole = layout.glyphRange(forCharacterRange: paragraphCharacters, actualCharacterRange: nil)
            let separator = layout.glyphRange(forCharacterRange: separatorCharacters, actualCharacterRange: nil)
            setParagraphGlyphRange(whole, separatorGlyphRange: separator)
        }
        for part in row.cells {
            let glyphs = layout.glyphRange(forCharacterRange: part.range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            cell = part
            // On a piece of a paragraph AppKit resolves bidi levels against the whole storage, which
            // grows with the document. Left-to-right text has nothing to resolve: only pay for it
            // where a character could change direction.
            bidiProcessingEnabled = originalBidi && Self.mayChangeDirection(text, in: part.range)
            // The last piece holds the line ending, as the paragraph's separator. Each other piece is
            // laid out as a paragraph of its own, without a character added to the text.
            let separator = layout.glyphRange(forCharacterRange: separatorCharacters, actualCharacterRange: nil)
            let tail = NSIntersectionRange(glyphs, separator)
            let body = NSRange(location: glyphs.location, length: glyphs.length - tail.length)
            setParagraphGlyphRange(body, separatorGlyphRange: tail.length > 0 ? tail : NSRange(location: NSMaxRange(body), length: 0))
            var point = NSPoint(x: part.left, y: top + padding)
            _ = super.layoutParagraph(at: &point)
            bottom = max(bottom, point.y)
            // Shaping can add glyphs (not characters), notably in Arabic fallback fonts: ranges are
            // asked for again after each piece.
            let shaped = layout.glyphRange(forCharacterRange: part.range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: shaped) { rect, used, _, fragment, _ in
                laidOut.append((fragment, rect, used))
            }
        }
        // The box of a conflict on this row hangs under the whole row, not under the cell its line
        // ending is in: its room comes after the tallest cell.
        var room: CGFloat = 0
        if let conflicts = typesetting?.conflicts, !conflicts.conflicts.isEmpty, let container = currentTextContainer {
            room = conflicts.room(for: row.line, width: ConflictBoxes.columnWidth(container))
        }
        // So does the review bar of the change in focus.
        if let container = currentTextContainer, let marks = (layout.firstTextView as? EditorTextView)?.changeMarks {
            room += marks.cardRoom(for: row.line, in: container)
        }
        let rowBottom = (thinRule ? top + Shapes.ruleHeight : bottom + padding) + room
        if thinRule {
            // The --- row is one thin line, however many dashes it has.
            for piece in laidOut {
                var rect = piece.rect, used = piece.used
                rect.origin.y = top; rect.size.height = Shapes.ruleHeight
                used.origin.y = top; used.size.height = Shapes.ruleHeight
                layout.setLineFragmentRect(rect, forGlyphRange: piece.range, usedRect: used)
            }
        }
        if let last = laidOut.last {
            // AppKit starts the next paragraph under the last line laid out: that line, the one of
            // the line ending, reaches the bottom of the row. Its used part keeps the text's height.
            var rect = last.rect, used = last.used
            if thinRule { rect.origin.y = top; used.origin.y = top; used.size.height = Shapes.ruleHeight }
            rect.size.height = max(thinRule ? Shapes.ruleHeight : rect.height, rowBottom - rect.minY)
            layout.setLineFragmentRect(rect, forGlyphRange: last.range, usedRect: used)
        }
        origin.pointee = NSPoint(x: 0, y: rowBottom)
        let whole = layout.glyphRange(forCharacterRange: paragraphCharacters, actualCharacterRange: nil)
        let separator = layout.glyphRange(forCharacterRange: separatorCharacters, actualCharacterRange: nil)
        return max(NSMaxRange(whole), NSMaxRange(separator))
    }
}

#endif

#if canImport(UIKit)
import UIKit

/// The UIKit fallback uses small cell layouts for shaping, then gives their geometry to the
/// document's layout manager. Source offsets stay in one storage, including pipes and line ends.
final class PhoneTableLayout {
    private weak var layout: EditorLayoutManager?
    private var arranging = false
    private var lastKey = ""
    private struct Line {
        let row: Int
        let column: Int
        let range: NSRange
        let rect: CGRect
        let stops: [(offset: Int, x: CGFloat)]
    }
    private var lines: [Line] = []
    private(set) var documentBottom: CGFloat = 0
    func invalidate() { lastKey = "" }
    func reset() { lastKey="";lines=[];documentBottom=0 }

    func vertical(from offset: Int, down: Bool, count: Int) -> Int? {
        arrange()
        guard var current=lines.firstIndex(where: { NSLocationInRange(offset,$0.range) }) else { return nil }
        let x=lines[current].stops.min(by: { abs($0.offset-offset) < abs($1.offset-offset) })?.x ?? lines[current].rect.minX
        var result=offset
        for _ in 0..<count {
            let line=lines[current]
            let candidates=lines.indices.filter { lines[$0].column == line.column && (down ? lines[$0].rect.minY > line.rect.minY+1 : lines[$0].rect.minY < line.rect.minY-1) }
            guard let next=candidates.min(by: { abs(lines[$0].rect.minY-line.rect.minY) < abs(lines[$1].rect.minY-line.rect.minY) }) else { return nil }
            current=next
            result=lines[next].stops.min(by: { abs($0.x-x) < abs($1.x-x) })?.offset ?? lines[next].range.location
        }
        return result
    }
    init(layout: EditorLayoutManager) { self.layout = layout }

    func arrange() {
        guard !arranging, let layout, let storage=layout.textStorage,
              let content=storage.delegate as? TextContent,
              content.isStyled || content.view?.hasMarkedText() == true,
              let container=layout.textContainers.first else { return }
        guard content.hasWrappedRows else { reset();return }
        let reveal=(layout.delegate as? Typesetting)?.revealed
        let key="\(content.generation):\(content.isStyled):\(container.size.width):\(String(describing:reveal))"
        guard key != lastKey else { return }
        arranging=true
        defer { arranging=false }
        lastKey=key
        struct Fragment { let glyphs: NSRange; let chars: NSRange; var rect: CGRect; var used: CGRect }
        // A partial native relayout must not mix fresh fragments with geometry we moved last time.
        documentBottom=0
        layout.invalidateLayout(forCharacterRange:NSRange(location:0,length:storage.length),actualCharacterRange:nil)
        layout.ensureLayout(for:container)
        var original: [Fragment]=[]
        layout.enumerateLineFragments(forGlyphRange:NSRange(location:0,length:layout.numberOfGlyphs)) { rect,used,_,glyphs,_ in
            original.append(Fragment(glyphs:glyphs,chars:layout.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil),rect:rect,used:used))
        }
        lines=[]; documentBottom=0
        var seen=Set<Int>(), shift:CGFloat=0
        let text=storage.string as NSString
        for fragment in original {
            let line=text.lineRange(for:NSRange(location:min(fragment.chars.location,max(0,text.length-1)),length:0))
            guard let row=content.wrappedRow(at:line.location) else {
                if shift != 0 {
                    layout.setLineFragmentRect(fragment.rect.offsetBy(dx:0,dy:shift),forGlyphRange:fragment.glyphs,usedRect:fragment.used.offsetBy(dx:0,dy:shift))
                }
                documentBottom=max(documentBottom,fragment.rect.maxY+shift)
                continue
            }
            guard seen.insert(row.line.location).inserted else { continue }
            let rowFragments=original.filter { NSIntersectionRange($0.chars,row.line).length > 0 }
            guard let top=rowFragments.map(\.rect.minY).min(),let oldBottom=rowFragments.map(\.rect.maxY).max() else { continue }
            let y=top+shift
            var bottom=y
            let padding=row.rule ? 0 : Theme.tableRowPadding
            for (column,cell) in row.cells.enumerated() {
                guard cell.range.length > 0 else { continue }
                let piece=NSMutableAttributedString(attributedString:storage.attributedSubstring(from:cell.range))
                piece.removeAttribute(.kern,range:NSRange(location:0,length:piece.length))
                let paragraph=Theme.paragraph(headIndent:cell.wrapInset).mutableCopy() as! NSMutableParagraphStyle
                paragraph.minimumLineHeight=Theme.scaled(20);paragraph.maximumLineHeight=Theme.scaled(20)
                piece.addAttribute(.paragraphStyle,value:paragraph,range:NSRange(location:0,length:piece.length))
                let backing=NSTextStorage(attributedString:piece), cellLayout=NSLayoutManager(), cellContainer=NSTextContainer(size:CGSize(width:max(1,cell.width),height:CGFloat.greatestFiniteMagnitude)), delegate=Typesetting()
                if reveal.map({ NSIntersectionRange($0,row.line).length > 0 }) == true { delegate.revealed=NSRange(location:0,length:piece.length) }
                delegate.layingOutCells=true
                cellContainer.lineFragmentPadding=0
                cellLayout.delegate=delegate;cellLayout.addTextContainer(cellContainer);backing.addLayoutManager(cellLayout)
                cellLayout.ensureLayout(for:cellContainer)
                let cellX=cell.left+container.lineFragmentPadding
                cellLayout.enumerateLineFragments(forGlyphRange:NSRange(location:0,length:cellLayout.numberOfGlyphs)) { rect,used,_,glyphs,_ in
                    let chars=cellLayout.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
                    let source=NSRange(location:cell.range.location+chars.location,length:chars.length)
                    let master=layout.glyphRange(forCharacterRange:source,actualCharacterRange:nil)
                    guard master.length > 0 else { return }
                    let height=row.rule ? Shapes.ruleHeight : rect.height
                    let box=CGRect(x:cellX,y:y+padding+rect.minY,width:cell.width,height:height)
                    let ink=CGRect(x:cellX+used.minX,y:y+padding+used.minY,width:used.width,height:height)
                    // Placing a glyph clears its "not shown" flag, which UIKit's own layout gives a
                    // hidden marker and a line ending. Without it UIKit draws them, as striped boxes.
                    let hidden=(master.location..<NSMaxRange(master)).filter { layout.notShownAttribute(forGlyphAt:$0) }
                    layout.setTextContainer(container,forGlyphRange:master)
                    layout.setLineFragmentRect(box,forGlyphRange:master,usedRect:ink)
                    for local in glyphs.location..<NSMaxRange(glyphs) {
                        let character=cell.range.location+cellLayout.characterIndexForGlyph(at:local)
                        let target=layout.glyphIndexForCharacter(at:character)
                        layout.setLocation(cellLayout.location(forGlyphAt:local),forStartOfGlyphRange:NSRange(location:target,length:1))
                    }
                    for glyph in hidden { layout.setNotShownAttribute(true,forGlyphAt:glyph) }
                    if cell.content && !row.rule {
                        var stops: [(offset: Int, x: CGFloat)] = []
                        var at=chars.location
                        let string=piece.string as NSString
                        while at < NSMaxRange(chars) {
                            let glyph=cellLayout.glyphIndexForCharacter(at:at)
                            stops.append((cell.range.location+at,cellX+cellLayout.location(forGlyphAt:glyph).x))
                            at=NSMaxRange(string.rangeOfComposedCharacterSequence(at:at))
                        }
                        self.lines.append(Line(row:row.line.location,column:column,range:source,rect:box,stops:stops))
                    }
                    bottom=max(bottom,box.maxY)
                }
            }
            bottom += (layout.delegate as? Typesetting)?.phoneConflictRoom?(row.line,container.size.width-2*container.lineFragmentPadding) ?? 0
            bottom += padding
            documentBottom=max(documentBottom,bottom)
            let last=layout.glyphRange(forCharacterRange:NSRange(location:NSMaxRange(row.line)-1,length:1),actualCharacterRange:nil)
            if last.length > 0 {
                let rect=layout.lineFragmentRect(forGlyphAt:last.location,effectiveRange:nil)
                let used=layout.lineFragmentUsedRect(forGlyphAt:last.location,effectiveRange:nil)
                layout.setLineFragmentRect(CGRect(x:rect.minX,y:rect.minY,width:rect.width,height:max(rect.height,bottom-rect.minY)),forGlyphRange:last,usedRect:used)
            }
            shift += bottom-y-(oldBottom-top)
        }
    }
}
#endif
