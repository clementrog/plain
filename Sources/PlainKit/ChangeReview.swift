#if os(macOS)
import AppKit

/// Going through an agent's changes one at a time, as in Rex. At first every change has only its
/// quiet marks. ⌥⌘G, a click on a change's bar or a row of the list opens the review bar under one
/// change: that change is in focus, its new words on a soft green fill and the words they replaced
/// struck through before them, and the bar says who changed it and offers Keep (↩) and Put back
/// (⌫). Keep makes that change seen: the baseline takes its text. Put back gives the text what was
/// there, one undo step. Typing, a click in the text or Esc closes the bar.
///
/// A change here is one run of new words with the words it replaced, finer than a block (a run of
/// lines, one bar in the margin): a line can hold two changes. The old words are drawn in room the
/// layout leaves on one character, never put in the text.
extension ChangeMarks {
    /// One change to review: a run of words that replaced others, or was added, or text removed.
    package struct Hunk: Equatable {
        /// What it covers in the text now, line ends included; empty where text was only removed.
        package var range: NSRange
        /// What was there; nil where text was only added.
        package var old: String?
        /// Its new words, tinted, line ends left out.
        package var added: [NSRange]
        /// The block it is part of.
        package var block: Int

        var reach: NSRange { range }
    }

    /// The room of the old words of the change in focus, on one character next to it.
    struct Room: Equatable {
        /// The character given the room: just before the change, or its first one.
        var character: Int
        /// True when the character is before the change: the old words follow it.
        var before: Bool
        /// The old words, on one line, cut short when long.
        var old: String
        var oldWidth: CGFloat
        /// The width of the character itself, drawn in its room.
        var advance: CGFloat
        /// The whole room: the character, the old words on their fill, the gap to the new words.
        var width: CGFloat
    }

    // MARK: The changes

    /// The changes, in order: each edit the diff found, exactly, with its new words. An edit of
    /// only spaces or tabs on both sides counts only if the diff marked it as a YAML indent.
    package var hunks: [Hunk] {
        if let hunkCache { return hunkCache }
        let text = (view?.textStorage?.string ?? "") as NSString
        func blank(_ string: String) -> Bool { string.utf16.allSatisfy { $0 == 32 || $0 == 9 } }
        var result: [Hunk] = []
        for (index, block) in blocks.enumerated() {
            // Both lists are in the order of the text: one pass over both.
            var next = 0
            var parts: [Hunk] = []
            for edit in block.edits {
                while next < block.added.count, block.added[next].location < edit.range.location { next += 1 }
                var added: [NSRange] = []
                while next < block.added.count, NSMaxRange(block.added[next]) <= NSMaxRange(edit.range), edit.range.length > 0 {
                    added.append(block.added[next])
                    next += 1
                }
                guard NSMaxRange(edit.range) <= text.length else { continue }
                let new = text.substring(with: edit.range)
                if blank(edit.text), blank(new), added.isEmpty, !block.removed.contains(edit) { continue }
                parts.append(Hunk(range: edit.range, old: edit.text.isEmpty ? nil : edit.text, added: added, block: index))
            }
            // A change with no edit of its own left: the whole block.
            if parts.isEmpty { parts = [Hunk(range: block.lines, old: oldText(of: index), added: block.added, block: index)] }
            result += parts
        }
        hunkCache = result
        return result
    }

    /// Where a block's lines start in the baseline. Exact only once the changes were found.
    private func oldStart(of index: Int) -> Int? {
        guard blocks.indices.contains(index) else { return nil }
        var shift = 0
        for block in blocks[..<index] { shift += block.oldLength - block.lines.length }
        let start = blocks[index].lines.location + shift
        guard start >= 0, start + blocks[index].oldLength <= baselineUnitCount else { return nil }
        return start
    }

    private func oldText(of index: Int) -> String? {
        guard let start = oldStart(of: index) else { return nil }
        return String(decoding: baselineSlice(start, blocks[index].oldLength), as: UTF16.self)
    }

    /// Lines added and lines removed, as `git diff --numstat` counts them: each line of a change in
    /// the text now, each line it replaced.
    package var lineCounts: (added: Int, removed: Int) {
        guard let storage = view?.textStorage else { return (0, 0) }
        let text = storage.string as NSString
        func count<C: Collection>(_ units: C) -> Int where C.Element == UInt16 {
            guard let last = units.reversed().first else { return 0 }
            return units.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (last == 10 ? 0 : 1)
        }
        var added = 0, removed = 0
        for (index, block) in blocks.enumerated() {
            if NSMaxRange(block.lines) <= text.length {
                var units = [UInt16](repeating: 0, count: block.lines.length)
                text.getCharacters(&units, range: block.lines)
                added += count(units)
            }
            if let start = oldStart(of: index) { removed += count(baselineSlice(start, block.oldLength)) }
        }
        return (added, removed)
    }

    // MARK: Focus

    /// The change in focus, while the bar is open: the one ⌥⌘G, a click on a bar, a row of the
    /// list, Keep or Put back moved to. Nil with the bar closed, or no change.
    package var focusIndex: Int? {
        guard cardActive else { return nil }
        let all = hunks
        guard !all.isEmpty else { return nil }
        guard let at = focusAt else { return 0 }
        guard let first = all.firstIndex(where: { NSMaxRange($0.range) > at || $0.range.location >= at }) else { return 0 }
        // Of those that start right there, the one chosen.
        guard all[first].range.location == at else { return first }
        var index = first, tie = focusTie
        while tie > 0, index + 1 < all.count, all[index + 1].range.location == at {
            index += 1
            tie -= 1
        }
        return index
    }

    /// Puts a change in focus, the caret at its start, scrolled into view with its bar. With
    /// `activate`, the bar opens: ↩ ⌫ ↑ ↓ are its keys until the user types, clicks in the text or
    /// presses Esc. Without, the bar is closed and only the caret moves.
    package func focus(_ index: Int, activate: Bool) {
        guard let view, hunks.indices.contains(index) else { return }
        // The host's review panel is open: it shows the change, the bar stays closed.
        if activate, let onPanelFocus { return onPanelFocus(hunks[index].block) }
        let hunk = hunks[index]
        focusAt = hunk.range.location
        focusTie = hunks[..<index].reversed().prefix { $0.range.location == hunk.range.location }.count
        // The caret first: a selection moved by anyone else takes the keys from the card.
        cardActive = false
        view.arm(caret: hunk.range.location)
        cardActive = activate
        reviewChanged()
        view.scrollRangeToVisible(hunk.range.length > 0 ? hunk.range : NSRange(location: hunk.range.location, length: 0))
        view.scrollRangeToVisible(NSRange(location: hunk.range.location, length: 0))
        // Placed once its change is on screen, then in view with it. Under the last line of a
        // long change, it is out of sight: its line is brought into view first.
        placeCard()
        if let card, !card.isHidden, card.frame.minY <= -10_000, let line = cardLine, line < (view.textStorage?.length ?? 0) {
            view.scrollRangeToVisible(NSRange(location: line, length: 0))
            placeCard()
        }
        if let card, !card.isHidden, card.frame.minY > -10_000 { view.scrollToVisible(card.frame.insetBy(dx: 0, dy: -8)) }
    }

    /// Closes the bar: the keys are the text's again, and no change is in focus.
    package func close() {
        guard cardActive, !holdOpen else { return }
        cardActive = false
        card?.active = false
        reviewChanged()
    }

    /// A click in the text: the keys go back to it, and the bar closes once the click is done, so
    /// the text does not move under the pointer while it lands.
    func clickedText(at point: NSPoint) {
        guard cardActive else { return }
        cardActive = false
        card?.active = false
        closeAfterClick = true
    }

    /// After the click that closed the bar: its room goes. The line clicked into stays where it
    /// is on screen, though the room above it went.
    func clickDone() {
        guard closeAfterClick else { return }
        closeAfterClick = false
        guard let view, let layout = view.layoutManager, let clip = view.enclosingScrollView?.contentView,
              let length = view.textStorage?.length, let line = cardLine else { return reviewChanged() }
        let caret = view.selectedRange().location
        guard caret > line, caret < length else { return reviewChanged() }
        func onScreen() -> CGFloat {
            layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: caret), effectiveRange: nil).minY - view.visibleRect.minY
        }
        let before = onScreen()
        reviewChanged()
        view.sizeToFit()
        let shift = onScreen() - before
        guard abs(shift) >= 1 else { return }
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + shift),
                                                        size: clip.bounds.size)).origin)
        view.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// The selection changed: Select All, a click, an arrow key. The bar closes.
    func selectionChanged() {
        close()
    }

    /// The pointer over the bar: a pointing hand over its buttons, an arrow elsewhere on it. Nil
    /// off it. In the text view's coordinates.
    package func cardCursor(at point: NSPoint) -> NSCursor? {
        guard let card, !card.isHidden, let view, card.frame.contains(point) else { return nil }
        return card.button(at: card.convert(point, from: view)) != nil ? .pointingHand : .arrow
    }

    /// Moves what follows the text along with an edit, until the changes are found again.
    func followReview(edited: NSRange, delta: Int) {
        func move(_ position: Int) -> Int { Self.moved(position, edited: edited, delta: delta, end: false) }
        focusAt = focusAt.map(move)
        if let character = room?.character { room?.character = move(character) }
        cardLine = cardLine.map(move)
    }

    /// After the changes or the focus changed: the room of the old words, the card.
    func reviewChanged() {
        // Room that comes or goes above the window would move the text the user is reading: the same
        // line stays at its top.
        let newRoom = wantedRoom(), newLine = wantedCardLine()
        var moved = Set<Int>()
        if newRoom != room { moved.formUnion([room?.character, newRoom?.character].compactMap { $0 }) }
        if newLine != cardLine { moved.formUnion([cardLine, newLine].compactMap { $0 }) }
        let top = moved.isEmpty ? nil : topOfWindow()
        updateRoom(to: newRoom)
        updateCardLine(to: newLine)
        if let top, moved.contains(where: { $0 < top.index }) { scroll(top: top) }
        updateCard()
        view?.needsDisplay = true
    }

    // MARK: Keep and Put back

    /// Keep: the change in focus counts as seen, only that one: the baseline takes its text. The
    /// focus moves to the next. The text does not change.
    package func keepFocused() {
        guard let view, !view.hasMarkedText() else { return }
        computeNow()
        guard let index = focusIndex, let storage = view.textStorage else { return }
        let hunk = hunks[index]
        let block = blocks[hunk.block]
        guard let start = oldStart(of: hunk.block), NSMaxRange(block.lines) <= storage.length else { return }
        // The block as it is now, with every other change in it as it was.
        let segment = NSMutableString(string: (storage.string as NSString).substring(with: block.lines))
        for other in hunks.enumerated().filter({ $0.element.block == hunk.block && $0.offset != index }).map(\.element).reversed() {
            let range = NSRange(location: other.range.location - block.lines.location, length: other.range.length)
            guard range.location >= 0, NSMaxRange(range) <= segment.length else { return }
            segment.replaceCharacters(in: range, with: other.old ?? "")
        }
        let before = baseline
        replaceBaseline(start..<(start + block.oldLength), with: Array((segment as String).utf16))
        focusAt = hunk.range.location
        computeNow()
        if let baseline { onKept?(baseline) }
        // One undo step, "Keep": the change comes back, and what was seen with it. No text changes.
        if let before, let after = baseline { registerKeepUndo(back: before, again: after, focus: (focusAt, focusTie)) }
        if let next = focusIndex { focus(next, activate: cardActive) } else { reviewChanged() }
    }

    /// The undo of a Keep puts the baseline back; its redo keeps again. The host is told each time,
    /// to remember the right text as seen. Undo and redo of a Keep leave the document's edited
    /// state alone: see `isKeepUndo`.
    private func registerKeepUndo(back: String, again: String, focus: (Int?, Int)) {
        guard let undo = view?.undoManager else { return }
        view?.breakUndoCoalescing()
        undo.registerUndo(withTarget: keepUndo) { [weak self] _ in
            guard let marks = self, marks.baseline != nil else { return }
            marks.replaceBaseline(0..<marks.baselineUnitCount, with: Array(back.utf16))
            marks.computeNow()
            marks.onKept?(back)
            marks.registerKeepUndo(back: again, again: back, focus: focus)
            (marks.focusAt, marks.focusTie) = focus
            if let index = marks.focusIndex { marks.focus(index, activate: marks.cardActive) }
        }
        undo.setActionName(Self.keepUndoName)
    }

    /// The name of the undo step of a Keep, for a host that counts edits from the undo manager.
    package static let keepUndoName = "Keep"

    /// Put back: the change in focus goes back to what it was, one undo step named "Put Back". The
    /// focus moves to the next.
    package func putBackFocused() {
        guard let view, view.isEditable, !view.hasMarkedText() else { return }
        computeNow()
        guard let index = focusIndex else { return }
        let hunk = hunks[index]
        let active = cardActive
        focusAt = hunk.range.location
        // Its caret moves: the bar stays open all the same.
        holdOpen = true
        putBack(ChangeDiff.Removal(range: hunk.range, text: hunk.old ?? ""))
        holdOpen = false
        computeNow()
        if let next = focusIndex { focus(next, activate: active) } else { reviewChanged() }
    }

    /// The bar's keys, while it is open. True when the key was the bar's.
    package func cardKey(_ event: NSEvent) -> Bool {
        guard cardActive, let view else { return false }
        guard focusIndex != nil, !view.hasMarkedText() else {
            close()
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, modifiers.isEmpty) {
        case (36, true), (76, true): keepFocused()
        case (51, true): putBackFocused()
        case (126, true): go(forward: false)
        case (125, true): go(forward: true)
        case (53, _):
            close()
        default:
            // Anything else is typing: the bar closes, and this key goes to the text.
            close()
            return false
        }
        return true
    }

    // MARK: The room of the old words

    private func updateRoom(to wanted: Room?) {
        guard wanted != room else { return }
        let old = room
        room = wanted
        for character in Set([old?.character, wanted?.character].compactMap { $0 }) { invalidate(character) }
    }

    private func invalidate(_ character: Int) {
        guard let view, let layout = view.layoutManager, let length = view.textStorage?.length, character < length else { return }
        let range = NSRange(location: character, length: 1)
        layout.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        view.needsDisplay = true
    }

    /// Where the old words of the change in focus go: on the character just before it, a space
    /// most of the time, else on its first one. None for lines only removed (their dash says it),
    /// for old words that were only spaces, or next to a character drawn another way (a marker, a
    /// table's grid). None in a table either: the row would leave its columns, so the bar says them.
    private func wantedRoom() -> Room? {
        guard let view, let storage = view.textStorage, let index = focusIndex else { return nil }
        let hunk = hunks[index]
        guard let old = hunk.old, !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              blocks[hunk.block].lines.length > 0, oldInCard(hunk) == nil else { return nil }
        let text = storage.string as NSString
        func usable(_ character: Int) -> Bool {
            guard character >= 0, character < text.length else { return false }
            let unit = text.character(at: character)
            guard unit != 10, unit != 13, unit != 9, !UTF16.isLeadSurrogate(unit), !UTF16.isTrailSurrogate(unit) else { return false }
            let style = Style.of(storage.attribute(.plainStyle, at: character, effectiveRange: nil))
            return !style.isHidden && !style.contains(.noteStart) && storage.attribute(.plainGrid, at: character, effectiveRange: nil) == nil
                && storage.attribute(.attachment, at: character, effectiveRange: nil) == nil
        }
        let start = hunk.range.location
        let character: Int, before: Bool
        if usable(start - 1) {
            (character, before) = (start - 1, true)
        } else if hunk.range.length > 0, usable(start) {
            (character, before) = (start, false)
        } else {
            return nil
        }
        let own = storage.attributedSubstring(from: NSRange(location: character, length: 1))
        let font = (own.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? Theme.font
        let words = Self.oneLine(old)
        let fitted = Self.cut(words, to: min(320, Theme.columnWidth / 2), font: font)
        let oldWidth = ceil(NSAttributedString(string: fitted, attributes: [.font: font]).size().width)
        let advance = ceil(own.size().width)
        return Room(character: character, before: before, old: fitted, oldWidth: oldWidth, advance: advance,
                    width: advance + oldWidth + 6 + 6)
    }

    /// The words a change in a table replaced, for the bar to show. Nil anywhere else.
    private func oldInCard(_ hunk: Hunk) -> String? {
        guard let view, let storage = view.textStorage, hunk.range.location < storage.length,
              view.content?.isInTable(hunk.range.location) == true, let old = hunk.old else { return nil }
        let words = Self.oneLine(old)
        return words.isEmpty ? nil : words
    }

    /// Text on one line: line ends and runs of spaces as one space.
    static func oneLine(_ text: String) -> String {
        // Only its start is ever shown: a whole file rewritten is long.
        text.prefix(2000).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Text cut short to a width, with "…".
    static func cut(_ text: String, to width: CGFloat, font: NSFont) -> String {
        func fits(_ candidate: String) -> Bool { NSAttributedString(string: candidate, attributes: [.font: font]).size().width <= width }
        guard !fits(text) else { return text }
        // The longest start that fits with "…", found by halves: a rewritten paragraph is long.
        let characters = Array(text)
        var low = 0, high = min(characters.count, 400)
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(String(characters[..<middle]) + "…") { low = middle } else { high = middle - 1 }
        }
        return String(characters[..<low]).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: The bar

    /// The room the layout leaves under the line of the change in focus, for the bar.
    func cardRoom(for characters: NSRange, in container: NSTextContainer) -> CGFloat {
        guard let cardLine, NSLocationInRange(cardLine, characters) else { return 0 }
        return ChangeCard.height + 14
    }

    /// The last character of the source line the change in focus ends on: the bar sits under that line.
    private func wantedCardLine() -> Int? {
        guard let view, let storage = view.textStorage, storage.length > 0, let index = focusIndex else { return nil }
        let hunk = hunks[index]
        let text = storage.string as NSString
        let end = min(max(NSMaxRange(hunk.range) - (hunk.range.length > 0 ? 1 : 0), 0), text.length - 1)
        let line = text.lineRange(for: NSRange(location: end, length: 0))
        return max(line.location, NSMaxRange(line) - 1)
    }

    private func updateCardLine(to wanted: Int?) {
        guard wanted != cardLine else { return }
        let old = cardLine
        cardLine = wanted
        guard let view, let layout = view.layoutManager, let length = view.textStorage?.length else { return }
        for character in [old, wanted].compactMap({ $0 }) where character < length {
            // A row of a table whole: laid out from the middle of it, its cells leave their columns.
            let range = view.content?.isInTable(character) == true
                ? (view.string as NSString).lineRange(for: NSRange(location: character, length: 0)) : NSRange(location: character, length: 1)
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
    }

    /// The bar's words and state, made the first time it opens; hidden while it is closed.
    private func updateCard() {
        guard let view else { return }
        guard let index = focusIndex else {
            card?.isHidden = true
            cardActive = false
            return
        }
        let card = self.card ?? {
            let made = ChangeCard()
            made.marks = self
            view.addSubview(made)
            self.card = made
            return made
        }()
        let hunk = hunks[index]
        card.isHidden = false
        card.title = writer ?? "Changed on disk"
        card.position = "\(index + 1) of \(hunks.count)"
        card.putBack = hunk.old.map { view.content?.isYAML == true || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true ? "Put back" : "Remove"
        card.old = oldInCard(hunk) ?? ""
        card.count = hunks.count
        card.canEdit = view.isEditable
        card.active = cardActive
        card.needsDisplay = true
        placeCard()
    }

    /// Under the line the change in focus ends on, at the column's left, as wide as what it holds and
    /// never wider than the column, in the room the layout left there.
    package func placeCard() {
        guard let card, !card.isHidden, let view, let layout = view.layoutManager, let container = view.textContainer,
              let storage = view.textStorage else { return }
        let origin = view.textContainerOrigin
        let left = origin.x + ConflictBoxes.columnLeft(container)
        let width = card.fit(ConflictBoxes.columnWidth(container))
        // The whole text removed: at the top, where it was.
        if storage.length == 0 {
            let frame = NSRect(x: left, y: origin.y, width: width, height: ChangeCard.height).integral
            if card.frame != frame { card.frame = frame }
            return
        }
        guard let cardLine, cardLine < storage.length else { return }
        // Placed only near what is on screen: finding where a line far down is lays the text out
        // up to it. Away from it, the bar waits out of sight, and is placed when scrolled to.
        let visible = view.visibleRect.insetBy(dx: 0, dy: -2 * ChangeCard.height).offsetBy(dx: -origin.x, dy: -origin.y)
        let shown = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container),
                                          actualGlyphRange: nil)
        guard NSLocationInRange(cardLine, shown) else {
            if card.frame.minY > -10_000 { card.frame.origin = NSPoint(x: 0, y: -20_000) }
            return
        }
        // In the room at the bottom of the line's fragment: under a table's whole row too,
        // whichever cell the line's end is in; over a conflict's box there, which takes the
        // bottom of the room.
        var glyphs = NSRange()
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: cardLine), effectiveRange: &glyphs)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let conflict = view.conflictBoxes?.room(for: storage.attribute(.plainGrid, at: cardLine, effectiveRange: nil) != nil
            ? (storage.string as NSString).lineRange(for: NSRange(location: cardLine, length: 0)) : characters,
            width: ConflictBoxes.columnWidth(container)) ?? 0
        let frame = NSRect(x: left, y: fragment.maxY - conflict - (ChangeCard.height + 14) + 7 + origin.y,
                           width: width, height: ChangeCard.height).integral
        if card.frame != frame { card.frame = frame }
    }

    // MARK: The review panel

    /// One line of a block as the review panel shows it: its text, line end left out, and where its
    /// changed words are in it.
    package struct DiffLine: Equatable {
        package var text: String
        package var words: [NSRange]
    }

    /// One block for the review panel, a unified diff of it: the heading it is under, its first
    /// line's number, the lines it replaced and the lines it holds now. Blank lines are left out of a
    /// side that has others.
    package struct DiffBlock: Equatable {
        package var heading: String?
        package var line: Int
        package var old: [DiffLine]
        package var new: [DiffLine]
        /// Its place in `blocks`.
        package var block: Int

        /// The same change, wherever it is now: what it replaced and what it holds.
        package func same(as other: DiffBlock) -> Bool { old == other.old && new == other.new && heading == other.heading }
    }

    /// Every block, for the review panel.
    package var diffBlocks: [DiffBlock] {
        guard let storage = view?.textStorage else { return [] }
        let text = storage.string as NSString
        var result: [DiffBlock] = []
        var line = 1, position = 0
        var heading: String?
        var inFence = false
        for (index, block) in blocks.enumerated() {
            // Lines up to the block: their number, and the last heading outside code.
            while position < text.length {
                let range = text.lineRange(for: NSRange(location: position, length: 0))
                guard NSMaxRange(range) <= block.lines.location, NSMaxRange(range) > position else { break }
                let content = text.substring(with: range).trimmingCharacters(in: .newlines)
                if content.hasPrefix("```") || content.hasPrefix("~~~") { inFence.toggle() }
                if !inFence, let title = Self.heading(content) { heading = title }
                line += 1
                position = NSMaxRange(range)
            }
            guard NSMaxRange(block.lines) <= text.length else { continue }
            let new = text.substring(with: block.lines)
            let newWords = block.added.map { NSRange(location: $0.location - block.lines.location, length: $0.length) }
            // The old lines, from the edits: what each took the place of, and where its old words were.
            var old = "", oldWords: [NSRange] = [], from = block.lines.location
            for edit in block.edits {
                guard edit.range.location >= from, NSMaxRange(edit.range) <= NSMaxRange(block.lines) else { old = ""; oldWords = []; from = -1; break }
                old += text.substring(with: NSRange(location: from, length: edit.range.location - from))
                if !edit.text.isEmpty { oldWords.append(NSRange(location: (old as NSString).length, length: (edit.text as NSString).length)) }
                old += edit.text
                from = NSMaxRange(edit.range)
            }
            if from >= 0 { old += text.substring(with: NSRange(location: from, length: NSMaxRange(block.lines) - from)) }
            let baselineOld = oldText(of: index) ?? old
            if old != baselineOld { (old, oldWords) = (baselineOld, []) }
            result.append(DiffBlock(heading: heading, line: line, old: Self.diffLines(old, words: oldWords),
                                    new: Self.diffLines(new, words: newWords), block: index))
        }
        return result
    }

    /// A text cut into its lines, each with the parts of `words` on it, spaces at their ends left out.
    static func diffLines(_ text: String, words: [NSRange]) -> [DiffLine] {
        let units = text as NSString
        var lines: [DiffLine] = []
        var position = 0
        while position < units.length {
            var end = 0, contentsEnd = 0
            units.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            let content = NSRange(location: position, length: contentsEnd - position)
            let line = units.substring(with: content)
            var pieces: [NSRange] = []
            for word in words {
                var piece = NSIntersectionRange(word, content)
                guard piece.length > 0 else { continue }
                while piece.length > 0, [32, 9].contains(units.character(at: piece.location)) { piece.location += 1; piece.length -= 1 }
                while piece.length > 0, [32, 9].contains(units.character(at: NSMaxRange(piece) - 1)) { piece.length -= 1 }
                if piece.length > 0 { pieces.append(NSRange(location: piece.location - position, length: piece.length)) }
            }
            lines.append(DiffLine(text: line, words: pieces))
            position = max(end, position + 1)
        }
        let filled = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        return filled.isEmpty ? lines : filled
    }

    private static func heading(_ line: String) -> String? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        let title = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    /// Keep of a whole block, from the review panel: the baseline takes its text, one undo step
    /// "Keep". The text does not change.
    package func keepBlock(_ index: Int) {
        guard let view, !view.hasMarkedText(), let storage = view.textStorage, blocks.indices.contains(index),
              let start = oldStart(of: index), NSMaxRange(blocks[index].lines) <= storage.length else { return }
        let block = blocks[index]
        let before = baseline
        replaceBaseline(start..<(start + block.oldLength), with: Array((storage.string as NSString).substring(with: block.lines).utf16))
        computeNow()
        if let baseline { onKept?(baseline) }
        if let before, let after = baseline { registerKeepUndo(back: before, again: after, focus: (focusAt, focusTie)) }
        reviewChanged()
    }

    /// Put Back of a whole block, from the review panel: its lines go back to what they were, one
    /// undo step "Put Back". Where the old lines are in the text now, and their changed words there.
    @discardableResult
    package func putBackBlock(_ index: Int) -> (lines: NSRange, words: [NSRange])? {
        guard let view, view.isEditable, !view.hasMarkedText(), let storage = view.textStorage, blocks.indices.contains(index),
              let old = oldText(of: index), NSMaxRange(blocks[index].lines) <= storage.length else { return nil }
        let shown = diffBlocks.first { $0.block == index }
        let block = blocks[index]
        let length = storage.length
        guard putBack(ChangeDiff.Removal(range: block.lines, text: old)) else { return nil }
        // A note kept in what is put back makes it longer than the old lines.
        let lines = NSRange(location: block.lines.location, length: block.lines.length + storage.length - length)
        // The old words, line by line, in the text now.
        var words: [NSRange] = []
        let text = storage.string as NSString
        var position = lines.location
        var oldLines = shown?.old ?? []
        while position < NSMaxRange(lines), position < text.length, !oldLines.isEmpty {
            var end = 0, contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            if text.substring(with: NSRange(location: position, length: contentsEnd - position)) == oldLines[0].text {
                words += oldLines.removeFirst().words.map { NSRange(location: $0.location + position, length: $0.length) }
            }
            position = max(end, position + 1)
        }
        return (lines, words)
    }

    // MARK: Where things are drawn, for the panel's motion in the text

    /// The blocks with a line on screen.
    package var visibleBlocks: [Int] {
        guard let view, let layout = view.layoutManager, let container = view.textContainer else { return [] }
        let origin = view.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let shown = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return blocks.indices.filter { index in
            let lines = blocks[index].lines
            return NSMaxRange(lines) >= shown.location && lines.location <= NSMaxRange(shown)
        }
    }

    /// The fill behind words, as the change in focus has it: one rect per line they are on, in the view.
    package func wordRects(_ ranges: [NSRange]) -> [NSRect] {
        guard let view, let layout = view.layoutManager, let container = view.textContainer, let storage = view.textStorage else { return [] }
        let origin = view.textContainerOrigin
        var rects: [NSRect] = []
        for range in ranges where range.length > 0 && NSMaxRange(range) <= storage.length {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, fragment, _ in
                let piece = NSIntersectionRange(glyphs, fragment)
                guard piece.length > 0 else { return }
                let bounds = layout.boundingRect(forGlyphRange: piece, in: container)
                guard bounds.width > 0 else { return }
                rects.append(NSRect(x: bounds.minX + origin.x - 3, y: used.minY + origin.y + 1, width: bounds.width + 6, height: used.height - 2))
            }
        }
        return rects
    }

    /// The paragraphs of a range, one rect each across the column, a little wider: its lines with text.
    package func paragraphRects(_ range: NSRange) -> [NSRect] {
        guard let view, let layout = view.layoutManager, let container = view.textContainer, let storage = view.textStorage else { return [] }
        let text = storage.string as NSString
        let origin = view.textContainerOrigin
        let left = origin.x + ConflictBoxes.columnLeft(container), width = ConflictBoxes.columnWidth(container)
        var rects: [NSRect] = []
        var position = range.location
        while position < min(NSMaxRange(range), text.length) {
            let line = text.lineRange(for: NSRange(location: position, length: 0))
            defer { position = max(NSMaxRange(line), position + 1) }
            guard !text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
                top = min(top, used.minY); bottom = max(bottom, used.maxY)
            }
            guard bottom > top else { continue }
            rects.append(NSRect(x: left - 8, y: top + origin.y - 2, width: width + 16, height: bottom - top + 4))
        }
        return rects
    }

    /// The block the review panel has selected: drawn as the change in focus, without the bar.
    package var panelBlock: Int? {
        get { panelSelection }
        set {
            guard newValue != panelSelection else { return }
            panelSelection = newValue
            view?.needsDisplay = true
        }
    }
}

/// The review bar under the change in focus, one row: who changed it and which one of how many,
/// then Keep ↩, Put back ⌫ (or Remove), ↑ ↓ and ×. Shown only while open, and its keys work
/// whenever it shows.
package final class ChangeCard: NSView {
    package static let height: CGFloat = 32

    weak var marks: ChangeMarks?
    package var title = ""
    package var position = ""
    package var putBack = ""
    package var count = 0
    var canEdit = true
    /// The keys are the bar's.
    package var active = false

    package override var isFlipped: Bool { true }

    // Moved, opened or closed under a resting pointer: the pointer follows what is under it now.
    package override var isHidden: Bool {
        didSet { if isHidden != oldValue { (superview as? EditorTextView)?.pointerMayHaveChanged() } }
    }

    package override func setFrameOrigin(_ newOrigin: NSPoint) {
        let moved = newOrigin != frame.origin
        super.setFrameOrigin(newOrigin)
        if moved { (superview as? EditorTextView)?.pointerMayHaveChanged() }
    }

    package override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        super.setFrameSize(newSize)
        if resized { (superview as? EditorTextView)?.pointerMayHaveChanged() }
    }

    package override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Change")
    }

    package required init?(coder: NSCoder) { fatalError("not used") }

    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let quietFont = NSFont.systemFont(ofSize: 12)
    private static let capHeight: CGFloat = 16

    /// The words a change in a table replaced, struck through at the bar's left; empty elsewhere.
    package var old = ""
    /// What the bar leaves out in a narrow column, a whole piece at a time: 0 nothing, 1 the keys are
    /// signs, not words, 2 and who changed it, 3 and the keys, 4 and which one. The old words stay.
    private var level = 0
    private var keepCap: [String] { level == 0 ? ["Return"] : level < 3 ? ["\u{21A9}"] : [] }
    private var putBackCap: [String] { level == 0 ? ["Delete"] : level < 3 ? ["\u{232B}"] : [] }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
    }

    private static func buttonWidth(_ label: String, _ font: NSFont, caps: [String]) -> CGFloat {
        10 + width(label, font) + (caps.isEmpty ? 10 : 8 + Commands.capsWidth(caps, height: capHeight) + 6)
    }

    private var info: String { level < 2 ? "\(title) \u{00B7} \(position)" : level < 4 ? position : "" }
    private var infoWidth: CGFloat { info.isEmpty ? 0 : Self.width(info, Self.labelFont) + 16 }

    /// The old words as the bar shows them, cut short only when nothing else is left to leave out.
    package var oldShown: String {
        let room = keepRow.minX - 12 - infoWidth - 20
        guard !old.isEmpty, room > 0 else { return "" }
        let text = ChangeMarks.cut(old, to: min(140, room), font: Self.quietFont)
        return text == "\u{2026}" ? "" : text
    }

    /// As wide as what it holds, up to `column`.
    package func fit(_ column: CGFloat) -> CGFloat {
        let oldWidth = old.isEmpty ? 0 : Self.width(ChangeMarks.cut(old, to: 140, font: Self.quietFont), Self.quietFont) + 20
        func ideal() -> CGFloat {
            12 + oldWidth + infoWidth + Self.buttonWidth("Keep", Self.labelFont, caps: keepCap) + 4
                + Self.buttonWidth(putBack, Self.quietFont, caps: putBackCap) + 8 + 24 + 24 + 4 + 24 + 4
        }
        let was = level
        level = 0
        while level < 4, ideal() > column { level += 1 }
        if level != was { needsDisplay = true }
        return min(column, ideal())
    }

    // The buttons, from the right.
    private var buttonHeight: CGFloat { bounds.height - 8 }
    package var closeButton: NSRect { NSRect(x: bounds.maxX - 4 - 24, y: 4, width: 24, height: buttonHeight) }
    package var downButton: NSRect { NSRect(x: closeButton.minX - 4 - 24, y: 4, width: 24, height: buttonHeight) }
    package var upButton: NSRect { downButton.offsetBy(dx: -24, dy: 0) }
    package var putBackRow: NSRect {
        let width = Self.buttonWidth(putBack, Self.quietFont, caps: putBackCap)
        return NSRect(x: upButton.minX - 8 - width, y: 4, width: width, height: buttonHeight)
    }
    package var keepRow: NSRect {
        let width = Self.buttonWidth("Keep", Self.labelFont, caps: keepCap)
        return NSRect(x: putBackRow.minX - 4 - width, y: 4, width: width, height: buttonHeight)
    }

    enum Button { case keep, putBack, up, down, close }

    /// The button under a point of the bar.
    func button(at point: NSPoint) -> Button? {
        if keepRow.contains(point) { return .keep }
        if putBackRow.contains(point) { return canEdit ? .putBack : nil }
        if upButton.contains(point) { return .up }
        if downButton.contains(point) { return .down }
        if closeButton.contains(point) { return .close }
        return nil
    }

    /// Drawn as the review panel's buttons are: Keep outlined on the page's colour, Put back quiet,
    /// each with its key in a cap.
    package override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        func pick(_ light: (CGFloat, CGFloat, CGFloat, CGFloat), _ night: (CGFloat, CGFloat, CGFloat, CGFloat)) -> NSColor {
            let c = dark ? night : light
            return NSColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: c.3)
        }
        let ink = pick((29, 29, 31, 1), (232, 232, 234, 1)), quiet = pick((94, 96, 102, 1), (164, 166, 171, 1))
        let border = pick((27, 28, 31, 0.16), (255, 255, 255, 0.16)), cap = pick((27, 28, 31, 0.06), (255, 255, 255, 0.09))
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        pick((255, 255, 255, 1), (40, 40, 42, 1)).setFill()
        shape.fill()
        pick((27, 28, 31, 0.12), (255, 255, 255, 0.10)).setStroke()
        shape.stroke()

        func draw(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, struck: Bool = false) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let string = NSAttributedString(string: text, attributes: attributes)
            string.draw(at: NSPoint(x: x, y: (bounds.midY - string.size().height / 2).rounded()))
        }
        func button(_ rect: NSRect, _ label: String, _ font: NSFont, caps: [String], ink: NSColor) {
            draw(label, font, ink, x: rect.minX + 10)
            guard !caps.isEmpty else { return }
            Commands.drawCaps(caps, x: rect.maxX - 6 - Commands.capsWidth(caps, height: Self.capHeight), midY: rect.midY,
                              height: Self.capHeight, radius: 4, fill: cap, ink: quiet)
        }
        func sign(_ name: String, _ rect: NSRect) {
            let look = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [quiet]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return }
            image.draw(in: NSRect(x: (rect.midX - image.size.width / 2).rounded(), y: (rect.midY - image.size.height / 2).rounded(),
                                  width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        }
        var x: CGFloat = 12
        let was = oldShown
        if !was.isEmpty {
            let width = Self.width(was, Self.quietFont) + 10
            Theme.removedFill.setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 4, y: bounds.midY - 10, width: width, height: 20), xRadius: 4, yRadius: 4).fill()
            draw(was, Self.quietFont, Theme.removedText, x: x + 1, struck: true)
            x += width + 10
        }
        // Who, and which one.
        draw(info, Self.labelFont, quiet, x: x)
        let keep = NSBezierPath(roundedRect: keepRow.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.textBackgroundColor.setFill()
        keep.fill()
        border.setStroke()
        keep.stroke()
        button(keepRow, "Keep", Self.labelFont, caps: keepCap, ink: ink)
        button(putBackRow, putBack, Self.quietFont, caps: putBackCap, ink: canEdit ? quiet : quiet.withAlphaComponent(0.5))
        sign("chevron.up", upButton)
        sign("chevron.down", downButton)
        sign("xmark", closeButton)
    }

    package override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
        for rect in [keepRow, putBackRow, upButton, downButton, closeButton] { addCursorRect(rect, cursor: .pointingHand) }
    }

    package override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A click on a button does what its key does. Elsewhere on the bar, nothing: it never goes to
    /// the text under it.
    package override func mouseDown(with event: NSEvent) {
        guard let marks else { return }
        switch button(at: convert(event.locationInWindow, from: nil)) {
        case .keep: marks.keepFocused()
        case .putBack: marks.putBackFocused()
        case .up: marks.go(forward: false)
        case .down: marks.go(forward: true)
        case .close: marks.close()
        case nil: break
        }
    }

    package override func mouseMoved(with event: NSEvent) {}
}

extension Theme {
    /// The change in focus: its new words on this fill.
    static let focusFill = NSColor(name: "plainFocusFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 0.22)
            : NSColor(srgbRed: 0.176, green: 0.643, blue: 0.306, alpha: 0.16)
    }
    /// The new words of every other change: a thin line under them.
    static let addedUnderline = NSColor(name: "plainAddedUnderline") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 0.60)
            : NSColor(srgbRed: 0.176, green: 0.643, blue: 0.306, alpha: 0.70)
    }
    /// The bar of a change not in focus.
    static let quietBar = NSColor(name: "plainQuietBar") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 0.45)
            : NSColor(srgbRed: 0.176, green: 0.643, blue: 0.306, alpha: 0.50)
    }
    /// The old words of the change in focus, struck through, on a soft red fill.
    static let removedFill = NSColor(name: "plainRemovedFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.937, green: 0.357, blue: 0.357, alpha: 0.14)
            : NSColor(srgbRed: 0.820, green: 0.141, blue: 0.184, alpha: 0.10)
    }
    static let removedText = NSColor(name: "plainRemovedText") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.937, green: 0.541, blue: 0.541, alpha: 1)
            : NSColor(srgbRed: 0.761, green: 0.208, blue: 0.247, alpha: 1)
    }
}

#endif
