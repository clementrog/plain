import AppKit

/// What changed since a baseline, drawn over the text of one view: added or changed words on a
/// soft green tint, a small red mark where text was removed, a bar in the margin by each change.
///
/// The marks are ranges kept here and drawn by the layout manager. They are never attributes of
/// the text and never characters: the text, and so the file, stays exactly as typed. Only putting
/// removed text back edits it, as typing does, one undo step.
package final class ChangeMarks {
    private(set) weak var view: EditorTextView?
    private var hasBaseline = false
    private var baselineUnits: [UInt16] = [] {
        didSet { baselineText = nil }
    }
    /// `baselineUnits` as a String, made when asked for.
    private var baselineText: String?
    /// The blocks say exactly where the text between them is in the baseline: true once they were
    /// found, and kept through edits that stay outside every change or inside one.
    private var exact = false
    /// The changes, in order. Moved along with each edit until they are found again.
    package private(set) var blocks: [ChangeDiff.Block] = [] {
        didSet { hunkCache = nil }
    }
    var onChange: (() -> Void)?

    // The review: see ChangeReview.swift.
    var hunkCache: [Hunk]?
    /// Where the change in focus starts, moved along with each edit. Nil: the first change.
    /// Kept while the bar is closed; `focusIndex` is nil then.
    var focusAt: Int?
    /// Which of the changes that start at `focusAt` is in focus: a deletion and a new word can.
    var focusTie = 0
    /// The target of Keep's undo steps, apart from the text's: dropped when the baseline changes.
    let keepUndo = NSObject()
    /// A click in the text closed the bar: its room goes once the click is done.
    var closeAfterClick = false
    /// While Put back moves the caret: the bar stays open.
    var holdOpen = false
    /// The review bar is open under the change in focus, and ↩ ⌫ ↑ ↓ Esc are its keys: after
    /// ⌥⌘G, a click on a change's bar or a row of the list. Closed, no change is in focus.
    package internal(set) var cardActive = false {
        // One control has the keys at a time: a conflict's box gives them up.
        didSet { if cardActive, !oldValue { view?.conflictBoxes?.release() } }
    }
    /// The review bar, made the first time it opens.
    package internal(set) var card: ChangeCard?
    /// The character given the room of the old words of the change in focus, drawn there.
    var room: Room?
    /// The last character of the source line under which the bar sits; nil while it is closed.
    var cardLine: Int?
    /// Told when Keep changed the baseline, with the new one: the host remembers it as seen.
    var onKept: ((String) -> Void)?
    /// Who made the changes, for the card: "Claude", "Codex", or nil when not known.
    var writer: String?
    /// The block the host's review panel has selected: see `panelBlock`.
    var panelSelection: Int?
    /// Set while the host's review panel is open: ⌥⌘G and a click on a change's bar go to it, with
    /// the block of the change, and the bar under the text never opens.
    package var onPanelFocus: ((Int) -> Void)?

    /// Goes up with every change of characters and of baseline; `found` is the value `blocks` were found for.
    private var edits = 0
    private var found = 0
    private var scheduled = false
    private var computing = false
    private var observer: NSObjectProtocol?
    /// The removal the pointer is over, and what shows its text.
    private var hovered: ChangeDiff.Removal?
    var isHovering: Bool { hovered != nil }
    private var label: NSView?
    /// For the checks: how long the last diff took, in milliseconds, and where it ran.
    package private(set) var lastDiffTime: Double = 0
    package private(set) var lastDiffOffMain = false
    /// For the checks: the time the marks took on the main thread since this was last set to 0, in nanoseconds.
    package var mainTime: UInt64 = 0

    private static let queue = DispatchQueue(label: "plain.changes", qos: .userInitiated)

    init(view: EditorTextView) {
        self.view = view
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    package var isCurrent: Bool { found == edits }

    var baselineUnitCount: Int { baselineUnits.count }
    func baselineSlice(_ start: Int, _ length: Int) -> ArraySlice<UInt16> { baselineUnits[start..<(start + length)] }

    /// Keep: part of the baseline takes the text there. The changes are found again.
    func replaceBaseline(_ range: Range<Int>, with units: [UInt16]) {
        baselineUnits.replaceSubrange(range, with: units)
        exact = false
        edits += 1
    }

    // MARK: Baseline

    var baseline: String? {
        get {
            guard hasBaseline else { return nil }
            if baselineText == nil { baselineText = String(decoding: baselineUnits, as: UTF16.self) }
            return baselineText
        }
        set {
            let before = blocks.count
            hasBaseline = newValue != nil
            baselineUnits = newValue.map { Array($0.utf16) } ?? []
            exact = false
            unfollowed = []
            edits += 1
            hideLabel()
            focusAt = nil
            focusTie = 0
            // A new baseline closes the bar.
            let wasOpen = cardActive
            cardActive = false
            defer { if wasOpen { reviewChanged() } }
            // A Keep of the baseline before cannot be undone into this one.
            view?.undoManager?.removeAllActions(withTarget: keepUndo)
            guard newValue != nil, let storage = view?.textStorage else {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                blocks = []
                found = edits
                reviewChanged()
                view?.needsDisplay = true
                if before != 0 { onChange?() }
                return
            }
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                  object: storage, queue: nil) { [weak self] _ in
                    self?.storageEdited()
                }
            }
            // A text small enough is marked at once; a large one as soon as the diff is done.
            if storage.length <= TextContent.immediateLimit, baselineUnits.count <= TextContent.immediateLimit {
                computeNow()
            } else {
                schedule()
            }
        }
    }

    /// Edits made in the view while where the text between the changes sits in the baseline is
    /// not known, numbered as `edits`: once the changes are found for the text before them, they
    /// are followed then, so that typing never stays marked because a diff was under way.
    private var unfollowed: [(number: Int, old: NSRange, typed: [UInt16], undoing: Bool)] = []
    /// What the user last typed or pasted at the end, after lines only removed there. See `follow`.
    private var typedAtEnd: [UInt16]?

    private func storageEdited() {
        guard let storage = view?.textStorage, storage.editedMask.contains(.editedCharacters) else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let edited = storage.editedRange
        let old = NSRange(location: edited.location, length: edited.length - storage.changeInLength)
        let units = storage.string as NSString
        let own = hasBaseline && !puttingBack && view?.content?.isLoading != true
        // Typing, pasting or undoing a user edit closes the bar. Its room goes once the text
        // is done changing.
        if own, cardActive {
            cardActive = false
            card?.active = false
            DispatchQueue.main.async { [weak self] in self?.reviewChanged() }
        }
        let undoing = view?.undoManager.map { $0.isUndoing || $0.isRedoing } ?? false
        if own, !exact {
            var typed = [UInt16](repeating: 0, count: edited.length)
            units.getCharacters(&typed, range: edited)
            unfollowed.append((edits + 1, old, typed, undoing))
        } else if own {
            follow(old, typed: edited, in: units, undoing: undoing)
        } else {
            exact = false
        }
        edits += 1
        // Until they are found again, the marks move with the text.
        blocks = Self.shifted(blocks, edited: storage.editedRange, delta: storage.changeInLength)
        followReview(edited: storage.editedRange, delta: storage.changeInLength)
        schedule()
        mainTime += DispatchTime.now().uptimeNanoseconds - start
    }

    /// An edit made in the view, by the one typing in it, outside every change is not a change: the
    /// baseline takes it too, so the marks stay as they were. One inside a change stays part of it.
    /// A whole new text put in by the host is no such edit. Until the blocks are found again after
    /// an edit that spans a change and more, where the text between them sits in the baseline is not
    /// known, and an edit is then set aside in `unfollowed`. `old` is what the edit replaced, `edited`
    /// what took its place in `units`, the text after it.
    private func follow(_ old: NSRange, typed edited: NSRange, in units: NSString, undoing: Bool = false) {
        guard exact else { return }
        var offset = 0
        // The text before the edit ended here.
        let before = units.length - edited.length + old.length
        for block in blocks {
            let lines = block.lines
            if lines.length == 0 {
                // At the end, after lines only removed there, remember what the user types or pastes.
                // An undo or redo there may restore text from before the removed lines too (delete
                // all, then undo). Only recognize the edit if it restores the same typed or pasted text.
                if lines.location == old.location, lines.location == before {
                    var typed = [UInt16](repeating: 0, count: edited.length)
                    units.getCharacters(&typed, range: edited)
                    if !undoing {
                        typedAtEnd = typed
                    } else if typed != typedAtEnd {
                        return exact = false
                    }
                }
                if lines.location <= old.location { offset += block.oldLength; continue }
                if NSMaxRange(old) <= lines.location { break }
                return exact = false // across text that was removed
            }
            let end = NSMaxRange(lines)
            // Typed at the end of a last line that has no line end: on that line.
            let endsLine = end > 0 && end - 1 < units.length && units.character(at: end - 1) == 10
            if end < old.location || (end == old.location && (endsLine || old.length > 0)) {
                offset += block.oldLength - lines.length
                continue
            }
            if NSMaxRange(old) < lines.location || (NSMaxRange(old) == lines.location && old.length > 0) { break }
            // Inside this change: it stays marked. Over its edge: not known any more.
            let within = old.location >= lines.location && NSMaxRange(old) <= end
            if !within { exact = false }
            return
        }
        let place = NSRange(location: old.location + offset, length: old.length)
        guard place.location >= 0, NSMaxRange(place) <= baselineUnits.count else { return exact = false }
        var typed = [UInt16](repeating: 0, count: edited.length)
        units.getCharacters(&typed, range: edited)
        baselineUnits.replaceSubrange(place.location..<NSMaxRange(place), with: typed)
    }

    /// Positions after an edit move by its length; positions inside what was replaced go to its edge.
    static func moved(_ position: Int, edited: NSRange, delta: Int, end: Bool) -> Int {
        if position <= edited.location { return position }
        if position >= NSMaxRange(edited) - delta { return position + delta }
        return end ? NSMaxRange(edited) : edited.location
    }

    static func shifted(_ blocks: [ChangeDiff.Block], edited: NSRange, delta: Int) -> [ChangeDiff.Block] {
        func move(_ position: Int, end: Bool) -> Int { moved(position, edited: edited, delta: delta, end: end) }
        func move(_ range: NSRange) -> NSRange {
            let start = move(range.location, end: false)
            return NSRange(location: start, length: max(0, move(NSMaxRange(range), end: true) - start))
        }
        return blocks.map { block in
            var block = block
            block.lines = move(block.lines)
            block.added = block.added.map(move)
            block.removed = block.removed.map { ChangeDiff.Removal(range: move($0.range), text: $0.text) }
            block.edits = block.edits.map { ChangeDiff.Removal(range: move($0.range), text: $0.text) }
            return block
        }
    }

    // MARK: Finding the changes

    /// Once per turn of the run loop, after the edit, as styling does.
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.compute()
        }
    }

    /// Off the main thread, whatever the size: in a text much changed, pairing lines can take a
    /// tenth of a second even under 100 KB, and typing never waits for it.
    private func compute() {
        guard hasBaseline, !isCurrent, let view, let storage = view.textStorage else { return }
        if view.hasMarkedText() { return }
        guard !computing else { return }
        computing = true
        let snapshotStart = DispatchTime.now().uptimeNanoseconds
        defer { mainTime += DispatchTime.now().uptimeNanoseconds - snapshotStart }
        let text = Self.units(of: storage)
        let baseline = baselineUnits
        let target = edits
        let yaml = view.content?.isYAML == true
        Self.queue.async {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = Self.diff(from: baseline, to: text, yaml: yaml)
            let time = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.computing = false
                let later = self.unfollowed.filter { $0.number > target }
                self.unfollowed = []
                // The text moved on: again, unless all it took was edits made in the view, which
                // are followed now from the text the changes were found for.
                guard target == self.edits || later.count == self.edits - target else { return self.compute() }
                let start = DispatchTime.now().uptimeNanoseconds
                self.lastDiffTime = time
                self.lastDiffOffMain = true
                self.adopt(result.blocks, baseline: result.baseline, for: target)
                if !later.isEmpty {
                    let units = NSMutableString(string: String(decoding: text, as: UTF16.self))
                    for edit in later {
                        let typed = String(decoding: edit.typed, as: UTF16.self)
                        units.replaceCharacters(in: edit.old, with: typed)
                        let edited = NSRange(location: edit.old.location, length: edit.typed.count)
                        self.follow(edit.old, typed: edited, in: units, undoing: edit.undoing)
                        self.blocks = Self.shifted(self.blocks, edited: edited, delta: edited.length - edit.old.length)
                    }
                    self.schedule()
                }
                self.mainTime += DispatchTime.now().uptimeNanoseconds - start
            }
        }
    }

    /// The changes, notes left out: see `ChangeDiff.blocks(from:notes:to:notes:)`.
    ///
    /// A comment that is a note in either text is left out of both. If an agent removes code
    /// fences, a note the user leaves on that text may be copied into the fenced baseline, where
    /// it counts as code. Leaving it out of just one version would make it appear as a change.
    package static func diff(from baseline: [UInt16], to text: [UInt16], yaml: Bool) -> (blocks: [ChangeDiff.Block], baseline: [UInt16]) {
        let found = noted(from: baseline, to: text, yaml: yaml)
        return withoutSpaces((found.blocks, found.baseline), in: text, notes: found.notes)
    }

    /// Changes made only of spaces or tabs are not shown: no mark, not counted. A change whose
    /// lines are the same as before once spaces and tabs are left out goes, and the baseline takes
    /// the text there, as if it had been seen. In the others, a red mark of only spaces or tabs
    /// goes, whatever took their place, and so does a tint over only spaces or tabs. A line break added or removed is a change. The lines are compared as the diff
    /// saw them: without the notes, `notes` in `text`, which the baseline of a change holds none of.
    private static func withoutSpaces(_ found: (blocks: [ChangeDiff.Block], baseline: [UInt16]), in text: [UInt16],
                                      notes: [NSRange]) -> (blocks: [ChangeDiff.Block], baseline: [UInt16]) {
        func space(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
        func blank<C: Collection>(_ units: C) -> Bool where C.Element == UInt16 { units.allSatisfy(space) }
        func units(_ range: NSRange) -> ArraySlice<UInt16> { text[range.location..<NSMaxRange(range)] }
        var blocks: [ChangeDiff.Block] = []
        var baseline: [UInt16] = []
        var dropped = false
        var shift = 0 // where a change starts in the baseline, less where it starts in the text
        var kept = 0 // the end of the last change kept, in the text
        for var block in found.blocks {
            let oldStart = block.lines.location + shift
            shift += block.oldLength - block.lines.length
            let old = found.baseline[oldStart..<(oldStart + block.oldLength)]
            var new = units(block.lines)
            let inside = notes.filter { $0.location >= block.lines.location && NSMaxRange($0) <= NSMaxRange(block.lines) }
            if !inside.isEmpty {
                let lines = Array(new)
                new = ChangeDiff.hiding(inside.map { NSRange(location: $0.location - block.lines.location, length: $0.length) },
                                        in: lines).units[...]
            }
            if old.lazy.filter({ !space($0) }).elementsEqual(new.lazy.filter({ !space($0) })) {
                // Up to here the baseline stays as it was; from here on it holds the text.
                if !dropped {
                    baseline = Array(found.baseline[..<oldStart])
                    kept = block.lines.location
                    dropped = true
                }
                continue
            }
            block.removed.removeAll { blank($0.text.utf16) }
            block.added.removeAll { blank(units($0)) }
            if dropped {
                baseline += text[kept..<block.lines.location]
                baseline += old
            }
            kept = NSMaxRange(block.lines)
            blocks.append(block)
        }
        guard dropped else { return (blocks, found.baseline) }
        baseline += text[kept...]
        return (blocks, baseline)
    }

    /// The changes with notes left out, and the notes left out of `text`.
    private static func noted(from baseline: [UInt16], to text: [UInt16], yaml: Bool) -> (blocks: [ChangeDiff.Block], baseline: [UInt16], notes: [NSRange]) {
        let oldNotes = notes(in: baseline, yaml: yaml), newNotes = notes(in: text, yaml: yaml)
        guard !oldNotes.isEmpty || !newNotes.isEmpty else {
            let found = ChangeDiff.blocks(from: baseline, notes: [], to: text, notes: [])
            return (found.blocks, found.baseline, [])
        }
        let said = Set(oldNotes.map { Array(baseline[Range($0)!]) } + newNotes.map { Array(text[Range($0)!]) })
        /// The notes found, and the same comments wherever else they are. Where two overlap, the first is cut.
        func everywhere(_ units: [UInt16], _ found: [NSRange]) -> [NSRange] {
            let same = ChangeDiff.comments(in: units).filter { said.contains(Array(units[$0])) }.map { NSRange($0) }
            return (found + same).sorted { $0.location < $1.location }
        }
        let left = everywhere(text, newNotes)
        let found = ChangeDiff.blocks(from: baseline, notes: everywhere(baseline, oldNotes), to: text, notes: left)
        return (found.blocks, found.baseline, left)
    }

    /// Where the notes of a text are, as the styler finds them. A text with no comment has none,
    /// and is not parsed for them.
    private static func notes(in units: [UInt16], yaml: Bool) -> [NSRange] {
        guard !yaml, units.count >= 4 else { return [] }
        var index = 0
        let last = units.count - 4
        while index <= last {
            if units[index] == 60, units[index + 1] == 33, units[index + 2] == 45, units[index + 3] == 45 {
                return Styler.style(String(decoding: units, as: UTF16.self)).notes.map(\.range)
            }
            index += 1
        }
        return []
    }

    /// The text as UTF-16 units, copied at once: quicker than a String of it.
    private static func units(of storage: NSTextStorage) -> [UInt16] {
        let text = storage.string as NSString
        return [UInt16](unsafeUninitializedCapacity: text.length) { buffer, count in
            if let base = buffer.baseAddress { text.getCharacters(base, range: NSRange(location: 0, length: text.length)) }
            count = text.length
        }
    }

    /// Finds the changes now, whatever the size.
    package func computeNow() {
        guard hasBaseline, !isCurrent, let storage = view?.textStorage else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let result = Self.diff(from: baselineUnits, to: Self.units(of: storage), yaml: view?.content?.isYAML == true)
        lastDiffTime = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        lastDiffOffMain = false
        unfollowed = []
        adopt(result.blocks, baseline: result.baseline, for: edits)
    }

    /// The changes found for the text as it was at `target`, with the baseline that goes with them.
    private func adopt(_ new: [ChangeDiff.Block], baseline: [UInt16], for target: Int) {
        found = target
        exact = true
        if baseline != baselineUnits { baselineUnits = baseline }
        let differ = new != blocks
        if differ {
            blocks = new
            if let hovered, !blocks.contains(where: { $0.removed.contains(hovered) }) { hideLabel() }
        }
        // The focus, the room of its old words and the card follow the changes. Found the same as
        // they were moved along with typing, they need nothing: a key costs no more.
        if differ || card == nil { reviewChanged() }
        // Moved along, the marks may have been drawn in a stale place: all of them again.
        view?.needsDisplay = true
        // The title's counts follow every change of the changes, not only of their number.
        if differ { onChange?() }
    }

    // MARK: Drawing

    /// Where a position of the text is drawn, in the text container: its left edge and its line.
    private static func spot(_ index: Int, in layout: NSLayoutManager, container: NSTextContainer) -> (x: CGFloat, line: NSRect)? {
        guard let storage = layout.textStorage else { return nil }
        let length = storage.length
        if index >= length {
            let text = storage.string as NSString
            if length == 0 || text.character(at: length - 1) == 10 {
                guard layout.extraLineFragmentTextContainer != nil else { return nil }
                let line = layout.extraLineFragmentUsedRect
                return (layout.extraLineFragmentRect.minX + container.lineFragmentPadding, line)
            }
            let glyph = layout.glyphIndexForCharacter(at: length - 1)
            let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return (layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX, line)
        }
        let glyph = layout.glyphIndexForCharacter(at: index)
        let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        return (fragment.minX + layout.location(forGlyphAt: glyph).x, line)
    }

    /// The first change that ends at or after a position.
    private func firstBlock(endingAfter position: Int) -> Int {
        var low = 0, high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(blocks[middle].lines) < position { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Behind the text, for the glyphs being drawn: the change in focus on a soft green fill, its
    /// old words before it struck through on a soft red one; the new words of the others with a
    /// thin green underline, but for whole lines, which their bar is enough for. Only what is drawn
    /// is laid out.
    func draw(glyphs: NSRange, at origin: NSPoint, in layout: NSLayoutManager) {
        guard !blocks.isEmpty, let container = layout.textContainers.first, let storage = layout.textStorage else { return }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let all = hunks
        let focused = focusIndex.map { all[$0] }
        let text = storage.string as NSString
        // Only when drawn: finding a glyph far down lays the text out up to it.
        let roomGlyph = room.flatMap { NSLocationInRange($0.character, characters) ? layout.glyphIndexForCharacter(at: $0.character) : nil }
        // The first change that ends at or after what is drawn, found by halves.
        var low = 0, high = all.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(all[middle].reach) < characters.location { low = middle + 1 } else { high = middle }
        }
        for hunk in all[low...] {
            if hunk.reach.location > NSMaxRange(characters) { break }
            let inFocus = hunk == focused || hunk.block == panelSelection
            for whole in hunk.added {
                // Words only: a space at either end gets no fill and no line.
                guard NSMaxRange(whole) <= text.length else { continue }
                var added = whole
                while added.length > 0, [32, 9].contains(text.character(at: added.location)) { added.location += 1; added.length -= 1 }
                while added.length > 0, [32, 9].contains(text.character(at: NSMaxRange(added) - 1)) { added.length -= 1 }
                let part = NSIntersectionRange(added, characters)
                guard part.length > 0 else { continue }
                if !inFocus, Self.isWholeLine(added, in: text) { continue }
                let partGlyphs = layout.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
                layout.enumerateLineFragments(forGlyphRange: partGlyphs) { lineRect, used, _, fragment, _ in
                    let piece = NSIntersectionRange(partGlyphs, fragment)
                    guard piece.length > 0 else { return }
                    var bounds = layout.boundingRect(forGlyphRange: piece, in: container)
                    guard bounds.width > 0 else { return }
                    if inFocus {
                        // The room of the old words, when on the first new character, is not the new words'.
                        if let room = self.room, !room.before, roomGlyph == piece.location {
                            let shift = room.width - room.advance
                            bounds.origin.x += shift
                            bounds.size.width -= shift
                        }
                        Theme.focusFill.setFill()
                        NSBezierPath(roundedRect: NSRect(x: bounds.minX + origin.x - 3, y: used.minY + origin.y + 1,
                                                         width: bounds.width + 6, height: used.height - 2),
                                     xRadius: 4, yRadius: 4).fill()
                    } else {
                        // Not under the space a wrapped line ends with.
                        var chars = layout.characterRange(forGlyphRange: piece, actualGlyphRange: nil)
                        while chars.length > 0, [32, 9].contains(text.character(at: NSMaxRange(chars) - 1)) { chars.length -= 1 }
                        guard chars.length > 0 else { return }
                        bounds = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: chars, actualCharacterRange: nil), in: container)
                        let glyph = piece.location
                        let baseline = lineRect.minY + layout.location(forGlyphAt: glyph).y
                        Theme.addedUnderline.setFill()
                        NSRect(x: bounds.minX + origin.x, y: baseline + origin.y + 3, width: bounds.width, height: 1).fill()
                    }
                }
            }
        }
        // The old words of the change in focus, in the room the layout left for them.
        if let room, let roomGlyph, NSLocationInRange(room.character, characters) {
            let fragment = layout.lineFragmentRect(forGlyphAt: roomGlyph, effectiveRange: nil)
            let used = layout.lineFragmentUsedRect(forGlyphAt: roomGlyph, effectiveRange: nil)
            let x = fragment.minX + layout.location(forGlyphAt: roomGlyph).x + origin.x
            let baseline = fragment.minY + layout.location(forGlyphAt: roomGlyph).y + origin.y
            let own = storage.attributedSubstring(from: NSRange(location: room.character, length: 1))
            let boxX = room.before ? x + room.advance : x
            let box = NSRect(x: boxX, y: used.minY + origin.y + 1, width: room.oldWidth + 6, height: used.height - 2)
            Theme.removedFill.setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            let font = (own.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? Theme.font
            NSAttributedString(string: room.old, attributes: [.font: font, .foregroundColor: Theme.removedText])
                .draw(with: NSRect(x: boxX + 3, y: baseline, width: room.oldWidth + 2, height: font.pointSize * 2), options: [])
            Theme.removedText.setFill()
            NSRect(x: boxX + 3, y: (baseline - font.xHeight / 2).rounded() , width: room.oldWidth, height: 1).fill()
            // The character whose room it is, drawn here: the layout gave it no glyph of its own.
            if own.string != " " {
                let ownX = room.before ? x : x + room.width - room.advance
                own.draw(with: NSRect(x: ownX, y: baseline, width: room.advance + 2, height: font.pointSize * 2), options: [])
            }
        }
    }

    /// An added range that is a whole line of text: from the start of the line, or after its list,
    /// quote or heading marker, to its end.
    static func isWholeLine(_ range: NSRange, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: range.location, length: 0))
        guard NSMaxRange(range) >= contentsEnd, range.location - line.location <= 8 else { return false }
        let markers = CharacterSet(charactersIn: " \t-*+>#.)[]xX0123456789")
        let before = text.substring(with: NSRange(location: line.location, length: range.location - line.location))
        return before.unicodeScalars.allSatisfy { markers.contains($0) }
    }

    /// Over the text, for a part of the view being drawn: the bars in the margin, the one of the
    /// change in focus stronger, and a short red dash where lines were only removed.
    func drawMargin(in dirtyRect: NSRect) {
        placeCard()
        guard !blocks.isEmpty, let view, let layout = view.layoutManager, let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        // Whole lines, a line more on each side, without laying out more than is drawn.
        let lines = NSRect(x: 0, y: dirtyRect.minY - origin.y - Theme.lineHeight,
                           width: container.size.width, height: dirtyRect.height + 2 * Theme.lineHeight)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: lines, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // The text view clips its drawing to the text; the bars are left of it, in the part being drawn.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.resetClip()
        NSBezierPath(rect: dirtyRect.intersection(view.bounds)).setClip()
        let focusBlock = focusIndex.map { hunks[$0].block }
        var index = firstBlock(endingAfter: characters.location)
        while index < blocks.count, blocks[index].lines.location <= NSMaxRange(characters) {
            let block = blocks[index]
            let inFocus = index == focusBlock || index == panelSelection
            index += 1
            if let bar = bar(of: block) {
                (inFocus ? Theme.changeBar : Theme.quietBar).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            } else if let dash = dash(of: block) {
                let lit = inFocus || block.removed.contains { $0 == hovered }
                Theme.removedMark.setFill()
                NSBezierPath(roundedRect: lit ? dash.insetBy(dx: -1, dy: -0.5) : dash, xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    /// Where the bars sit: half way across the 16 pt left of the column, wherever it is centred.
    private func barX() -> CGFloat? {
        view.flatMap(Self.barX(in:))
    }

    /// The same, for any view of the text: the bars of what was sent sit there too (SentMarks.swift).
    package static func barX(in view: NSTextView) -> CGFloat? {
        guard let container = view.textContainer else { return nil }
        return view.textContainerOrigin.x + ((container as? ColumnContainer)?.columnLeft ?? 0) - Theme.textInset.width / 2 - 1.5
    }

    /// The bar of a change in the margin, in the view's coordinates; nil for lines only removed.
    package func bar(of block: ChangeDiff.Block) -> NSRect? {
        guard block.lines.length > 0, let view, let layout = view.layoutManager, let x = barX() else { return nil }
        let partGlyphs = layout.glyphRange(forCharacterRange: block.lines, actualCharacterRange: nil)
        guard partGlyphs.length > 0 else { return nil }
        let top = layout.lineFragmentUsedRect(forGlyphAt: partGlyphs.location, effectiveRange: nil).minY
        let bottom = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(partGlyphs) - 1, effectiveRange: nil).maxY
        return NSRect(x: x, y: top + view.textContainerOrigin.y + 1, width: 3, height: bottom - top - 2)
    }

    /// The short red dash of lines only removed, in the margin where they were, in the view's coordinates.
    package func dash(of block: ChangeDiff.Block) -> NSRect? {
        guard block.lines.length == 0, let view, let layout = view.layoutManager, let container = view.textContainer,
              let x = barX(), let y = Self.gap(block.lines.location, in: layout, container: container) else { return nil }
        return NSRect(x: x + 1.5 - 5.5, y: y + view.textContainerOrigin.y - 1, width: 11, height: 2)
    }

    /// Where lines only removed were, in the text container: halfway between the line before and the line after.
    private static func gap(_ index: Int, in layout: NSLayoutManager, container: NSTextContainer) -> CGFloat? {
        guard let spot = spot(index, in: layout, container: container) else { return nil }
        guard index > 0, let length = layout.textStorage?.length, index <= length else { return spot.line.minY }
        let before = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: index - 1), effectiveRange: nil)
        return before.maxY <= spot.line.minY ? (before.maxY + spot.line.minY) / 2 : spot.line.maxY
    }

    // MARK: Pointer

    /// The lines only removed drawn on screen, with where the pointer finds each dash, in the
    /// view's coordinates, and the line its label opens under: the gap where the lines were.
    private func visibleRemovals() -> [(removal: ChangeDiff.Removal, mark: NSRect, line: NSRect)] {
        guard let view, !blocks.isEmpty, let layout = view.layoutManager, let container = view.textContainer,
              let storage = view.textStorage else { return [] }
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        var characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        if NSMaxRange(characters) >= storage.length { characters.length += 1 } // the end of the text
        var result: [(ChangeDiff.Removal, NSRect, NSRect)] = []
        var index = firstBlock(endingAfter: characters.location)
        let left = origin.x + ConflictBoxes.columnLeft(container)
        while index < blocks.count, blocks[index].lines.location <= NSMaxRange(characters) {
            let block = blocks[index]
            index += 1
            guard let removal = block.removed.first, NSLocationInRange(removal.range.location, characters),
                  let dash = dash(of: block) else { continue }
            result.append((removal, dash.insetBy(dx: -6, dy: -5), NSRect(x: left, y: dash.midY, width: 0, height: 0)))
        }
        return result
    }

    /// The pointer moved, or left the view (nil). True when it is over a red mark: its text shows.
    package func hover(at point: NSPoint?) -> Bool {
        let hit = point.flatMap { point in visibleRemovals().first { $0.mark.contains(point) } }
        guard let hit else {
            if hovered != nil {
                hovered = nil
                hideLabel()
                view?.needsDisplay = true
            }
            return false
        }
        if hit.removal != hovered {
            hovered = hit.removal
            showLabel(for: hit.removal, mark: hit.mark, line: hit.line)
            view?.needsDisplay = true
        }
        return true
    }

    /// A click. True when it was on a red dash, whose lines are put back, or on a bar, whose change
    /// comes in focus with the card's keys. A click in the text gives the keys back to it, and puts
    /// the change it lands in in focus.
    func click(at point: NSPoint) -> Bool {
        guard !blocks.isEmpty else { return false }
        if let hit = blocks.firstIndex(where: { bar(of: $0)?.insetBy(dx: -5, dy: 0).contains(point) == true }),
           let first = hunks.firstIndex(where: { $0.block == hit }) {
            focus(first, activate: true)
            return true
        }
        guard visibleRemovals().contains(where: { $0.mark.contains(point) }) else {
            clickedText(at: point)
            return false
        }
        // Marks moved along with the last edit may be a little off: found again before a put back.
        computeNow()
        guard let hit = visibleRemovals().first(where: { $0.mark.contains(point) }) else { return false }
        putBack(hit.removal)
        return true
    }

    /// Replaces what took the removed text's place with it: an ordinary edit, one undo step. False
    /// when nothing changed.
    @discardableResult
    package func putBack(_ removal: ChangeDiff.Removal) -> Bool {
        guard let view, view.isEditable, !view.hasMarkedText(), let storage = view.textStorage,
              NSMaxRange(removal.range) <= storage.length else { return false }
        hideLabel()
        hovered = nil
        // A note is never part of a change: one inside what took the removed text's place stays,
        // after the text put back, before its line end.
        var text = removal.text
        let current = storage.string as NSString
        let inside = (view.content?.styledNotes() ?? []).filter {
            $0.range.location >= removal.range.location && NSMaxRange($0.range) <= NSMaxRange(removal.range)
        }
        if !inside.isEmpty {
            let comments = inside.map { current.substring(with: $0.range) }.joined()
            let replaced = current.substring(with: removal.range)
            if text.isEmpty, replaced.last?.isNewline == true {
                // A whole line removed that holds a note: the note stays on a line of its own.
                text = comments + String(replaced.last!)
            } else {
                let end = text.last?.isNewline == true ? text.index(before: text.endIndex) : text.endIndex // "\r\n" is one Character
                text.insert(contentsOf: comments, at: end)
            }
        }
        view.breakUndoCoalescing()
        guard replace(removal.range, with: text) else { return false }
        view.breakUndoCoalescing()
        if storage.length <= TextContent.immediateLimit { view.content?.restyleNow() }
        let caret = removal.range.location + (text as NSString).length
        view.arm(caret: caret)
        view.scrollRangeToVisible(NSRange(location: caret, length: 0))
        return true
    }

    /// True while either `replace` method writes to storage, including during undo and redo.
    /// `storageEdited` schedules a diff for these replacements, bypassing the path that
    /// follows user typing and can fold it into the baseline.
    private var puttingBack = false
    /// The tables of contents ignore edits from Put Back, disk merges, and Take Theirs,
    /// including their undo and redo.
    package var isPuttingBack: Bool { puttingBack }

    /// Puts back, or undoes that, as one undo step named "Put Back", whose undo and redo come here
    /// too: so that the mark of what was put back comes back with an undo.
    @discardableResult
    private func replace(_ range: NSRange, with text: String) -> Bool {
        guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return false }
        let previous = (storage.string as NSString).substring(with: range)
        let undo = view.undoManager
        undo?.disableUndoRegistration()
        let allowed = view.shouldChangeText(in: range, replacementString: text)
        if allowed {
            puttingBack = true
            storage.replaceCharacters(in: range, with: text)
            puttingBack = false
            view.didChangeText()
        }
        undo?.enableUndoRegistration()
        guard allowed else { return false }
        let back = NSRange(location: range.location, length: (text as NSString).length)
        undo?.registerUndo(withTarget: self) { $0.replace(back, with: previous) }
        undo?.setActionName("Put Back")
        return true
    }

    /// Edits that are not typing: the host's, such as a write on disk merged into the text. Made as
    /// one undo step named `name`, whose undo and redo come here too, so they are never taken for
    /// typing: with a baseline they show as changes. The selection and the line at the top of the
    /// window stay with the text around them. The ranges are of the text now, in order, apart.
    @discardableResult
    package func replace(_ edits: [(range: NSRange, text: String)], named name: String) -> Bool {
        guard let view, let storage = view.textStorage, !edits.isEmpty, !view.hasMarkedText() else { return false }
        var end = 0
        for edit in edits {
            guard edit.range.location >= end, NSMaxRange(edit.range) <= storage.length else { return false }
            end = NSMaxRange(edit.range)
        }
        let current = storage.string as NSString
        let previous = edits.map { current.substring(with: $0.range) }
        let selection = view.selectedRanges.map(\.rangeValue)
        let top = topOfWindow()
        let undo = view.undoManager
        view.breakUndoCoalescing()
        undo?.disableUndoRegistration()
        // One range at a time: asked for all of them at once, on a 650 KB text, the view took 27 ms.
        let allowed = edits.allSatisfy { view.shouldChangeText(in: $0.range, replacementString: $0.text) }
        if allowed {
            puttingBack = true
            // One notification for all of them: the conflicts follow each edit on its own.
            view.conflictBoxes?.isBatching = true
            storage.beginEditing()
            for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
            storage.endEditing()
            view.conflictBoxes?.isBatching = false
            view.conflictBoxes?.follow(edits)
            puttingBack = false
            view.didChangeText()
        }
        undo?.enableUndoRegistration()
        guard allowed else { return false }
        view.breakUndoCoalescing()
        // Styled before the window is put back in place: styling hides markers, and a long link
        // or note above the window takes fewer rows once it is styled.
        if storage.length <= TextContent.immediateLimit { view.content?.restyleNow() }
        let lengths = edits.map { ($0.text as NSString).length }
        func moved(_ position: Int) -> Int {
            var delta = 0
            for (index, edit) in edits.enumerated() {
                if edit.range.length == 0 {
                    guard edit.range.location <= position else { break }
                } else if NSMaxRange(edit.range) > position {
                    if edit.range.location < position { return edit.range.location + delta }
                    break
                }
                delta += lengths[index] - edit.range.length
            }
            return position + delta
        }
        view.setSelectedRanges(selection.map { range in
            let start = moved(range.location)
            return NSValue(range: NSRange(location: start, length: max(0, moved(NSMaxRange(range)) - start)))
        }, affinity: .downstream, stillSelecting: false)
        if let top {
            let target = (index: moved(top.index), offset: top.offset)
            scroll(top: target)
            // A large text is styled off the main thread. Restore the position again once styling is done
            // because the layout may shift. Skip this if the text, selection or user's scroll changed.
            if let content = view.content, !content.isStyled {
                let generation = content.generation, selected = view.selectedRanges, scrolls = view.userScrolls
                content.whenStyled.append { [weak self, weak content, weak view] in
                    guard let content, let view, content.generation == generation, view.selectedRanges == selected,
                          view.userScrolls == scrolls else { return }
                    self?.scroll(top: target)
                }
            }
        }
        var delta = 0
        var back: [(range: NSRange, text: String)] = []
        for (index, edit) in edits.enumerated() {
            back.append((NSRange(location: edit.range.location + delta, length: lengths[index]), previous[index]))
            delta += lengths[index] - edit.range.length
        }
        undo?.registerUndo(withTarget: self) { $0.replace(back, named: name) }
        undo?.setActionName(name)
        return true
    }

    /// The first character of the row at the top of the window, and how far the window is scrolled
    /// past the top of that row. nil at the very top: the window stays there.
    package func topOfWindow() -> (index: Int, offset: CGFloat)? {
        guard let view, let layout = view.layoutManager, let container = view.textContainer,
              let clip = view.enclosingScrollView?.contentView, let length = view.textStorage?.length, length > 0 else { return nil }
        let y = view.convert(clip.bounds.origin, from: clip).y - view.textContainerOrigin.y
        guard y > 0 else { return nil }
        var row = NSRange()
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndex(for: NSPoint(x: 0, y: y), in: container), effectiveRange: &row)
        return (layout.characterIndexForGlyph(at: row.location), y - fragment.minY)
    }

    package func scroll(top: (index: Int, offset: CGFloat)) {
        guard let view, let layout = view.layoutManager, let clip = view.enclosingScrollView?.contentView,
              let length = view.textStorage?.length, length > 0 else { return }
        let index = min(top.index, length - 1)
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        view.sizeToFit()
        let point = view.convert(NSPoint(x: 0, y: fragment.minY + top.offset + view.textContainerOrigin.y), to: clip)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: point.y), size: clip.bounds.size)).origin)
        view.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    // MARK: What was there

    private func hideLabel() {
        label?.removeFromSuperview()
        label = nil
    }

    /// What a removal held, as a reader would say it.
    static func shown(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        if lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            if text.contains("\n") { return lines.count > 1 ? "\(lines.count) empty lines" : "A line break" }
            return text.count == 1 ? "A space" : "\(text.count) spaces"
        }
        var shown = lines.prefix(8).map { $0.count > 120 ? String($0.prefix(120)) + "…" : $0 }
        if lines.count > 8 { shown.append("… \(lines.count - 8) more lines") }
        return shown.joined(separator: "\n")
    }

    /// Under the line of the mark, so that the text above, which it is read against, stays in
    /// view; above the line when there is no room under it.
    package func showLabel(for removal: ChangeDiff.Removal, mark: NSRect, line: NSRect) {
        guard let view else { return }
        hideLabel()
        let text = NSTextField(wrappingLabelWithString: Self.shown(removal.text))
        text.font = Theme.font
        text.textColor = .labelColor
        text.preferredMaxLayoutWidth = 380
        var fields = [text]
        if view.isEditable {
            let hint = NSTextField(labelWithString: "Click to put it back")
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .tertiaryLabelColor
            fields.append(hint)
        }
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 9, bottom: 7, right: 9)
        let box = RemovedLabel()
        stack.frame.size = NSSize(width: ceil(stack.fittingSize.width) + 4, height: ceil(stack.fittingSize.height))
        box.addSubview(stack)
        let size = stack.frame.size
        let visible = view.visibleRect
        // Under a rule (a line of no height), from the left of the text: its lines started there.
        let left = line.height == 0 ? line.minX - 9 : mark.midX - 14
        let x = min(max(left, visible.minX + 4), visible.maxX - size.width - 4)
        var y = line.maxY + 4
        if y + size.height > visible.maxY { y = max(visible.minY, line.minY - size.height - 4) }
        box.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        view.addSubview(box)
        label = box
    }

    /// For the checks: the old words drawn before the change in focus, or nil.
    package var oldWordsShown: String? { room?.old }

    /// For the checks: where the pointer finds the dashes of lines only removed on screen, in the view's coordinates.
    package func rules() -> [NSRect] {
        visibleRemovals().filter { hit in blocks.contains { $0.lines.length == 0 && $0.removed.contains(hit.removal) } }.map(\.mark)
    }

    /// For the checks: where the label of the removal under the pointer is, in the view's coordinates.
    package var labelFrame: NSRect? { label?.frame }

    /// For the checks and `--render --hover`: shows the text of the nth removal, counted from the top.
    package func showLabel(removal number: Int) -> Bool {
        computeNow()
        guard let hit = visibleRemovals().dropFirst(number).first else { return false }
        hovered = hit.removal
        showLabel(for: hit.removal, mark: hit.mark, line: hit.line)
        return true
    }

    // MARK: Going from change to change

    /// The next change in focus, or the one before, round from the end, with the caret at its
    /// start, scrolled into view, and the bar open under it. With the bar closed: the change at or
    /// after the caret, or the last one before it, round from the end.
    func go(forward: Bool) {
        computeNow()
        let all = hunks
        guard !all.isEmpty, let view else { return NSSound.beep() }
        if let current = focusIndex { return focus((current + (forward ? 1 : all.count - 1)) % all.count, activate: true) }
        let caret = view.selectedRange().location
        let index = forward ? all.firstIndex { NSMaxRange($0.range) > caret || $0.range.location >= caret } ?? 0
            : all.lastIndex { $0.range.location < caret } ?? all.count - 1
        focus(index, activate: true)
    }
}

/// What a red mark holds, on a card over the text.
private final class RemovedLabel: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.windowBackgroundColor.setFill()
        card.fill()
        NSColor.separatorColor.setStroke()
        card.lineWidth = 1
        card.stroke()
    }
}

extension Theme {
    /// The bar of the change in focus.
    static let changeBar = NSColor(name: "plainChangeBar") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 1)
            : NSColor(srgbRed: 0.176, green: 0.643, blue: 0.306, alpha: 1)
    }
    /// The dash of lines only removed.
    static let removedMark = NSColor(name: "plainRemovedMark") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.937, green: 0.357, blue: 0.357, alpha: 1)
            : NSColor(srgbRed: 0.820, green: 0.141, blue: 0.184, alpha: 1)
    }
}

// MARK: What a host app sets and reads

extension PlainEditorView: NSMenuItemValidation {
    package var changeMarks: ChangeMarks {
        if let marks = textView.changeMarks { return marks }
        let marks = ChangeMarks(view: textView)
        textView.changeMarks = marks
        return marks
    }

    /// A text to compare with: the view then shows, over its own text, what changed since. Added
    /// or changed words on a soft green tint, a small red mark where text was removed (the pointer
    /// over it shows the text, a click puts it back, one undo step), a bar in the margin by each
    /// change. The marks follow typing. Nil at first; nil clears every mark. The text itself never
    /// changes because of a mark.
    public var baseline: String? {
        get { textView.changeMarks?.baseline }
        set {
            guard newValue != nil || textView.changeMarks != nil else { return }
            changeMarks.baseline = newValue
        }
    }

    /// Edits the host makes in the text that are not the user's typing, such as another program's
    /// write merged into it: one undo step named `undoName`. With a baseline they show as changes,
    /// never as typing, and so do their undo and redo. The selection and the line at the top of the
    /// window stay with the text around them. `edits` are ranges of the text now, in UTF-16 units,
    /// in order and apart, with the text that replaces each. False, and nothing changes, when they
    /// do not fit the text or text is being composed.
    @discardableResult
    public func apply(_ edits: [(range: NSRange, text: String)], undoName: String) -> Bool {
        changeMarks.replace(edits, named: undoName)
    }

    /// How many changes the view shows: runs of lines that differ from the baseline, one bar each.
    /// Zero without a baseline.
    public var changeCount: Int { textView.changeMarks?.blocks.count ?? 0 }

    /// Called when `changeCount` changes: a baseline set or cleared, an edit, a put back.
    public var onChangesChange: (() -> Void)? {
        get { textView.changeMarks?.onChange }
        set { changeMarks.onChange = newValue }
    }

    /// Who made the changes, for the card beside the one in focus: "Claude changed this". Nil: "Changed on disk".
    public var changesWriter: String? {
        get { textView.changeMarks?.writer }
        set {
            guard newValue != changesWriter else { return }
            changeMarks.writer = newValue
            changeMarks.reviewChanged()
        }
    }

    /// Called when Keep on the card made one change seen, with the baseline that now holds it.
    public var onKeep: ((String) -> Void)? {
        get { textView.changeMarks?.onKept }
        set { changeMarks.onKept = newValue }
    }

    /// Lines added and removed since the baseline, as git counts them.
    public var changedLines: (added: Int, removed: Int) { textView.changeMarks?.lineCounts ?? (0, 0) }

    /// The caret to the next change, scrolled into view, round to the first after the last.
    @objc public func nextChange(_ sender: Any?) {
        textView.changeMarks?.go(forward: true) ?? NSSound.beep()
    }

    /// The caret to the change before, round to the last before the first.
    @objc public func previousChange(_ sender: Any?) {
        textView.changeMarks?.go(forward: false) ?? NSSound.beep()
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(nextChange(_:)) || item.action == #selector(previousChange(_:)) { return changeCount > 0 }
        if item.action == #selector(nextConflict(_:)) || item.action == #selector(previousConflict(_:)) { return !conflicts.isEmpty }
        return true
    }
}
