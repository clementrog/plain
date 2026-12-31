import Foundation

/// What Tab, ⇧Tab and ⌫ do on a list item or a task: the item goes one level in or out, with the
/// lines nested under it. Pure, like `ReturnEdit`, whose reading of a line's markers it uses: a
/// text, a selection and what the parser found in it in; one replacement and the selection after
/// it out. The text view makes the replacement as one undo step.
///
/// Not in front matter, tables or code. Tab and ⇧Tab move several selected items together. A
/// numbered list they change counts by one again, see `Steps.count`, and so does one his other
/// edits change, see `counted`.
package enum ListEdit {
    package enum Key { case tab, backtab, deleteBackward }

    package enum Outcome: Equatable {
        /// Not an item, or ⌫ not at the start of its text: the key does what it did before.
        case plain
        /// On an item that cannot go that way: nothing happens, no tab is typed.
        case still
        case change(FormatEdit.Change)
    }

    /// Whether the key may do something here, from the caret's line alone, before the text is
    /// styled: ⌫ is pressed often, and typing never waits on a parse it does not need. Tab and ⇧Tab
    /// with a selection over several lines: when the first one is an item.
    package static func mayTake(_ key: Key, selection: NSRange, text: NSString) -> Bool {
        if key != .deleteBackward, spansLines(selection, in: text) {
            return itemLine(selection: NSRange(location: selection.location, length: 0), text: text) != nil
        }
        guard let (_, found) = itemLine(selection: selection, text: text) else { return false }
        return key != .deleteBackward || (selection.length == 0 && selection.location == found.end)
    }

    /// What the key does. `styles` are the parser's, one per UTF-16 unit, and `body` where the text
    /// after the front matter starts.
    package static func outcome(_ key: Key, selection: NSRange, text: NSString, styles: [UInt64], codeBlocks: [CodeShape],
                                tables: [TableShape], body: Int) -> Outcome {
        guard mayTake(key, selection: selection, text: text), selection.location >= body else { return .plain }
        func setApart(_ line: NSRange) -> Bool {
            tables.contains(where: { NSLocationInRange(line.location, $0.range) || NSLocationInRange($0.range.location, line) })
                || codeBlocks.contains(where: { NSLocationInRange(line.location, $0.range) })
        }
        let code = codeBlocks.map(\.range)
        if key != .deleteBackward, spansLines(selection, in: text) {
            guard let tops = topItems(selection, in: text, setApart: setApart) else { return .plain }
            return several(key == .backtab, tops: tops, selection: selection, in: text, code: code)
        }
        guard let (line, found) = itemLine(selection: selection, text: text), let item = found.item, !setApart(line) else {
            return .plain
        }
        if key == .deleteBackward, indentColumns(item, in: text) == 0 {
            // At the top, ⌫ takes the marker, the box and the blanks after them; the text stays.
            let change = FormatEdit.Change(range: NSRange(item.markerStart..<found.end), text: "",
                                           selection: NSRange(location: item.markerStart, length: 0))
            var steps = Steps(text, selection: selection, code: code)
            steps.apply([Edit(range: change.range, text: "")])
            // The numbered lists next to it count: the items above it, now a list of their own, or
            // two lists an empty bullet stood between, now one.
            var lists = around(change.range.location, change.range.location, in: steps.text, code: steps.code)
            if let number = item.number {
                // The item below takes its number.
                lists.append(Count(start: lineEnd(line, in: text) - change.range.length,
                                   level: Level(depth: found.depth, indent: 0, delimiter: item.delimiter), first: number,
                                   changed: change.range.location))
            }
            steps.count(lists)
            return .change(steps.change ?? change)
        }
        var steps = Steps(text, selection: selection, code: code)
        guard steps.move(key != .tab, line: line, found: found) else { return .still }
        return steps.change.map { .change($0) } ?? .still
    }

    /// ⌘⌫ with the caret at the end of an item or a task, which would leave its line empty: the line goes
    /// with its line end, and the caret is at the end of the line above, or stays when there is none.
    /// Nil anywhere else, where the key does what it does on a Mac.
    package static func rowDeletion(selection: NSRange, text: NSString, codeBlocks: [CodeShape], tables: [TableShape],
                                    body: Int) -> FormatEdit.Change? {
        guard mayDeleteRow(selection: selection, text: text), let (line, _) = itemLine(selection: selection, text: text),
              line.location >= body, !tables.contains(where: { NSLocationInRange(line.location, $0.range) }),
              !codeBlocks.contains(where: { NSLocationInRange(line.location, $0.range) }) else { return nil }
        var range = text.lineRange(for: line)
        if line.location > body {
            let above = contents(of: text.lineRange(for: NSRange(location: line.location - 1, length: 0)), in: text)
            range = NSRange(NSMaxRange(above)..<NSMaxRange(line))
        }
        return FormatEdit.Change(range: range, text: "", selection: NSRange(location: range.location, length: 0))
    }

    /// Whether ⌘⌫ may take the row, from the caret's line alone, before the text is styled.
    package static func mayDeleteRow(selection: NSRange, text: NSString) -> Bool {
        guard selection.length == 0, let (line, _) = itemLine(selection: selection, text: text) else { return false }
        return selection.location == NSMaxRange(line)
    }

    /// Tab or ⇧Tab on several items: each one not nested under another goes, the first first. If
    /// the first cannot go, nothing does.
    private static func several(_ out: Bool, tops: [Int], selection: NSRange, in text: NSString, code: [NSRange]) -> Outcome {
        var steps = Steps(text, selection: selection, code: code)
        var starts = tops
        for index in starts.indices {
            let line = contents(of: steps.text.lineRange(for: NSRange(location: starts[index], length: 0)), in: steps.text)
            let applied = steps.applied.count
            let moved = steps.move(out, line: line, found: ReturnEdit.prefix(of: line, in: steps.text))
            if !moved, index == 0 { return .still }
            for edits in steps.applied[applied...] {
                for later in starts.indices.dropFirst(index + 1) { starts[later] = Steps.map(starts[later], through: edits) }
            }
        }
        return steps.change.map { .change($0) } ?? .still
    }

    /// Whether the selection touches more than one line. A selection that ends at the start of a
    /// line does not touch it.
    private static func spansLines(_ selection: NSRange, in text: NSString) -> Bool {
        guard selection.length > 0, NSMaxRange(selection) <= text.length else { return false }
        return NSMaxRange(selection) - 1 >= NSMaxRange(text.lineRange(for: NSRange(location: selection.location, length: 0)))
    }

    /// With a selection over several lines that are all items at one quote depth, lines nested
    /// under them or blank: where the items not nested under another selected one start. Nil if a
    /// line is anything else.
    private static func topItems(_ selection: NSRange, in text: NSString, setApart: (NSRange) -> Bool) -> [Int]? {
        let last = NSMaxRange(selection) - 1
        var tops: [(start: Int, indent: Int)] = []
        var depth = 0
        var next = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        while next <= last, next < text.length {
            let whole = text.lineRange(for: NSRange(location: next, length: 0))
            next = NSMaxRange(whole)
            let line = contents(of: whole, in: text)
            guard !setApart(line) else { return nil }
            let found = ReturnEdit.prefix(of: line, in: text)
            if tops.isEmpty { depth = found.depth }
            guard let indent = indent(of: line, depth: depth, in: text) else { return nil }
            if indent.isBlank, !tops.isEmpty { continue }
            if found.depth == depth, let item = found.item, !ReturnEdit.isRule(NSRange(found.quote..<NSMaxRange(line)), in: text) {
                let columns = indentColumns(item, in: text)
                if let top = tops.last, columns > top.indent { continue }
                tops.append((line.location, columns))
                continue
            }
            guard let top = tops.last, indent.columns > top.indent else { return nil }
        }
        return tops.count > 0 ? tops.map(\.start) : nil
    }

    /// The caret's line, without its line ending, and its markers, when the selection stays on it
    /// and the line is not a rule.
    private static func itemLine(selection: NSRange, text: NSString) -> (NSRange, ReturnEdit.Prefix)? {
        guard NSMaxRange(selection) <= text.length else { return nil }
        let line = contents(of: text.lineRange(for: NSRange(location: selection.location, length: 0)), in: text)
        guard NSMaxRange(selection) <= NSMaxRange(line) else { return nil }
        let found = ReturnEdit.prefix(of: line, in: text)
        guard found.item != nil, !ReturnEdit.isRule(NSRange(found.quote..<NSMaxRange(line)), in: text) else { return nil }
        return (line, found)
    }

    static func contents(of line: NSRange, in text: NSString) -> NSRange {
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
        return NSRange(line.location..<contentsEnd)
    }

    static func indentColumns(_ item: ReturnEdit.Item, in text: NSString) -> Int {
        ReturnEdit.columns(text.substring(with: NSRange(item.indentStart..<item.markerStart)))
    }

    /// A line's indent at the item's level: the blanks after the first `depth` quote markers, the
    /// item's quote. A `>` after them is the line's own text, a quote nested in an item. Nil for a
    /// line with fewer quotes, and `isBlank` when nothing follows.
    struct Indent {
        var blanks: NSRange
        var columns: Int
        var isBlank: Bool
    }

    static func indent(of line: NSRange, depth: Int, in text: NSString) -> Indent? {
        var index = line.location
        let end = NSMaxRange(line)
        for _ in 0..<depth {
            while index < end, TableEdit.isBlank(text.character(at: index)) { index += 1 }
            guard index < end, text.character(at: index) == 62 else { return nil }
            index += 1
            if index < end, text.character(at: index) == 32 { index += 1 }
        }
        let start = index
        while index < end, TableEdit.isBlank(text.character(at: index)) { index += 1 }
        let blanks = NSRange(start..<index)
        return Indent(blanks: blanks, columns: ReturnEdit.columns(text.substring(with: blanks)), isBlank: index == end)
    }

    /// The lines above, nearest first, while they are in the item's quote: each with its indent, and
    /// its item when it is one at the item's level.
    static func linesAbove(_ line: NSRange, depth: Int, in text: NSString,
                                   _ visit: (Indent, ReturnEdit.Item?) -> Bool) {
        var start = line.location
        var looked = 0
        while start > 0, looked < 500 {
            looked += 1
            let above = contents(of: text.lineRange(for: NSRange(location: start - 1, length: 0)), in: text)
            start = above.location
            guard let indent = indent(of: above, depth: depth, in: text) else { return }
            let found = ReturnEdit.prefix(of: above, in: text)
            guard visit(indent, found.depth == depth ? found.item : nil) else { return }
        }
    }

    /// The nearest item above at the same level: the same indent, nothing with less indent between.
    private static func sibling(of item: ReturnEdit.Item, indent: Int, depth: Int, line: NSRange,
                                in text: NSString) -> ReturnEdit.Item? {
        var result: ReturnEdit.Item?
        linesAbove(line, depth: depth, in: text) { above, other in
            if let other {
                let columns = indentColumns(other, in: text)
                if columns == indent { result = other }
                return columns > indent
            }
            // Text with less indent, or none: the list ended above.
            return above.isBlank || (above.columns > 0 && above.columns >= indent)
        }
        return result
    }

    /// The nearest item above with less indent, as `ReturnEdit` finds it for an empty item.
    private static func parent(of item: ReturnEdit.Item, indent: Int, depth: Int, line: NSRange,
                               in text: NSString) -> ReturnEdit.Item? {
        var result: ReturnEdit.Item?
        linesAbove(line, depth: depth, in: text) { above, other in
            if let other {
                if indentColumns(other, in: text) < indent { result = other }
                return result == nil
            }
            // Text with no indent: the list ended above.
            return above.isBlank || above.columns > 0
        }
        return result
    }

    /// The item's indent becomes `newIndent`, and the lines nested under it move by as many
    /// columns: the lines right below with more indent, up to a blank line or one with no more.
    /// The edits, and where the last line moved ends.
    private static func move(_ item: ReturnEdit.Item, line: NSRange, depth: Int, to newIndent: String,
                             in text: NSString) -> (edits: [Edit], end: Int) {
        let old = indentColumns(item, in: text)
        let shift = ReturnEdit.columns(newIndent) - old
        var end = NSMaxRange(line)
        var edits = [Edit(range: NSRange(item.indentStart..<item.markerStart), text: newIndent)]
        var next = NSMaxRange(text.lineRange(for: NSRange(location: line.location, length: 0)))
        while next < text.length {
            let whole = text.lineRange(for: NSRange(location: next, length: 0))
            next = NSMaxRange(whole)
            let below = contents(of: whole, in: text)
            guard let indent = indent(of: below, depth: depth, in: text), !indent.isBlank, indent.columns > old else { break }
            edits.append(Edit(range: indent.blanks, text: shifted(indent, by: shift, in: text)))
            end = NSMaxRange(below)
        }
        return (edits, end)
    }

    /// A line's blanks moved by `shift` columns. Spaces before a tab may not move the line: an
    /// indent with a tab in it is written again in spaces.
    private static func shifted(_ indent: Indent, by shift: Int, in text: NSString) -> String {
        let blanks = text.substring(with: indent.blanks)
        return shift < 0 ? dropColumns(-shift, from: blanks)
            : blanks.contains("\t") ? String(repeating: " ", count: indent.columns + shift)
            : String(repeating: " ", count: shift) + blanks
    }

    /// The blanks without their first `count` columns. A tab cut in two leaves spaces for its rest.
    private static func dropColumns(_ count: Int, from blanks: String) -> String {
        var column = 0
        var rest = Substring(blanks)
        while column < count, let first = rest.first {
            column = first == "\t" ? column + 4 - column % 4 : column + 1
            rest = rest.dropFirst()
        }
        return String(repeating: " ", count: column - count) + rest
    }
}


// MARK: Numbers

extension ListEdit {
    /// An edit in a text: a range and what replaces it.
    struct Edit {
        var range: NSRange
        var text: String
    }

    /// The items of one numbered list: as many `>`, the same indent, the same `.` or `)`.
    struct Level: Hashable {
        var depth: Int
        var indent: Int
        var delimiter: unichar
    }

    /// An item of a list below a place, and the blanks of the lines nested under it.
    struct Entry {
        var item: ReturnEdit.Item
        var nested: [Indent]
    }

    /// A list to count by one, the list the line at `start` is in: from its first item, the
    /// highest one above the line, or the line's own. That item keeps its number when its marker
    /// starts before `changed`, where the change starts, when `first` is nil, or when no item of
    /// the list starts at or after `end`, where the change's new text ends: a list made only of
    /// new text, a pasted one, is no list that was there before. Else it takes `first`.
    struct Count {
        var start: Int
        var level: Level
        var first: Int?
        var changed: Int
        var end: Int

        init(start: Int, level: Level, first: Int?, changed: Int, end: Int? = nil) {
            self.start = start
            self.level = level
            self.first = first
            self.changed = changed
            self.end = end ?? changed
        }
    }

    /// The numbered lists next to a change, from `start` to `end` in the text after it: those of
    /// the line above it, its first and last lines and the line after it. Not in code, tables or
    /// front matter. Each first item keeps its number unless `firsts` gives one for its level.
    static func around(_ start: Int, _ end: Int, in text: NSString, code: [NSRange], firsts: [Level: Int] = [:],
                       tables: [TableShape] = [], body: Int = 0) -> [Count] {
        var lists: [Count] = []
        for line in edges(from: start, to: end, in: text) {
            let contents = contents(of: text.lineRange(for: NSRange(location: line, length: 0)), in: text)
            guard line >= body, !tables.contains(where: { NSLocationInRange(line, $0.range) || NSLocationInRange($0.range.location, contents) })
            else { continue }
            let found = ReturnEdit.prefix(of: contents, in: text)
            guard let item = found.item, item.number != nil, !isCode(item.markerStart, code),
                  !ReturnEdit.isRule(NSRange(found.quote..<NSMaxRange(contents)), in: text) else { continue }
            let level = Level(depth: found.depth, indent: indentColumns(item, in: text), delimiter: item.delimiter)
            lists.append(Count(start: line, level: level, first: firsts[level], changed: start, end: end))
        }
        return lists
    }

    /// Where the line after this one starts.
    static func lineEnd(_ line: NSRange, in text: NSString) -> Int {
        NSMaxRange(text.lineRange(for: NSRange(location: line.location, length: 0)))
    }

    /// Where the line of the first item of the list above the line at `start` starts, past blank
    /// and nested lines, up to a bullet, another delimiter, text with no more indent or code. Nil
    /// when there is no item of the list above it, and nothing past `floor`.
    static func top(above start: Int, level: Level, in text: NSString, code: [NSRange], floor: Int = 0) -> Int? {
        var top: Int?
        let line = contents(of: text.lineRange(for: NSRange(location: start, length: 0)), in: text)
        linesAbove(line, depth: level.depth, in: text) { indent, item in
            if indent.isBlank { return true }
            guard let item, !isCode(item.markerStart, code) else { return indent.columns > level.indent }
            let columns = indentColumns(item, in: text)
            if columns > level.indent { return true }
            guard columns == level.indent, item.number != nil, item.delimiter == level.delimiter else { return false }
            let at = text.lineRange(for: NSRange(location: item.indentStart, length: 0)).location
            guard at >= floor else { return false }
            top = at
            return true
        }
        return top
    }

    static func isCode(_ index: Int, _ code: [NSRange]) -> Bool {
        code.contains { NSLocationInRange(index, $0) }
    }

    /// The list's items from the line at `start` down, to where it ends, each with its nested lines.
    /// Nested lines before the first item belong to none. A line in code is never an item.
    static func below(from start: Int, level: Level, in text: NSString, code: [NSRange]) -> [Entry] {
        var entries: [Entry] = []
        var next = start
        while next < text.length {
            let whole = text.lineRange(for: NSRange(location: next, length: 0))
            next = NSMaxRange(whole)
            let line = contents(of: whole, in: text)
            guard let indent = indent(of: line, depth: level.depth, in: text) else { break }
            if indent.isBlank { continue }
            let found = ReturnEdit.prefix(of: line, in: text)
            if found.depth == level.depth, let item = found.item, !isCode(item.markerStart, code),
               indentColumns(item, in: text) <= level.indent {
                guard indentColumns(item, in: text) == level.indent, item.number != nil, item.delimiter == level.delimiter else { break }
                entries.append(Entry(item: item, nested: []))
                continue
            }
            guard indent.columns > level.indent else { break }
            if !entries.isEmpty { entries[entries.count - 1].nested.append(indent) }
        }
        return entries
    }

    /// The items get `first`, `first + 1`… Only the digits change; when an item's number gains or
    /// loses a digit, the lines nested under it move by as many columns with it.
    static func renumbered(_ entries: [Entry], first: Int, in text: NSString) -> [Edit] {
        var edits: [Edit] = []
        for (offset, entry) in entries.enumerated() {
            let wanted = first + offset
            guard let number = entry.item.number, number != wanted else { continue }
            let delimiter = entry.item.gapEnd - (entry.item.gap as NSString).length - 1
            let digits = NSRange(entry.item.markerStart..<delimiter)
            let typed = String(wanted)
            edits.append(Edit(range: digits, text: typed))
            let shift = (typed as NSString).length - digits.length
            guard shift != 0 else { continue }
            edits += entry.nested.map { Edit(range: $0.blanks, text: shifted($0, by: shift, in: text)) }
        }
        return edits
    }

    /// Edits made one list after another on a copy of the text, each list sorted and apart, in the
    /// text the lists before left. The selection and the code follow them. In the end, one change:
    /// the key's own, its numbers included, one undo step.
    struct Steps {
        let original: NSString
        let text: NSMutableString
        var selection: NSRange
        /// The code blocks, where no line is an item.
        private(set) var code: [NSRange]
        /// The lists applied, in order.
        private(set) var applied: [[Edit]] = []
        /// Nothing before `start` changed, nor the last `tail` units.
        private var start = Int.max
        private var tail = Int.max

        init(_ text: NSString, selection: NSRange, code: [NSRange]) {
            original = text
            self.text = NSMutableString(string: text)
            self.selection = selection
            self.code = code
        }

        /// Where a place in the text is after the edits. In a replaced range, it keeps its offset
        /// as far as the new text goes; at the start of one, it stays before it.
        static func map(_ index: Int, through edits: [Edit]) -> Int {
            var shift = 0
            for edit in edits {
                let length = (edit.text as NSString).length
                if index >= NSMaxRange(edit.range) {
                    shift += length - edit.range.length
                } else {
                    if index > edit.range.location { return edit.range.location + shift + min(index - edit.range.location, length) }
                    break
                }
            }
            return index + shift
        }

        mutating func apply(_ edits: [Edit]) {
            let edits = edits.filter { text.substring(with: $0.range) != $0.text }
            guard let first = edits.first, let last = edits.last else { return }
            start = min(start, first.range.location)
            tail = min(tail, text.length - NSMaxRange(last.range))
            let from = Steps.map(selection.location, through: edits)
            selection = NSRange(location: from, length: max(0, Steps.map(NSMaxRange(selection), through: edits) - from))
            code = code.map {
                let from = Steps.map($0.location, through: edits)
                return NSRange(location: from, length: max(0, Steps.map(NSMaxRange($0), through: edits) - from))
            }
            for edit in edits.reversed() { text.replaceCharacters(in: edit.range, with: edit.text) }
            applied.append(edits)
        }

        /// Counts the lists by one, the deepest first: a number that gains a digit then moves the
        /// lists nested under it, already counted.
        mutating func count(_ lists: [Count]) {
            var lists = lists.sorted { $0.level.indent > $1.level.indent }
            while !lists.isEmpty {
                let list = lists.removeFirst()
                let top = ListEdit.top(above: list.start, level: list.level, in: text, code: code) ?? list.start
                let entries = ListEdit.below(from: top, level: list.level, in: text, code: code)
                guard let item = entries.first?.item, let number = item.number else { continue }
                let kept = item.markerStart < list.changed || !entries.contains { $0.item.markerStart >= list.end }
                let first = kept ? number : list.first ?? number
                let before = applied.count
                apply(ListEdit.renumbered(entries, first: first, in: text))
                for edits in applied[before...] {
                    for index in lists.indices {
                        lists[index].start = Steps.map(lists[index].start, through: edits)
                        lists[index].changed = Steps.map(lists[index].changed, through: edits)
                        lists[index].end = Steps.map(lists[index].end, through: edits)
                    }
                }
            }
        }

        /// The one change, nil when nothing changed.
        var change: FormatEdit.Change? {
            guard start != Int.max else { return nil }
            return FormatEdit.Change(range: NSRange(start..<(original.length - tail)),
                                     text: text.substring(with: NSRange(start..<(text.length - tail))), selection: selection)
        }

        /// Tab (`out` false) or ⇧Tab on the item of the line: it goes one level in or out, with its
        /// nested lines. Then the numbers: the list it joins counts by one, the item in it; the
        /// items it left below count on, from its number when it was first (Tab), or from 1 when
        /// they are now nested under it (⇧Tab). False when the item cannot go.
        mutating func move(_ out: Bool, line: NSRange, found: ReturnEdit.Prefix) -> Bool {
            guard let item = found.item else { return false }
            let text = self.text
            let indent = indentColumns(item, in: text)
            let newIndent: String
            if out {
                guard indent > 0 else { return false }
                newIndent = parent(of: item, indent: indent, depth: found.depth, line: line, in: text)
                    .map { text.substring(with: NSRange($0.indentStart..<$0.markerStart)) } ?? ""
            } else {
                guard let sibling = sibling(of: item, indent: indent, depth: found.depth, line: line, in: text) else { return false }
                newIndent = String(repeating: " ", count: ReturnEdit.columns(text.substring(with: NSRange(sibling.indentStart..<sibling.gapEnd))))
            }
            let (edits, end) = ListEdit.move(item, line: line, depth: found.depth, to: newIndent, in: text)
            let after = lineEnd(NSRange(location: end, length: 0), in: text)
            let before = applied.count
            apply(edits)
            let afterNow = applied[before...].reduce(after) { Steps.map($0, through: $1) }
            // The numbered lists next to it, which a move may join or part, a bullet's too.
            var lists = around(line.location, max(line.location, afterNow - 1), in: self.text, code: code)
            if let number = item.number {
                let old = Level(depth: found.depth, indent: indent, delimiter: item.delimiter)
                let new = Level(depth: found.depth, indent: ReturnEdit.columns(newIndent), delimiter: item.delimiter)
                lists += [Count(start: line.location, level: new, first: 1, changed: line.location),
                          Count(start: afterNow, level: old, first: out ? 1 : number, changed: line.location)]
            }
            count(lists)
            return true
        }
    }
}

// MARK: His own edits

extension ListEdit {
    /// An edit of his in the text view that adds or removes a line end, or takes a whole number
    /// marker: where it starts, how long its new text is, and for each list at its ends, the number
    /// of its first item from the start of the edit down, before it.
    package struct Pending {
        var location: Int
        var length: Int
        var firsts: [Level: Int]
    }

    /// The pending edit, read on the text before it, or nil when it cannot change the numbers of a
    /// list: typing inside a line, digits in a marker included, never does, and reads one line at most.
    package static func pending(range: NSRange, replacement: String, in text: NSString) -> Pending? {
        guard NSMaxRange(range) <= text.length else { return nil }
        let inserted = replacement as NSString
        let breaks = CharacterSet(charactersIn: "\n\r")
        var touches = inserted.rangeOfCharacter(from: breaks).location != NSNotFound
            || (range.length > 0 && text.rangeOfCharacter(from: breaks, options: [], range: range).location != NSNotFound)
            || (inserted.length > 1 && addsMarker(replacement))
        if !touches, range.length > 1 {
            let line = contents(of: text.lineRange(for: NSRange(location: range.location, length: 0)), in: text)
            if let item = ReturnEdit.prefix(of: line, in: text).item, item.number != nil {
                touches = range.location <= item.markerStart && NSMaxRange(range) >= item.gapEnd - (item.gap as NSString).length
            }
        }
        guard touches else { return nil }
        let floor = text.lineRange(for: NSRange(location: range.location, length: 0)).location
        var firsts: [Level: Int] = [:]
        for start in edges(from: range.location, to: NSMaxRange(range), in: text) where start >= floor {
            let line = contents(of: text.lineRange(for: NSRange(location: start, length: 0)), in: text)
            let found = ReturnEdit.prefix(of: line, in: text)
            guard let item = found.item, item.number != nil else { continue }
            let level = Level(depth: found.depth, indent: indentColumns(item, in: text), delimiter: item.delimiter)
            guard firsts[level] == nil else { continue }
            let top = top(above: start, level: level, in: text, code: [], floor: floor) ?? start
            firsts[level] = ReturnEdit.prefix(of: contents(of: text.lineRange(for: NSRange(location: top, length: 0)), in: text),
                                               in: text).item?.number
        }
        return Pending(location: range.location, length: inserted.length, firsts: firsts)
    }

    /// Whether a text of more than one key, a command's or a paste, holds what may be a number
    /// marker: digits, then `.` or `)`. One typed key never does, digits in a marker included.
    private static func addsMarker(_ inserted: String) -> Bool {
        var digit = false
        for unit in inserted.utf16 {
            if unit == 46 || unit == 41, digit { return true }
            digit = (48...57).contains(unit)
        }
        return false
    }

    /// The starts of the line at the start of a range of the text, the line above it, the line
    /// at its end and the line after it.
    static func edges(from location: Int, to end: Int, in text: NSString) -> [Int] {
        let first = text.lineRange(for: NSRange(location: min(location, text.length), length: 0)).location
        var starts = [first]
        if first > 0 { starts.append(text.lineRange(for: NSRange(location: first - 1, length: 0)).location) }
        let last = text.lineRange(for: NSRange(location: min(end, text.length), length: 0))
        if last.location != first { starts.append(last.location) }
        if NSMaxRange(last) < text.length, NSMaxRange(last) > last.location { starts.append(NSMaxRange(last)) }
        return starts
    }

    /// Whether a line at an end of the edit, now made, is a numbered item: only then is the text
    /// styled to count. Cheap: four lines.
    package static func mayCount(_ pending: Pending, text: NSString) -> Bool {
        edges(from: pending.location, to: pending.location + pending.length, in: text).contains { start in
            let line = contents(of: text.lineRange(for: NSRange(location: start, length: 0)), in: text)
            return ReturnEdit.prefix(of: line, in: text).item?.number != nil
        }
    }

    /// Once his edit is made: each numbered list at its ends, and the one right above it, counts
    /// by one, from the number its first item had before it. One change, made after his as part of the same undo step; nil
    /// when the numbers were right.
    package static func counted(_ pending: Pending, selection: NSRange, text: NSString, codeBlocks: [CodeShape],
                                tables: [TableShape], body: Int) -> FormatEdit.Change? {
        let start = min(pending.location, text.length)
        let code = codeBlocks.map(\.range)
        let lists = around(start, min(start + pending.length, text.length), in: text, code: code, firsts: pending.firsts,
                           tables: tables, body: body)
        guard !lists.isEmpty else { return nil }
        var steps = Steps(text, selection: selection, code: code)
        steps.count(lists)
        return steps.change
    }
}
