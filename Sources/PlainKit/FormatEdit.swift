import Foundation

/// What the Format menu does to the raw Markdown: wrap the selection in markers or take them off,
/// set or clear what starts its lines, make a link, line up a table's columns. Pure: a text and a
/// selection in, one replacement and the selection after it out. The text view makes the
/// replacement the way typing does, one undo step, as it does for `TableEdit`.
///
/// Each command toggles: run on text that already has it, it takes it off.
package enum FormatEdit {
    package struct Change: Equatable {
        /// What to replace, in the text before the change, and with what.
        package var range: NSRange
        package var text: String
        /// The selection after the change.
        package var selection: NSRange
    }

    package enum Command: Int, CaseIterable {
        case bold, italic, strikethrough, code, link
        case heading1, heading2, heading3, heading4, heading5, heading6, body
        case bulletList, numberedList, taskList, tickTask, quote, codeBlock
    }

    /// The change a command makes, or nil when it does not apply there.
    package static func edit(_ command: Command, selection: NSRange, text: NSString, clipboard: String? = nil,
                     codeBlocks: [CodeShape] = []) -> Change? {
        switch command {
        case .bold: return wrap("**", selection: selection, text: text)
        case .italic: return wrap("*", selection: selection, text: text)
        case .strikethrough: return wrap("~~", selection: selection, text: text)
        case .code: return wrap("`", selection: selection, text: text)
        case .link: return link(selection: selection, text: text, clipboard: clipboard)
        case .codeBlock: return codeBlock(selection: selection, text: text, blocks: codeBlocks)
        default: return lines(command, selection: selection, text: text)
        }
    }

    // MARK: Markers around the selection

    /// How many of a marker's character, next to the text, mean the marker is there: `*` is
    /// there in `*a*` and `***a***`, not in `**a**`.
    private static func counts(_ marker: String) -> Set<Int> {
        switch marker {
        case "*": return [1, 3]
        case "**": return [2, 3]
        default: return [marker.count]
        }
    }

    /// How many times `unit` repeats from `index` going forward, or backward from before it.
    private static func run(of unit: unichar, from index: Int, forward: Bool, in text: NSString) -> Int {
        var count = 0
        var at = forward ? index : index - 1
        while at >= 0, at < text.length, text.character(at: at) == unit {
            count += 1
            at += forward ? 1 : -1
        }
        return count
    }

    /// `**` `*` `~~` and `` ` `` around the selection, line by line. The blanks at both ends of
    /// each line's part are left outside the markers, or the parser would not see them. When every
    /// part already has the marker, around it or at its own ends, it is taken off; otherwise each
    /// part that lacks it gets it. With no selection, it puts a pair at the caret, or takes away an
    /// empty pair the caret is in.
    static func wrap(_ marker: String, selection: NSRange, text: NSString) -> Change? {
        let length = (marker as NSString).length
        let unit = (marker as NSString).character(at: 0)
        let allowed = counts(marker)
        if selection.length == 0 {
            let at = selection.location
            if allowed.contains(run(of: unit, from: at, forward: false, in: text)),
               run(of: unit, from: at, forward: false, in: text) == run(of: unit, from: at, forward: true, in: text) {
                return Change(range: NSRange(location: at - length, length: 2 * length), text: "",
                              selection: NSRange(location: at - length, length: 0))
            }
            return Change(range: NSRange(location: at, length: 0), text: marker + marker,
                          selection: NSRange(location: at + length, length: 0))
        }

        // The parts of the selection, one per line, without blanks at their ends.
        var parts: [NSRange] = []
        var line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        while true {
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
            var start = max(selection.location, line.location), end = min(NSMaxRange(selection), contentsEnd)
            while start < end, TableEdit.isBlank(text.character(at: start)) { start += 1 }
            while end > start, TableEdit.isBlank(text.character(at: end - 1)) { end -= 1 }
            if end > start { parts.append(NSRange(start..<end)) }
            guard NSMaxRange(line) < NSMaxRange(selection), NSMaxRange(line) < text.length else { break }
            line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
        }
        guard !parts.isEmpty else { return nil }

        // A part has the marker when it opens and closes it, each just outside the part or at its
        // own end. The two ends are looked at apart: after the marker was put around lines, a line's
        // part can hold one of them and have the other outside.
        struct Ends { var open: Int?; var close: Int? } // where each marker to take off starts
        func ends(_ part: NSRange) -> Ends {
            let before = run(of: unit, from: part.location, forward: false, in: text)
            let first = run(of: unit, from: part.location, forward: true, in: text)
            let after = run(of: unit, from: NSMaxRange(part), forward: true, in: text)
            let last = run(of: unit, from: NSMaxRange(part), forward: false, in: text)
            var found = Ends()
            if allowed.contains(before) { found.open = part.location - length }
            else if allowed.contains(first), first < part.length { found.open = part.location }
            if allowed.contains(after) { found.close = NSMaxRange(part) }
            else if allowed.contains(last), last < part.length { found.close = NSMaxRange(part) - length }
            if let open = found.open, let close = found.close, close < open + length { return Ends() }
            return found
        }
        let found = parts.map(ends)
        let remove = found.allSatisfy { $0.open != nil && $0.close != nil }

        // One replacement from the first change to the last, built piece by piece.
        var edits: [Edit] = []
        var kept: [NSRange] = [] // each part's text, without its markers, in the text before
        for (part, end) in zip(parts, found) {
            if remove, let open = end.open, let close = end.close {
                edits.append(Edit(range: NSRange(location: open, length: length), text: ""))
                edits.append(Edit(range: NSRange(location: close, length: length), text: ""))
                let from = open == part.location ? part.location + length : part.location
                let to = close == NSMaxRange(part) - length ? close : NSMaxRange(part)
                kept.append(NSRange(from..<max(from, to)))
            } else if !remove, end.open == nil || end.close == nil {
                edits.append(Edit(range: NSRange(location: part.location, length: 0), text: marker))
                edits.append(Edit(range: NSRange(location: NSMaxRange(part), length: 0), text: marker))
                kept.append(part)
            } else {
                kept.append(part)
            }
        }
        guard let change = combine(edits, in: text) else { return nil }
        let start = change.map(kept.first!.location, after: true)
        let end = change.map(NSMaxRange(kept.last!), after: false)
        return Change(range: change.range, text: change.text, selection: NSRange(start..<max(start, end)))
    }

    /// One replacement: a range of the text before, and what goes there.
    private struct Edit {
        var range: NSRange
        var text: String
    }

    /// Several replacements, in order and apart, as one: from the first to the last.
    private struct Combined {
        var range: NSRange
        var text: String
        var edits: [Edit]

        /// Where a position of the text before is in the text after. At the place of an insertion,
        /// `after` says whether the position goes after what is inserted.
        func map(_ position: Int, after: Bool) -> Int {
            var shift = 0
            for edit in edits {
                if NSMaxRange(edit.range) < position || (NSMaxRange(edit.range) == position && (after || edit.range.length > 0)) {
                    shift += (edit.text as NSString).length - edit.range.length
                } else if edit.range.location < position {
                    return edit.range.location + shift + (edit.text as NSString).length
                }
            }
            return position + shift
        }
    }

    private static func combine(_ edits: [Edit], in text: NSString) -> Combined? {
        guard let first = edits.first, let last = edits.last else { return nil }
        var out = ""
        var at = first.range.location
        for edit in edits {
            out += text.substring(with: NSRange(at..<edit.range.location)) + edit.text
            at = NSMaxRange(edit.range)
        }
        return Combined(range: NSRange(first.range.location..<NSMaxRange(last.range)), text: out, edits: edits)
    }

    // MARK: Links

    /// Whether a string is an address a link can point to: a scheme then `:`, or `www.`.
    static func isAddress(_ string: String) -> Bool {
        guard !string.isEmpty, !string.contains(where: { $0.isWhitespace }) else { return false }
        if string.lowercased().hasPrefix("www.") { return true }
        guard let colon = string.firstIndex(of: ":"), colon != string.startIndex else { return false }
        let scheme = string[..<colon]
        return scheme.first!.isLetter && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+.-".contains($0) }
            && string.index(after: colon) != string.endIndex
    }

    /// ⇧⌘K. A selected word becomes the text of a link to the address on the clipboard, or to an
    /// address typed next, the caret between the parentheses. A selected address becomes a link to
    /// itself, its text selected to type over. A selected link becomes its text again. Nothing
    /// selected: an empty link, the caret where its text goes.
    static func link(selection: NSRange, text: NSString, clipboard: String?) -> Change? {
        let address = clipboard.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { isAddress($0) ? $0 : nil }
        if selection.length == 0 {
            let inserted = "[](\(address ?? ""))"
            return Change(range: selection, text: inserted, selection: NSRange(location: selection.location + 1, length: 0))
        }
        let selected = text.substring(with: selection)
        guard !selected.contains("\n"), !selected.contains("\r") else { return nil }
        let whole = try! NSRegularExpression(pattern: #"^\[([^\[\]]*)\]\(([^()\s]*)\)$"#)
        if let match = whole.firstMatch(in: selected, range: NSRange(location: 0, length: (selected as NSString).length)) {
            let words = (selected as NSString).substring(with: match.range(at: 1))
            return Change(range: selection, text: words,
                          selection: NSRange(location: selection.location, length: (words as NSString).length))
        }
        if isAddress(selected) {
            return Change(range: selection, text: "[\(selected)](\(selected))",
                          selection: NSRange(location: selection.location + 1, length: selection.length))
        }
        let inserted = "[\(selected)](\(address ?? ""))"
        let caret = selection.location + (inserted as NSString).length - (address == nil ? 1 : 0)
        return Change(range: selection, text: inserted, selection: NSRange(location: caret, length: 0))
    }

    // MARK: What starts a line

    /// What a line starts with, as offsets from its start.
    private struct Start {
        var indent = 0
        /// The `>` and the blank after it, when the line is a quote.
        var quote = 0
        /// `#` to `######` and the blank after it.
        var heading = 0
        var level = 0
        enum Marker { case none, bullet, number, task(done: Bool) }
        var marker = Marker.none
        /// The list marker, with the task box and the blanks after them.
        var markerLength = 0

        var isBullet: Bool { if case .bullet = marker { return true }; return false }
        var isNumber: Bool { if case .number = marker { return true }; return false }
        var isTask: Bool { if case .task = marker { return true }; return false }
        var isDone: Bool { if case .task(true) = marker { return true }; return false }
    }

    private static func lineStart(of line: NSRange, in text: NSString) -> Start {
        let string = text.substring(with: line) as NSString
        var start = Start()
        var at = 0
        func unit(_ index: Int) -> unichar? { index < string.length ? string.character(at: index) : nil }
        func isBlank(_ index: Int) -> Bool { unit(index).map(TableEdit.isBlank) ?? false }
        if unit(0) == 62 { // >
            start.quote = isBlank(1) ? 2 : 1
            at = start.quote
        }
        let indentStart = at
        while isBlank(at) { at += 1 }
        start.indent = at - indentStart
        var hashes = 0
        while unit(at + hashes) == 35 { hashes += 1 } // #
        if (1...6).contains(hashes), unit(at + hashes) == nil || isBlank(at + hashes) {
            start.level = hashes
            start.heading = hashes + (isBlank(at + hashes) ? 1 : 0)
            return start
        }
        var end = at
        if let first = unit(at), [45, 42, 43].contains(first), isBlank(at + 1) { // - * +
            start.marker = .bullet
            end = at + 2
        } else {
            var digits = 0
            while let digit = unit(at + digits), (48...57).contains(digit), digits < 9 { digits += 1 }
            if digits > 0, let dot = unit(at + digits), dot == 46 || dot == 41, isBlank(at + digits + 1) { // . )
                start.marker = .number
                end = at + digits + 2
            }
        }
        if start.isBullet, unit(end) == 91, let mark = unit(end + 1), [32, 120, 88].contains(mark), unit(end + 2) == 93,
           isBlank(end + 3) { // [ ] [x] [X]
            start.marker = .task(done: mark != 32)
            end += 4
        }
        if case .none = start.marker { return start }
        start.markerLength = end - at
        return start
    }

    /// What a task's box holds between its `[` and its `]`: written by Tick Task, and by a click on the box.
    static func tick(_ done: Bool) -> String { done ? "x" : " " }

    /// Headings, Body Text, lists, tasks and quotes, on every line the selection touches. Blank
    /// lines are left alone, unless the selection holds nothing else.
    static func lines(_ command: Command, selection: NSRange, text: NSString) -> Change? {
        var touched: [NSRange] = []
        let last = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        var line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        while true {
            touched.append(TableEdit.lineContents(at: line.location, in: text))
            guard NSMaxRange(line) <= last, NSMaxRange(line) < text.length else { break }
            line = text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0))
        }
        let blank = touched.map { text.substring(with: $0).allSatisfy { $0 == " " || $0 == "\t" } }
        let lines = blank.contains(false) ? zip(touched, blank).filter { !$0.1 }.map(\.0) : touched
        let starts = lines.map { lineStart(of: $0, in: text) }

        // For each line: the part after the quote to replace, and what goes there.
        var edits: [Edit] = []
        let lineStarts = lines.map(\.location)
        func edit(_ index: Int, from offset: Int, length: Int, to replacement: String) -> Edit? {
            let range = NSRange(location: lineStarts[index] + offset, length: length)
            return text.substring(with: range) == replacement ? nil : Edit(range: range, text: replacement)
        }
        // What follows the indent: the heading, or the list marker and task box.
        func head(_ s: Start) -> (offset: Int, length: Int) { (s.quote + s.indent, s.heading + s.markerLength) }

        switch command {
        case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6:
            let level = command.rawValue - Command.heading1.rawValue + 1
            let off = starts.allSatisfy { $0.level == level }
            for (index, s) in starts.enumerated() {
                let h = head(s)
                if let change = edit(index, from: h.offset, length: h.length, to: off ? "" : String(repeating: "#", count: level) + " ") { edits.append(change) }
            }
        case .body:
            for (index, s) in starts.enumerated() {
                let h = head(s)
                if let change = edit(index, from: h.offset, length: h.length, to: "") { edits.append(change) }
            }
        case .bulletList, .numberedList, .taskList:
            let off = starts.allSatisfy { command == .bulletList ? $0.isBullet : command == .numberedList ? $0.isNumber : $0.isTask }
            for (index, s) in starts.enumerated() {
                let h = head(s)
                let marker: String
                switch command {
                case .bulletList: marker = "- "
                case .numberedList: marker = "\(index + 1). "
                default: marker = s.isDone ? "- [x] " : "- [ ] "
                }
                if let change = edit(index, from: h.offset, length: h.length, to: off ? "" : marker) { edits.append(change) }
            }
        case .tickTask:
            let tasks = starts.indices.filter { starts[$0].isTask }
            guard !tasks.isEmpty else { return nil }
            let done = tasks.contains { !starts[$0].isDone }
            for index in tasks {
                let s = starts[index]
                if let change = edit(index, from: s.quote + s.indent + s.markerLength - 3, length: 1, to: tick(done)) { edits.append(change) }
            }
        case .quote:
            let off = starts.allSatisfy { $0.quote > 0 }
            for (index, s) in starts.enumerated() {
                if let change = edit(index, from: 0, length: off ? s.quote : 0, to: off ? "" : "> ") { edits.append(change) }
            }
        default:
            return nil
        }
        guard let change = combine(edits, in: text) else { return nil }
        // The selection keeps its text. One at the start of a line goes after the new marker.
        let start = change.map(selection.location, after: true)
        let end = selection.length > 0 ? change.map(NSMaxRange(selection), after: false) : start
        return Change(range: change.range, text: change.text, selection: NSRange(start..<max(start, end)))
    }

    // MARK: Code blocks

    /// ⌥⌘C. The lines the selection touches go between fence lines. In a fenced block, whether the
    /// selection holds its fences or only its code, the fences go: the opening line, and the closing
    /// one when the parser closed the block with it. On an empty line: a fence pair, the caret
    /// between. `blocks` are the code blocks the parser found: which lines are fences is its call,
    /// so a line that only looks like one is never taken.
    static func codeBlock(selection: NSRange, text: NSString, blocks: [CodeShape]) -> Change? {
        if let block = blocks.first(where: {
            $0.fenced && $0.range.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0.range)
                && (selection.length > 0 || selection.location < NSMaxRange($0.range))
        }) {
            let openLine = text.lineRange(for: NSRange(location: block.range.location, length: 0))
            var bodyEnd = NSMaxRange(block.range)
            if block.closed {
                bodyEnd = max(NSMaxRange(openLine), text.lineRange(for: NSRange(location: bodyEnd - 1, length: 0)).location)
            }
            let code = text.substring(with: NSRange(NSMaxRange(openLine)..<max(NSMaxRange(openLine), bodyEnd)))
            return Change(range: NSRange(openLine.location..<NSMaxRange(block.range)), text: code,
                          selection: NSRange(location: openLine.location, length: (code as NSString).length))
        }
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let last = selection.length > 0 ? text.lineRange(for: NSRange(location: NSMaxRange(selection) - 1, length: 0)) : first
        let firstContents = TableEdit.lineContents(at: first.location, in: text)
        let lastContents = TableEdit.lineContents(at: last.location, in: text)
        let ending = NSMaxRange(firstContents) < NSMaxRange(first)
            ? text.substring(with: NSRange(NSMaxRange(firstContents)..<NSMaxRange(first))) : "\n"
        if selection.length == 0, text.substring(with: firstContents).allSatisfy({ $0 == " " || $0 == "\t" }) {
            return Change(range: firstContents, text: "```" + ending + ending + "```",
                          selection: NSRange(location: firstContents.location + 3 + (ending as NSString).length, length: 0))
        }
        let body = text.substring(with: NSRange(first.location..<NSMaxRange(lastContents)))
        let inserted = "```" + ending + body + ending + "```"
        return Change(range: NSRange(first.location..<NSMaxRange(lastContents)), text: inserted,
                      selection: NSRange(location: first.location + 3 + (ending as NSString).length, length: (body as NSString).length))
    }

    // MARK: Tables

    /// Table > Line Up Columns: every row of the table at the caret written with its pipes under
    /// each other, a pipe at both ends, one blank inside each pipe, the `---` row as wide as its
    /// column. Only blanks, dashes and outer pipes change; what is in the cells and how they are
    /// aligned stay. Nil when the caret is not in a table, or it is lined up already. Widths are
    /// counted in characters, so emoji and wide Asian characters can still be out of line.
    package static func lineUp(selection: NSRange, text: NSString, tables: [TableShape]) -> Change? {
        guard let shape = tables.first(where: { shape in
            guard let first = shape.rows.first, let last = shape.rows.last else { return false }
            let top = text.lineRange(for: NSRange(location: first.start, length: 0)).location
            return selection.location >= top && selection.location <= NSMaxRange(TableEdit.lineContents(at: last.start, in: text))
        }) else { return nil }
        let table = TableEdit.table(shape, in: text)
        guard table.rows.count >= 2 else { return nil }
        let cells = table.rows.map { row in
            row.cells.map { text.substring(with: $0).trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }
        }
        // The parser reads as many cells as the header has: those are lined up. A row with more
        // keeps the others as they are, after them.
        let columns = cells[0].count
        guard columns > 0 else { return nil }
        var widths = [Int](repeating: 3, count: columns)
        for (index, row) in cells.enumerated() where index != 1 {
            for (column, cell) in row.prefix(columns).enumerated() { widths[column] = max(widths[column], cell.count) }
        }
        var rows: [String] = []
        var cellEnds: [[Int]] = [] // in each row, where the text of each cell ends, from the row's start
        for (index, row) in cells.enumerated() {
            var line = table.rows[index].prefix + "|"
            var ends: [Int] = []
            for column in 0..<columns {
                let cell = column < row.count ? row[column] : ""
                line += " "
                if index == 1 {
                    let left = cell.hasPrefix(":"), right = cell.hasSuffix(":") && cell.count > 1
                    let dashes = String(repeating: "-", count: widths[column] - (left ? 1 : 0) - (right ? 1 : 0))
                    ends.append((line as NSString).length)
                    line += (left ? ":" : "") + dashes + (right ? ":" : "")
                } else {
                    line += cell
                    ends.append((line as NSString).length)
                    line += String(repeating: " ", count: widths[column] - cell.count)
                }
                line += " |"
            }
            for cell in row.dropFirst(columns) where index != 1 { line += " " + cell + " |" }
            rows.append(line)
            cellEnds.append(ends)
        }
        let range = NSRange(table.rows.first!.line.location..<NSMaxRange(table.rows.last!.line))
        var joined = ""
        for (index, row) in rows.enumerated() {
            joined += row + (index < rows.count - 1 ? table.rows[index].ending : "")
        }
        guard joined != text.substring(with: range) else { return nil }
        // The caret stays on its row, at the end of the text of its cell.
        let rowIndex = table.rows.lastIndex { $0.line.location <= selection.location } ?? 0
        let cellIndex = min(TableEdit.cell(at: selection.location, in: table.rows[rowIndex]), columns - 1)
        var caret = range.location
        for index in 0..<rowIndex { caret += (rows[index] as NSString).length + (table.rows[index].ending as NSString).length }
        caret += cellEnds[rowIndex][cellIndex]
        return Change(range: range, text: joined, selection: NSRange(location: caret, length: 0))
    }
}
