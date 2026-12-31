import Foundation
#if os(macOS)
import AppKit
#endif

/// Lines where the user's edits and another version of the text (a write on disk) touch, which the
/// host could not merge. The user's lines stay in the text, with an amber bar left of them and the
/// words that differ underlined; under them a box shows both versions as a word diff, with "Keep
/// yours" and "Take Claude's". The box is drawn in room the layout leaves under the lines: it is never
/// part of the text.
public struct Conflict: Equatable, Sendable {
    /// Given by the host, to know the conflict again.
    public let id: Int
    /// The user's lines in the text, in UTF-16 units, each with its line end. Moves with the text.
    public var range: NSRange
    /// The other version of those lines.
    public let theirs: String
    /// Who wrote it: "Claude" or "Codex". nil for a writer Plain does not know: the box says "the disk".
    public let writer: String?

    public init(id: Int, range: NSRange, theirs: String, writer: String? = nil) {
        self.id = id
        self.range = range
        self.theirs = theirs
        self.writer = writer
    }
}

#if os(macOS)
/// The open conflicts of one view: kept in step with the text, drawn, clicked, decided.
package final class ConflictBoxes {
    private weak var view: EditorTextView?
    package private(set) var conflicts: [Conflict] = []
    var onChange: (() -> Void)?
    private var observer: NSObjectProtocol?
    /// The choice held down: which conflict, and which choice.
    private var pressed: (id: Int, takeTheirs: Bool)?

    private static let gapAbove: CGFloat = 10
    private static let gapBelow: CGFloat = 20

    init(view: EditorTextView) {
        self.view = view
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: The list

    /// A new list: the old boxes go, the new ones take their room.
    func set(_ new: [Conflict]) {
        guard new != conflicts else { return }
        let before = anchors()
        conflicts = new.sorted { $0.range.location < $1.range.location }
        laidOut = laidOut.filter { id, _ in conflicts.contains { $0.id == id } }
        diffs = diffs.filter { id, _ in conflicts.contains { $0.id == id } }
        if let active, !conflicts.contains(where: { $0.id == active }) { self.active = nil }
        remember()
        if observer == nil, !conflicts.isEmpty, let storage = view?.textStorage {
            observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                              object: storage, queue: nil) { [weak self] _ in
                self?.storageEdited()
            }
        }
        relayout(before + anchors())
        onChange?()
    }

    /// The character whose line has the box under it: the last of the user's lines, or for none,
    /// the line end before where they were.
    private static func anchor(_ conflict: Conflict) -> Int {
        max(0, conflict.range.length > 0 ? NSMaxRange(conflict.range) - 1 : conflict.range.location - 1)
    }

    private func anchors() -> [Int] { conflicts.map(Self.anchor) }

    /// True while edits made in one batch go into the text: they are followed one by one, in `follow`.
    var isBatching = false
    /// The text as it was after the last edit, while conflicts are open: what one notification of
    /// several edits replaced is read from it.
    private var previous: NSString?

    private func remember() {
        previous = conflicts.isEmpty ? nil : view?.textStorage.map { NSString(string: $0.string) }
    }

    /// The runs of lines that differ from `old` to `new`, as edits of the text before: where each
    /// run was, from `offset`, and how long it is now. nil when either has too many lines to diff quickly.
    private static func lineEdits(from old: String, to new: String, at offset: Int) -> [(range: NSRange, length: Int)]? {
        func lines(_ text: String) -> [String] {
            var result: [String] = [], line = ""
            for character in text {
                line.append(character)
                if character.isNewline { result.append(line); line = "" }
            }
            if !line.isEmpty { result.append(line) }
            return result
        }
        let a = lines(old), b = lines(new)
        guard a.count <= 5000, b.count <= 5000 else { return nil }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let index, _, _): removed.insert(index)
            case .insert(let index, _, _): inserted.insert(index)
            }
        }
        var edits: [(range: NSRange, length: Int)] = []
        var i = 0, j = 0, position = offset
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, !removed.contains(i), !inserted.contains(j) {
                position += a[i].utf16.count
                i += 1; j += 1
                continue
            }
            let fromOld = i, fromNew = j
            while (i < a.count && removed.contains(i)) || (j < b.count && inserted.contains(j)) {
                if i < a.count && removed.contains(i) { i += 1 } else { j += 1 }
            }
            // A run of lines each changed in place (Replace All on a list): one edit per line, so a
            // conflict on one of them keeps its edges. Otherwise one edit, less what both ends keep.
            if i - fromOld == j - fromNew {
                for (old, new) in zip(a[fromOld..<i], b[fromNew..<j]) {
                    edits.append((NSRange(location: position, length: old.utf16.count), new.utf16.count))
                    position += old.utf16.count
                }
                continue
            }
            let old = Array(a[fromOld..<i].joined().utf16), new = Array(b[fromNew..<j].joined().utf16)
            var head = 0
            while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
            var tail = 0
            while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
            edits.append((NSRange(location: position + head, length: old.count - head - tail), new.count - head - tail))
            position += old.count
        }
        return edits
    }

    /// Where a conflict's range is once `old` is replaced by `length` units. It moves with an edit
    /// before it, and takes in an edit that meets it: typing at the start of its lines, inside them,
    /// or across their edge. Typing on the following line stays outside the conflict.
    private static func moved(_ range: NSRange, through old: NSRange, length: Int) -> NSRange {
        let delta = length - old.length
        let start = range.location, end = NSMaxRange(range)
        if NSMaxRange(old) < start || (NSMaxRange(old) == start && old.length > 0) {
            return NSRange(location: start + delta, length: range.length)
        }
        if old.location > end || (old.location == end && range.length > 0) { return range }
        let from = min(start, old.location)
        return NSRange(location: from, length: max(0, max(end, NSMaxRange(old)) + delta - from))
    }

    /// Edits made in one batch, as a merge or its undo puts them in: each conflict moves through
    /// each of them. The ranges are of the text before, in order, apart.
    func follow(_ edits: [(range: NSRange, text: String)]) {
        guard !conflicts.isEmpty else { return }
        let before = anchors()
        for edit in edits.reversed() {
            let length = (edit.text as NSString).length
            for index in conflicts.indices {
                conflicts[index].range = Self.moved(conflicts[index].range, through: edit.range, length: length)
            }
        }
        remember()
        let touched = before + anchors()
        DispatchQueue.main.async { [weak self] in self?.relayout(touched) }
    }

    private func storageEdited() {
        guard !conflicts.isEmpty, let storage = view?.textStorage, storage.editedMask.contains(.editedCharacters) else { return }
        // Any change of the text gives the keys back: a paste, a cut or an undo comes through the menus,
        // not keyDown, and an undo of a merge comes as a batch.
        activate(nil)
        guard !isBatching else { return }
        let edited = storage.editedRange, delta = storage.changeInLength
        let old = NSRange(location: edited.location, length: edited.length - delta)
        let text = storage.string as NSString
        var touched: [Int] = []
        for index in conflicts.indices {
            let range = conflicts[index].range
            touched.append(Self.anchor(conflicts[index]))
            // One notification for edits on both sides of it (find's Replace All, its undo and redo):
            // what changed is read line by line against the text before, and the conflict moves
            // through each run of lines that differs, rather than taking in the whole of it.
            if old.location < range.location, NSMaxRange(old) > NSMaxRange(range), let previous,
               previous.length == text.length - delta,
               let edits = Self.lineEdits(from: previous.substring(with: old), to: text.substring(with: edited), at: old.location) {
                conflicts[index].range = edits.reversed().reduce(range) { Self.moved($0, through: $1.range, length: $1.length) }
                continue
            }
            conflicts[index].range = Self.moved(range, through: old, length: edited.length)
        }
        remember()
        // Old places past the edit moved with it.
        touched = touched.map { $0 >= NSMaxRange(old) ? $0 + delta : min($0, edited.location) } + anchors()
        // Not while the storage is still processing the edit.
        DispatchQueue.main.async { [weak self] in self?.relayout(touched) }
    }

    /// The lines that have, or had, a box under them are laid out again.
    private func relayout(_ characters: [Int]) {
        guard let view, let layout = view.layoutManager, let storage = view.textStorage else { return }
        let text = storage.string as NSString
        for character in Set(characters) where text.length > 0 {
            let line = text.lineRange(for: NSRange(location: min(character, text.length - 1), length: 0))
            layout.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        }
        view.needsDisplay = true
    }

    // MARK: The word diff

    private enum Kind { case word, space, newline, mark }

    /// The text cut into words, runs of spaces, line ends and single marks, each with its place.
    private static func tokens(_ text: String) -> [(text: String, range: NSRange, kind: Kind)] {
        var result: [(text: String, range: NSRange, kind: Kind)] = []
        var offset = 0
        for character in text {
            let kind: Kind = character.isNewline ? .newline : character.isWhitespace ? .space
                : character.isLetter || character.isNumber || character == "_" ? .word : .mark
            let length = character.utf16.count
            if let last = result.last, last.kind == kind, kind == .word || kind == .space {
                result[result.count - 1].text.append(character)
                result[result.count - 1].range.length += length
            } else {
                result.append((String(character), NSRange(location: offset, length: length), kind))
            }
            offset += length
        }
        return result
    }

    /// The parts of `a` and of `b` that the other does not have: runs of changed words, with the
    /// spaces between them, never across a line end.
    private static func words(_ a: String, _ b: String, at offsets: (Int, Int)) -> (a: [NSRange], b: [NSRange]) {
        let ta = tokens(a), tb = tokens(b)
        guard ta.count <= 3000, tb.count <= 3000 else { return (whole(a, at: offsets.0), whole(b, at: offsets.1)) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in tb.map(\.text).difference(from: ta.map(\.text)) {
            switch change {
            case .remove(let index, _, _): removed.insert(index)
            case .insert(let index, _, _): inserted.insert(index)
            }
        }
        func runs(_ tokens: [(text: String, range: NSRange, kind: Kind)], _ changed: Set<Int>, _ offset: Int) -> [NSRange] {
            var result: [NSRange] = [], open: NSRange?
            for (index, token) in tokens.enumerated() {
                if token.kind == .space { continue }
                if token.kind != .newline, changed.contains(index) {
                    open = open.map { NSRange(location: $0.location, length: NSMaxRange(token.range) - $0.location) } ?? token.range
                } else if let run = open {
                    result.append(run)
                    open = nil
                }
            }
            if let open { result.append(open) }
            return result.map { NSRange(location: $0.location + offset, length: $0.length) }
        }
        return (runs(ta, removed, offsets.0), runs(tb, inserted, offsets.1))
    }

    /// Each line of a text, without its line end, as a run to fill: a line the other side does not have.
    private static func whole(_ text: String, at offset: Int) -> [NSRange] {
        lines(text).compactMap { line in
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let body = (line.text as NSString).range(of: trimmed)
            return NSRange(location: line.range.location + body.location + offset, length: body.length)
        }
    }

    private static func lines(_ text: String) -> [(text: String, range: NSRange)] {
        var result: [(text: String, range: NSRange)] = [], line = "", start = 0, offset = 0
        for character in text {
            line.append(character)
            offset += character.utf16.count
            if character.isNewline {
                result.append((line, NSRange(location: start, length: offset - start)))
                line = ""
                start = offset
            }
        }
        if !line.isEmpty { result.append((line, NSRange(location: start, length: offset - start))) }
        return result
    }

    /// Lines of `a` paired with lines of `b`, in order, each pair sharing at least one word, the most
    /// shared words in all, and of those the fewest words left unshared: index in `a` to index in `b`.
    /// Lines unpaired have no counterpart.
    private static func pair(_ a: [String], _ b: [String]) -> [Int: Int] {
        guard !a.isEmpty, !b.isEmpty else { return [:] }
        guard a.count * b.count <= 40_000 else { return Dictionary(uniqueKeysWithValues: (0..<min(a.count, b.count)).map { ($0, $0) }) }
        func words(_ line: String) -> Set<String> { Set(tokens(line).filter { $0.kind == .word }.map(\.text)) }
        let wa = a.map(words), wb = b.map(words)
        // A pair's worth: its shared words first, then fewer words of either line left out.
        func worth(_ i: Int, _ j: Int) -> Int {
            let shared = wa[i].intersection(wb[j]).count
            guard shared > 0 else { return 0 }
            return shared * 100_000 - min(99_999, wa[i].count + wb[j].count - 2 * shared)
        }
        // best[i][j]: the most worth pairing the first i lines of a with the first j of b.
        var best = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count {
            for j in 1...b.count {
                let pairing = worth(i - 1, j - 1)
                best[i][j] = max(best[i - 1][j], best[i][j - 1], pairing > 0 ? best[i - 1][j - 1] + pairing : 0)
            }
        }
        var pairs: [Int: Int] = [:], i = a.count, j = b.count
        while i > 0, j > 0 {
            let pairing = worth(i - 1, j - 1)
            if pairing > 0, best[i][j] == best[i - 1][j - 1] + pairing {
                pairs[i - 1] = j - 1
                i -= 1; j -= 1
            } else if best[i][j] == best[i - 1][j] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs
    }

    /// What differs between the user's lines and the lines from disk, in UTF-16 units of each.
    /// Mark unpaired lines whole and compare paired lines word by word.
    package static func wordDiff(_ mine: String, _ theirs: String) -> (mine: [NSRange], theirs: [NSRange]) {
        let a = lines(mine), b = lines(theirs)
        guard a.count <= 2000, b.count <= 2000 else { return (whole(mine, at: 0), whole(theirs, at: 0)) }
        func key(_ line: String) -> String { line.trimmingCharacters(in: .newlines) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.map({ key($0.text) }).difference(from: a.map({ key($0.text) })) {
            switch change {
            case .remove(let index, _, _): removed.insert(index)
            case .insert(let index, _, _): inserted.insert(index)
            }
        }
        var result: (mine: [NSRange], theirs: [NSRange]) = ([], [])
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, !removed.contains(i), !inserted.contains(j) {
                i += 1; j += 1
                continue
            }
            let fromA = i, fromB = j
            while i < a.count, removed.contains(i) { i += 1 }
            while j < b.count, inserted.contains(j) { j += 1 }
            let partA = a[fromA..<i], partB = b[fromB..<j]
            // Pair the user's lines with the disk lines in order, by shared words. Compare words
            // only within each pair, so a word never matches across lines.
            let pairs = pair(Array(partA.map(\.text)), Array(partB.map(\.text)))
            for (index, line) in partA.enumerated() where !pairs.keys.contains(index) {
                result.mine += whole(line.text, at: line.range.location)
            }
            let paired = Set(pairs.values)
            for (index, line) in partB.enumerated() where !paired.contains(index) {
                result.theirs += whole(line.text, at: line.range.location)
            }
            for (indexA, indexB) in pairs.sorted(by: { $0.key < $1.key }) {
                let lineA = partA[partA.startIndex + indexA], lineB = partB[partB.startIndex + indexB]
                let found = words(lineA.text, lineB.text, at: (lineA.range.location, lineB.range.location))
                result.mine += found.a
                result.theirs += found.b
            }
        }
        result.mine.sort { $0.location < $1.location }
        result.theirs.sort { $0.location < $1.location }
        return result
    }

    /// The user's current text in the conflict range.
    private func mine(_ conflict: Conflict) -> String {
        guard let text = view?.textStorage?.string as NSString?, NSMaxRange(conflict.range) <= text.length else { return "" }
        return text.substring(with: conflict.range)
    }

    /// The cached word diff, keyed by conflict ID and the user's current text.
    private var diffs: [Int: (mine: String, found: (mine: [NSRange], theirs: [NSRange]))] = [:]

    private func diff(_ conflict: Conflict) -> (mine: String, found: (mine: [NSRange], theirs: [NSRange])) {
        let mine = mine(conflict)
        if let known = diffs[conflict.id], known.mine == mine { return known }
        let found = (mine: mine, found: Self.wordDiff(mine, conflict.theirs))
        diffs[conflict.id] = found
        return found
    }

    // MARK: Layout

    /// The box has a title, rows for the user's lines and the disk lines, a rule and two choices.
    private static let inset: CGFloat = 6
    private static let inner: CGFloat = 8
    private static let labelWidth: CGFloat = 64
    private static let header: CGFloat = 30
    private static let rowsTop: CGFloat = 2
    private static let rowGap: CGFloat = 4
    private static let rowsBottom: CGFloat = 12
    private static let choiceTop: CGFloat = 6
    private static let choice: CGFloat = 32
    private static let choiceGap: CGFloat = 2

    /// The room left under a drawn line holding these characters, for the boxes anchored there.
    func room(for characters: NSRange, width: CGFloat) -> CGFloat {
        conflicts.reduce(0) { total, conflict in
            let anchor = Self.anchor(conflict)
            guard NSLocationInRange(anchor, characters) || (characters.length == 0 && anchor == characters.location) else { return total }
            return total + shown(conflict, width: width).height + Self.gapAbove + Self.gapBelow
        }
    }

    /// The font or the size of the text changed: each box is laid out again.
    func forgetHeights() { laidOut = [:] }

    /// One row of the box: its label and one version of the lines, laid out in its own column.
    private struct Row {
        let label: String
        /// Kept here: a layout manager does not keep its text.
        let storage: NSTextStorage
        let layout: NSLayoutManager
        let container: NSTextContainer
        let fills: [NSRange]
        let fill: NSColor
        let height: CGFloat
    }

    private struct Shown {
        let key: String
        let title: String
        let rows: [Row]
        let theirsName: String
        let height: CGFloat
    }

    private var laidOut: [Int: Shown] = [:]

    private static var boxFont: NSFont {
        NSFont(descriptor: Theme.font.fontDescriptor, size: max(9, Theme.font.pointSize - 1)) ?? Theme.font
    }

    private static func boxLine(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) + 8 }

    /// A conflict's box laid out at a width: the column's.
    private func shown(_ conflict: Conflict, width: CGFloat) -> Shown {
        let (mine, found) = diff(conflict)
        let key = "\(width) \(Theme.font.fontName) \(Theme.font.pointSize) \(mine)"
        if let known = laidOut[conflict.id], known.key == key { return known }
        let name = conflict.writer ?? "the disk"
        let several = Self.lines(mine).count > 1 || Self.lines(conflict.theirs).count > 1
        let title = "You and \(name) both changed \(several ? "these lines" : "this line")"
        let textWidth = max(40, width - 2 * (Self.inset + Self.inner) - Self.labelWidth)
        let rows = [Self.row("Yours", mine, found.mine, Theme.conflictMineFill, width: textWidth),
                    Self.row(conflict.writer ?? "On disk", conflict.theirs, found.theirs, Theme.conflictTheirsFill, width: textWidth)]
        let height = Self.inset + Self.header + Self.rowsTop + rows.map(\.height).reduce(0, +) + Self.rowGap
            + Self.rowsBottom + 1 + Self.choiceTop + 2 * Self.choice + Self.choiceGap + Self.inset
        let shown = Shown(key: key, title: title, rows: rows,
                          theirsName: conflict.writer.map { "Take \($0)’s" } ?? "Take the version on disk", height: height)
        laidOut[conflict.id] = shown
        return shown
    }

    /// The words of a conflict's box: its title, the labels of its rows, its two choices.
    package func captions(of conflict: Conflict) -> [String] {
        let shown = shown(conflict, width: Theme.columnWidth)
        return [shown.title] + shown.rows.map(\.label) + ["Keep yours", shown.theirsName]
    }

    private static func row(_ label: String, _ text: String, _ fills: [NSRange], _ fill: NSColor, width: CGFloat) -> Row {
        let font = boxFont, line = boxLine(font)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        var body = text
        if body.hasSuffix("\n") { body.removeLast() }
        let storage: NSTextStorage
        var drawnFills = fills
        if body.isEmpty {
            storage = NSTextStorage(string: "Removed", attributes: [
                .font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask),
                .foregroundColor: Theme.conflictDim, .paragraphStyle: paragraph])
            drawnFills = []
        } else {
            storage = NSTextStorage(string: body, attributes: [.font: font, .foregroundColor: Theme.conflictDim, .paragraphStyle: paragraph])
            let length = (body as NSString).length
            drawnFills = fills.compactMap { range in
                let part = NSIntersectionRange(range, NSRange(location: 0, length: length))
                return part.length > 0 ? part : nil
            }
            for range in drawnFills { storage.addAttribute(.foregroundColor, value: Theme.conflictStrong, range: range) }
        }
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        return Row(label: label, storage: storage, layout: layout, container: container, fills: drawnFills, fill: fill,
                   height: max(line + 4, ceil(used) + 4))
    }

    // MARK: Drawing

    /// Where each box is, in the view's coordinates, for the boxes under lines that are laid out
    /// within `rect`. Lays out nothing more.
    package func boxes(in rect: NSRect) -> [(conflict: Conflict, box: NSRect)] {
        guard !conflicts.isEmpty, let view, let layout = view.layoutManager, let container = view.textContainer,
              let storage = view.textStorage, storage.length > 0 else { return [] }
        let origin = view.textContainerOrigin
        let width = columnWidth(container)
        // Whole lines, and a box's height more above: a box hangs under its line.
        let tallest = conflicts.map { shown($0, width: width).height }.max() ?? 0
        let lines = NSRect(x: 0, y: rect.minY - origin.y - tallest - Theme.lineHeight, width: container.size.width,
                           height: rect.height + tallest + 2 * Theme.lineHeight)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: lines, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var found: [(Conflict, NSRect)] = []
        for conflict in conflicts {
            let anchor = Self.anchor(conflict)
            guard anchor < storage.length, NSLocationInRange(anchor, characters) || anchor == NSMaxRange(characters) else { continue }
            let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: anchor), effectiveRange: nil)
            // Boxes under the same line, one under the other, in order.
            let sharing = conflicts.filter { Self.anchor($0) == anchor }
            var top = fragment.maxY - room(for: NSRange(location: anchor, length: 1), width: width)
            for other in sharing {
                if other.id == conflict.id { break }
                top += shown(other, width: width).height + Self.gapAbove + Self.gapBelow
            }
            let box = NSRect(x: origin.x + Self.columnLeft(container), y: origin.y + top + Self.gapAbove,
                             width: width, height: shown(conflict, width: width).height)
            found.append((conflict, box))
        }
        return found
    }

    /// The text column's width: 80 characters, or the container less its padding when narrower.
    /// Lines of a table may be wider; boxes and marks keep to the column.
    package static func columnWidth(_ container: NSTextContainer) -> CGFloat {
        min(max(0, container.size.width - container.lineFragmentPadding - columnLeft(container)), Theme.columnWidth)
    }

    private func columnWidth(_ container: NSTextContainer) -> CGFloat { Self.columnWidth(container) }

    /// Where the text column's text starts, from the left of the container.
    package static func columnLeft(_ container: NSTextContainer) -> CGFloat {
        container.lineFragmentPadding + ((container as? ColumnContainer)?.columnLeft ?? 0)
    }

    /// Draw a thin amber underline where the user's text differs from the disk version.
    func drawUnderlines(glyphs: NSRange, at origin: NSPoint, in layout: NSLayoutManager) {
        guard !conflicts.isEmpty else { return }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        Theme.conflictUnderline.setFill()
        for conflict in conflicts where NSIntersectionRange(conflict.range, characters).length > 0 {
            for run in diff(conflict).found.mine {
                let part = NSIntersectionRange(NSRange(location: run.location + conflict.range.location, length: run.length), characters)
                guard part.length > 0 else { continue }
                let partGlyphs = layout.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
                layout.enumerateLineFragments(forGlyphRange: partGlyphs) { fragment, _, container, lineGlyphs, _ in
                    let piece = NSIntersectionRange(lineGlyphs, partGlyphs)
                    guard piece.length > 0 else { return }
                    let bounds = layout.boundingRect(forGlyphRange: piece, in: container)
                    let baseline = fragment.minY + layout.location(forGlyphAt: piece.location).y
                    NSRect(x: bounds.minX + origin.x, y: baseline + 3 + origin.y, width: bounds.width, height: 1).fill(using: .sourceOver)
                }
            }
        }
    }

    /// Draw the visible conflict boxes and the bar to the left of the user's lines.
    func draw(in dirtyRect: NSRect) {
        guard let view, !conflicts.isEmpty else { return }
        drawBars(in: dirtyRect)
        for (conflict, box) in boxes(in: dirtyRect.insetBy(dx: 0, dy: -32)) where box.insetBy(dx: -24, dy: -32).intersects(dirtyRect) {
            let shown = shown(conflict, width: box.width)
            let card = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = Theme.conflictShadow
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            shadow.shadowBlurRadius = 24
            shadow.set()
            Theme.conflictBoxFill.setFill()
            card.fill()
            NSGraphicsContext.restoreGraphicsState()
            Theme.conflictBoxEdge.setStroke()
            card.lineWidth = 1
            card.stroke()

            // The title, after an amber dot.
            let left = box.minX + Self.inset + Self.inner
            let title = NSAttributedString(string: shown.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.conflictDim])
            let titleSize = title.size()
            let titleY = box.minY + Self.inset + 6
            Theme.conflictBar.setFill()
            NSBezierPath(ovalIn: NSRect(x: left, y: titleY + (titleSize.height - 7) / 2, width: 7, height: 7)).fill()
            title.draw(at: NSPoint(x: left + 15, y: titleY))

            // In both rows, dim the common words and fill behind the words that differ.
            var top = box.minY + Self.inset + Self.header + Self.rowsTop
            for row in shown.rows {
                let label = NSAttributedString(string: row.label, attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.conflictDim])
                let font = Self.boxFont
                let textOrigin = NSPoint(x: left + Self.labelWidth, y: top + 2)
                // The text sits low in its line: the label and the fills follow its baseline.
                let baseline = row.layout.numberOfGlyphs > 0 ? row.layout.location(forGlyphAt: 0).y : Self.boxLine(font) - 6
                let labelFont = NSFont.systemFont(ofSize: 12)
                label.draw(at: NSPoint(x: left, y: textOrigin.y + baseline - labelFont.ascender))
                row.fill.setFill()
                for range in row.fills {
                    let glyphs = row.layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    row.layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                                       in: row.container) { rect, _ in
                        let y = rect.minY + textOrigin.y + baseline
                        let fill = NSRect(x: rect.minX + textOrigin.x - 4, y: y - font.ascender - 4,
                                          width: rect.width + 8, height: font.ascender - font.descender + 8)
                        NSBezierPath(roundedRect: fill, xRadius: 4, yRadius: 4).fill()
                    }
                }
                let all = row.layout.glyphRange(for: row.container)
                row.layout.drawGlyphs(forGlyphRange: all, at: textOrigin)
                top += row.height + Self.rowGap
            }

            // The rule, then the two choices.
            let choices = buttons(of: box)
            Theme.conflictDivider.setFill()
            NSRect(x: box.minX + Self.inset, y: choices[0].rect.minY - Self.choiceTop - 1, width: box.width - 2 * Self.inset, height: 1).fill()
            for (takeTheirs, rect) in choices {
                let lit = pressed.map { $0.id == conflict.id && $0.takeTheirs == takeTheirs } ?? (active == conflict.id && !takeTheirs)
                let selected = pressed.map { $0.id == conflict.id && $0.takeTheirs == takeTheirs } ?? !takeTheirs
                if view.isEditable, selected {
                    (lit ? Theme.conflictChoice : Theme.conflictIdleChoice).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
                }
                let white = view.isEditable && lit
                let name = NSAttributedString(string: takeTheirs ? shown.theirsName : "Keep yours", attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: white ? .medium : .regular),
                    .foregroundColor: !view.isEditable ? NSColor.tertiaryLabelColor : white ? NSColor.white : Theme.conflictChoiceText])
                let keys = NSAttributedString(string: takeTheirs ? "⌥↩" : "↩", attributes: [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: white ? NSColor.white.withAlphaComponent(0.75) : Theme.conflictDim])
                let nameSize = name.size(), keysSize = keys.size()
                name.draw(at: NSPoint(x: rect.minX + 10, y: rect.midY - nameSize.height / 2))
                keys.draw(at: NSPoint(x: rect.maxX - 10 - keysSize.width, y: rect.midY - keysSize.height / 2))
            }
        }
    }

    /// A thin amber bar in the change margin to the left of the user's lines in conflict.
    private func drawBars(in dirtyRect: NSRect) {
        guard let view, let layout = view.layoutManager, let container = view.textContainer, let storage = view.textStorage else { return }
        let origin = view.textContainerOrigin
        let x = origin.x + ((container as? ColumnContainer)?.columnLeft ?? 0) - Theme.textInset.width / 2 - 1.5
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // The text view clips its drawing to the text; the bar is left of it, in the part being drawn.
        NSGraphicsContext.current?.cgContext.resetClip()
        NSBezierPath(rect: dirtyRect.intersection(view.bounds)).setClip()
        Theme.conflictBar.setFill()
        for conflict in conflicts {
            var lines = conflict.range
            let text = storage.string as NSString
            while lines.length > 0, NSMaxRange(lines) <= text.length,
                  let scalar = UnicodeScalar(text.character(at: NSMaxRange(lines) - 1)), CharacterSet.newlines.contains(scalar) {
                lines.length -= 1
            }
            guard lines.length > 0, NSMaxRange(lines) <= storage.length else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: lines, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let top = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil, withoutAdditionalLayout: true).minY
            let bottom = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil, withoutAdditionalLayout: true).maxY
            let bar = NSRect(x: x, y: top + origin.y + 3, width: 3, height: bottom - top - 6)
            guard bar.height > 0, bar.intersects(dirtyRect) else { continue }
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    /// The two choices of a box, at its bottom: Keep yours, then Take theirs.
    package func buttons(of box: NSRect) -> [(takeTheirs: Bool, rect: NSRect)] {
        let theirs = NSRect(x: box.minX + Self.inset, y: box.maxY - Self.inset - Self.choice, width: box.width - 2 * Self.inset, height: Self.choice)
        let mine = theirs.offsetBy(dx: 0, dy: -(Self.choice + Self.choiceGap))
        return [(false, mine), (true, theirs)]
    }

    // MARK: Pointer

    /// Whether a point is over a box.
    func contains(_ point: NSPoint) -> Bool {
        boxes(in: NSRect(x: point.x, y: point.y, width: 1, height: 1)).contains { $0.box.contains(point) }
    }

    /// A mouse down. True when it was on a box: the box takes ↩ and ⌥↩. On a choice, it is held
    /// until the button is let go, and decides the conflict if that is over the same choice. A click
    /// anywhere else gives the keys back to the text.
    func click(at point: NSPoint) -> Bool {
        guard let view, let hit = boxes(in: NSRect(x: point.x, y: point.y, width: 1, height: 1)).first(where: { $0.box.contains(point) })
        else {
            activate(nil)
            return false
        }
        activate(hit.conflict.id)
        guard view.isEditable, let button = buttons(of: hit.box).first(where: { $0.rect.contains(point) }) else { return true }
        pressed = (hit.conflict.id, button.takeTheirs)
        view.setNeedsDisplay(hit.box)
        defer {
            pressed = nil
            view.setNeedsDisplay(hit.box)
        }
        guard let window = view.window else { return true }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let inside = button.rect.contains(view.convert(next.locationInWindow, from: nil))
            let lit = inside ? (hit.conflict.id, button.takeTheirs) : nil
            if (lit == nil) != (pressed == nil) {
                pressed = lit
                view.setNeedsDisplay(hit.box)
            }
            guard next.type == .leftMouseUp else { continue }
            if inside { decide(hit.conflict.id, takeTheirs: button.takeTheirs) }
            return true
        }
        return true
    }

    // MARK: Keys

    /// The box whose choices ↩ and ⌥↩ act on after a click or after going to it.
    /// Typing returns the keys to the text.
    package private(set) var active: Int?

    private func activate(_ id: Int?) {
        guard id != active else { return }
        active = id
        // One control has the keys at a time: the card of a change gives them up.
        if id != nil { view?.changeMarks?.selectionChanged() }
        view?.needsDisplay = true
    }

    /// The keys go elsewhere (the card of a change took them, or the selection changed): the box
    /// gives them back.
    func release() { activate(nil) }

    /// In an active box, ↩ keeps the user's lines and ⌥↩ takes the disk version. Esc returns the keys
    /// to the text. Other keys also return focus and pass through. False when the text should have the key.
    package func key(_ event: NSEvent) -> Bool {
        guard let id = active else { return false }
        guard let view, conflicts.contains(where: { $0.id == id }), !view.hasMarkedText() else {
            activate(nil)
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, modifiers) {
        case (36, []), (76, []):
            decide(id, takeTheirs: false)
        case (36, [.option]), (76, [.option]):
            decide(id, takeTheirs: true)
        case (53, []):
            activate(nil)
        default:
            activate(nil)
            return false
        }
        return true
    }

    // MARK: Deciding

    /// Take theirs: the user's lines are replaced by theirs, one undo step, not typing. Keep mine:
    /// the lines stay. Either way the box goes, and an undo brings it back. False when the
    /// conflict is not open or the text cannot be edited now.
    @discardableResult
    func decide(_ id: Int, takeTheirs: Bool) -> Bool {
        guard let view, view.isEditable, !view.hasMarkedText(), let storage = view.textStorage,
              let conflict = conflicts.first(where: { $0.id == id }), NSMaxRange(conflict.range) <= storage.length else { return false }
        let undo = view.undoManager
        view.breakUndoCoalescing()
        // Registered before the text changes: undone after the text is put back, the conflict comes
        // back with its place in that text. Only this one: the others may be of a later write.
        undo?.registerUndo(withTarget: self) { $0.reopen(conflict, in: undo) }
        if takeTheirs {
            // Through the marks, as a merge goes in: not typing, so with a baseline it shows as a change.
            let marks = view.changeMarks ?? ChangeMarks(view: view)
            view.changeMarks = marks
            guard marks.replace([(conflict.range, conflict.theirs)], named: "Take Theirs") else { return false }
        }
        set(conflicts.filter { $0.id != id })
        undo?.setActionName(takeTheirs ? "Take Theirs" : "Keep Mine")
        return true
    }

    /// Undo of a decision: the conflict is open again, the others as they are.
    private func reopen(_ conflict: Conflict, in undo: UndoManager?) {
        undo?.registerUndo(withTarget: self) { $0.close(conflict.id, in: undo) }
        set(conflicts.filter { $0.id != conflict.id } + [conflict])
    }

    /// Redo of a decision: the conflict is closed again.
    private func close(_ id: Int, in undo: UndoManager?) {
        guard let conflict = conflicts.first(where: { $0.id == id }) else { return }
        undo?.registerUndo(withTarget: self) { $0.reopen(conflict, in: undo) }
        set(conflicts.filter { $0.id != id })
    }

    // MARK: Going from conflict to conflict

    /// The caret to the start of the next conflict, or of the one before, round from the end; the
    /// lines and their box scrolled into view.
    func go(forward: Bool) {
        guard let view, !conflicts.isEmpty else { return NSSound.beep() }
        let caret = view.selectedRange().location
        let starts = conflicts.map(\.range.location)
        let target = forward ? (starts.first { $0 > caret } ?? starts[0]) : (starts.last { $0 < caret } ?? starts[starts.count - 1])
        guard let conflict = conflicts.first(where: { $0.range.location == target }) else { return }
        view.arm(caret: target)
        // The box takes ↩ and ⌥↩ until the user types or clicks in the text.
        activate(conflict.id)
        view.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(NSMaxRange(conflict.range) + 1, view.textStorage?.length ?? 0)))
        view.scrollRangeToVisible(conflict.range)
        if let box = boxes(in: view.visibleRect.union(view.firstRect(conflict.range))).first(where: { $0.conflict.id == conflict.id })?.box {
            view.scrollToVisible(box)
        }
        view.scrollRangeToVisible(NSRange(location: target, length: 0))
    }
}

private extension EditorTextView {
    /// Where a range's first line is, in the view's coordinates.
    func firstRect(_ range: NSRange) -> NSRect {
        guard let layout = layoutManager, let container = textContainer else { return .zero }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: range.location, length: max(1, range.length)), actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}

/// The conflict box colours in light and dark.
extension Theme {
    /// The bar to the left of the user's lines, and the dot by the box's title.
    static let conflictBar = NSColor(name: "plainConflictBar") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.898, green: 0.643, blue: 0.271, alpha: 1.0) : NSColor(srgbRed: 0.839, green: 0.541, blue: 0.118, alpha: 1.0)
    }
    /// The underline under the user's words that differ from the disk version.
    static let conflictUnderline = NSColor(name: "plainConflictUnderline") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.898, green: 0.643, blue: 0.271, alpha: 0.8) : NSColor(srgbRed: 0.839, green: 0.541, blue: 0.118, alpha: 0.9)
    }
    static let conflictBoxFill = NSColor(name: "plainConflictBoxFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.149, green: 0.153, blue: 0.169, alpha: 1.0) : NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 1.0)
    }
    static let conflictBoxEdge = NSColor(name: "plainConflictBoxEdge") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.1) : NSColor(srgbRed: 0.000, green: 0.000, blue: 0.000, alpha: 0.1)
    }
    static let conflictShadow = NSColor(name: "plainConflictShadow") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.clear : NSColor(srgbRed: 0.000, green: 0.000, blue: 0.000, alpha: 0.08)
    }
    /// The title, the labels and the words both versions have.
    static let conflictDim = NSColor(name: "plainConflictDim") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.553, green: 0.557, blue: 0.576, alpha: 1.0) : NSColor(srgbRed: 0.525, green: 0.525, blue: 0.545, alpha: 1.0)
    }
    /// The words that differ.
    static let conflictStrong = NSColor(name: "plainConflictStrong") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.949, green: 0.949, blue: 0.957, alpha: 1.0) : NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1.0)
    }
    /// Fill behind differing words: amber for the user's text, blue for the disk version.
    static let conflictMineFill = NSColor(name: "plainConflictMineFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.898, green: 0.643, blue: 0.271, alpha: 0.22) : NSColor(srgbRed: 0.839, green: 0.541, blue: 0.118, alpha: 0.18)
    }
    static let conflictTheirsFill = NSColor(name: "plainConflictTheirsFill") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.435, green: 0.659, blue: 0.969, alpha: 0.22) : NSColor(srgbRed: 0.184, green: 0.420, blue: 0.871, alpha: 0.14)
    }
    static let conflictDivider = NSColor(name: "plainConflictDivider") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.08) : NSColor(srgbRed: 0.000, green: 0.000, blue: 0.000, alpha: 0.08)
    }
    /// The selected choice of the box that takes ↩.
    static let conflictChoice = NSColor(name: "plainConflictChoice") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.192, green: 0.400, blue: 0.788, alpha: 1.0) : NSColor(srgbRed: 0.184, green: 0.420, blue: 0.871, alpha: 1.0)
    }
    /// A quiet grey for the selected choice while the text has keyboard focus.
    static let conflictIdleChoice = NSColor(name: "plainConflictIdleChoice") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.06) : NSColor(srgbRed: 0.000, green: 0.000, blue: 0.000, alpha: 0.05)
    }
    static let conflictChoiceText = NSColor(name: "plainConflictChoiceText") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.910, green: 0.910, blue: 0.918, alpha: 1.0) : NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1.0)
    }
}

// MARK: What a host app sets and reads

extension PlainEditorView {
    package var conflictBoxes: ConflictBoxes {
        if let boxes = textView.conflictBoxes { return boxes }
        let boxes = ConflictBoxes(view: textView)
        textView.conflictBoxes = boxes
        textView.typesetting.conflicts = boxes
        return boxes
    }

    /// The open conflicts, in the order of the text. Setting the list replaces the boxes; the
    /// ranges then move with the text. A decision, or its undo, changes the list too.
    public var conflicts: [Conflict] {
        get { textView.conflictBoxes?.conflicts ?? [] }
        set {
            guard !newValue.isEmpty || textView.conflictBoxes != nil else { return }
            conflictBoxes.set(newValue)
        }
    }

    /// Called when `conflicts` changes: set by the host, decided, or brought back by an undo.
    public var onConflictsChange: (() -> Void)? {
        get { textView.conflictBoxes?.onChange }
        set { conflictBoxes.onChange = newValue }
    }

    /// Keep yours or Take theirs on a conflict, as its choices do.
    @discardableResult
    public func decideConflict(_ id: Int, takeTheirs: Bool) -> Bool {
        textView.conflictBoxes?.decide(id, takeTheirs: takeTheirs) ?? false
    }

    /// The caret to the next conflict, its box in view, round to the first after the last.
    @objc public func nextConflict(_ sender: Any?) {
        textView.conflictBoxes?.go(forward: true) ?? NSSound.beep()
    }

    /// The caret to the conflict before, round to the last before the first.
    @objc public func previousConflict(_ sender: Any?) {
        textView.conflictBoxes?.go(forward: false) ?? NSSound.beep()
    }
}

#endif
