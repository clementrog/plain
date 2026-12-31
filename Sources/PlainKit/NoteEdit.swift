import Foundation

package struct NotePlace: Equatable {
    /// Where the comment goes: in the line, or at the start of the block's first line.
    package var spot: Int
    /// A note on a block: on a line of its own, with this indent and `>` before the comment. Nil in the line.
    package var lead: String?
    /// The lines of code it names, `line 2:` or `lines 2-3:`.
    package var lines: ClosedRange<Int>?
    /// In a cell of a table, where a `|` in the note is written `\|`.
    package var inCell = false
    /// The words it is about, as it names them. Nil without a selection, or on a block of code or a table.
    package var words: String?

    package init(spot: Int, lead: String? = nil, lines: ClosedRange<Int>? = nil, inCell: Bool = false) {
        self.spot = spot
        self.lead = lead
        self.lines = lines
        self.inCell = inCell
    }
}

package enum NoteEdit {
    /// Parse the whole document first, even if the selection starts or ends inside a note.
    /// Nil means there was no note to remove.
    package static func withoutNotes(in source: String, selection: NSRange? = nil) -> String? {
        guard source.contains("<!--") else { return nil }
        let notes = Styler.style(source).notes
        guard !notes.isEmpty else { return nil }
        let text = source as NSString
        let range = selection ?? NSRange(location: 0, length: text.length)
        let copy = NSMutableString(string: text.substring(with: range))
        for note in notes.reversed() {
            let cut = NSIntersectionRange(removal(note, text: text), range)
            if cut.length > 0 { copy.deleteCharacters(in: NSRange(location: cut.location - range.location, length: cut.length)) }
        }
        return copy as String
    }

    /// Follow an untouched note across a rewrite. A changed span containing the note cannot
    /// identify it safely, especially when another note has the same words.
    package static func reloadedRange(_ range: NSRange, before: String, after: String) -> NSRange? {
        guard before != after else { return range }
        let old = Array(before.utf16), new = Array(after.utf16)
        guard NSMaxRange(range) <= old.count else { return nil }
        let comment = (before as NSString).substring(with: range)
        guard before.components(separatedBy: comment).count == 2,
              after.components(separatedBy: comment).count == 2 else { return nil }
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        if NSMaxRange(range) <= prefix { return range }
        if range.location >= old.count - suffix {
            return NSRange(location: range.location + new.count - old.count, length: range.length)
        }
        return nil
    }

    package static func cleaned(_ typed: String) -> String? {
        let text = typed.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains("--") else { return nil }
        return text
    }

    /// The comment a note is written as.
    package static func comment(_ text: String) -> String { "<!-- note: \(text) -->" }

    /// Between the first and the last of the words a note names.
    package static let gap = " … "

    /// How a note names the words it is about: as selected, or by the first and the last of them when
    /// they are long, or hold what a comment cannot (a line break, `--`).
    static func words(_ selected: String) -> String? {
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        func pieces(_ text: String) -> [String] {
            text.components(separatedBy: .newlines).flatMap { $0.components(separatedBy: "<!--") }
                .flatMap { $0.components(separatedBy: "-->") }.flatMap { $0.components(separatedBy: "--") }
        }
        let parts = pieces(text)
        if parts.count == 1, text.count <= 60 { return text.isEmpty ? nil : text }
        /// Up to 24 characters, to the end of a word.
        func cut(_ text: String, fromEnd: Bool) -> String {
            let text = text.trimmingCharacters(in: .whitespaces)
            guard text.count > 24 else { return text }
            let part = fromEnd ? String(text.suffix(24)) : String(text.prefix(24))
            let space = fromEnd ? part.firstIndex(of: " ") : part.lastIndex(of: " ")
            guard let space else { return part }
            return (fromEnd ? String(part[space...]) : String(part[..<space])).trimmingCharacters(in: .whitespaces)
        }
        let first = cut(parts[0], fromEnd: false), last = cut(parts[parts.count - 1], fromEnd: true)
        return first.isEmpty || last.isEmpty ? nil : first + gap + last
    }

    /// A `|` would end the cell the note is in: `\|`, and the backslashes before it twice, so
    /// what is read back is what was typed.
    static func escapingPipes(_ text: String) -> String { pipes(text) { $0 * 2 + 1 } }

    static func unescapingPipes(_ text: String) -> String { pipes(text) { $0 / 2 } }

    /// The text with another number of backslashes before each `|`. One pass, not a regular
    /// expression: a file can hold a run of thousands, and this runs each time it is styled.
    private static func pipes(_ text: String, backslashes: (Int) -> Int) -> String {
        var result = String.UnicodeScalarView()
        var run = 0
        for scalar in text.unicodeScalars {
            if scalar == "\\" { run += 1; continue }
            result.append(contentsOf: repeatElement("\\", count: scalar == "|" ? backslashes(run) : run))
            result.append(scalar)
            run = 0
        }
        result.append(contentsOf: repeatElement("\\", count: run))
        return String(result)
    }

    /// Where a selection's text ends, before its last line breaks: where the note's field opens.
    static func end(of selection: NSRange, in text: NSString) -> Int {
        let end = min(NSMaxRange(selection), text.length)
        var at = end, last = end
        while at > selection.location, [32, 9, 10, 13].contains(text.character(at: at - 1)) {
            at -= 1
            if text.character(at: at) == 10 || text.character(at: at) == 13 { last = at }
        }
        return last
    }

    /// Where a note goes for this selection, or this caret, and the words it is about.
    package static func place(selection: NSRange, text: NSString, notes: [NoteShape], codeBlocks: [CodeShape], tables: [TableShape], styles: [UInt64], body: Int) -> NotePlace? {
        guard var place = spot(selection: selection, text: text, notes: notes, codeBlocks: codeBlocks, tables: tables, styles: styles, body: body) else { return nil }
        let block = place.lead != nil && (codeBlocks.contains { $0.range.location == place.spot }
            || tables.contains { text.lineRange(for: NSRange(location: $0.range.location, length: 0)).location == place.spot })
        if !block {
            // Not the notes at its ends: another one on the same words.
            var start = selection.location, end = min(NSMaxRange(selection), text.length)
            while let note = notes.first(where: { NSMaxRange($0.range) == end && $0.range.location >= start }) { end = note.range.location }
            while let note = notes.first(where: { $0.range.location == start && NSMaxRange($0.range) <= end }) { start = NSMaxRange(note.range) }
            // In a cell the note goes before the pipes and the blanks at the end of what is selected.
            if place.lead == nil, place.spot > start { end = min(end, place.spot) }
            let selected = text.substring(with: NSRange(start..<end))
            place.words = words(place.inCell ? selected.trimmingCharacters(in: CharacterSet(charactersIn: " \t|")) : selected)
            // None when they end on another line than the note's: it is not found by them there.
            if place.lead == nil, let named = place.words, !named.isEmpty {
                let last = named.range(of: gap, options: .backwards).map { String(named[$0.upperBound...]) } ?? named
                let line = text.lineRange(for: NSRange(location: place.spot, length: 0)).location
                if text.range(of: last, options: .literal, range: NSRange(line..<place.spot)).location == NSNotFound { place.words = nil }
            }
        }
        return place
    }

    private static func spot(selection: NSRange, text: NSString, notes: [NoteShape], codeBlocks: [CodeShape], tables: [TableShape], styles: [UInt64], body: Int) -> NotePlace? {
        var spot = end(of: selection, in: text)
        let first = min(selection.location, text.length)
        if let place = blockNotePlace(first: first, end: spot, selected: selection.length > 0, styles: styles, text: text,
                                      codeBlocks: codeBlocks, body: body)
            ?? tableNotePlace(first: first, end: spot, tables: tables, notes: notes, styles: styles, text: text) {
            return place.spot >= body || body == 0 ? place : nil
        }
        if let inside = notes.first(where: { $0.range.location < spot && spot < NSMaxRange($0.range) }) {
            spot = NSMaxRange(inside.range)
        }
        guard spot >= body || body == 0 else { return nil }
        // Not in code: a code block's line, or between the backticks of inline code.
        let line = text.lineRange(for: NSRange(location: spot, length: 0))
        let block = Style([.codeBlock]).rawValue | Style.fence.rawValue
        if (line.location..<NSMaxRange(line)).contains(where: { $0 < styles.count && styles[$0] & block != 0 }) { return nil }
        let code = Style.code.rawValue
        func isCode(_ index: Int) -> Bool { index >= 0 && index < styles.count && styles[index] & code != 0 }
        if isCode(spot - 1), isCode(spot), selection.length == 0 { return nil }
        // Words selected in inline code: after it.
        if isCode(spot - 1) || isCode(spot), selection.length > 0 {
            while spot < text.length, isCode(spot) { spot += 1 }
            while spot < text.length, text.character(at: spot) == 96 { spot += 1 }
        }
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
    /// In a fenced code block: above its opening fence. A selection of lines of code names them, counted from the first line after the fence. From a block's start
    /// to another's end over several lines, after a blank line and before one: above the first.
    /// The note's line takes the indent and `>` of the block's first line.
    private static func blockNotePlace(first: Int, end: Int, selected: Bool, styles: [UInt64],
                                text: NSString, codeBlocks: [CodeShape], body: Int) -> NotePlace? {
        let last = selected ? max(first, end - 1) : first
        func lineStart(_ index: Int) -> Int { text.lineRange(for: NSRange(location: min(index, text.length), length: 0)).location }
        func isBreak(_ index: Int) -> Bool { index >= 0 && index < text.length && (text.character(at: index) == 10 || text.character(at: index) == 13) }
        /// Only blanks and `>` from `start` up to `end`.
        func isBlank(_ start: Int, _ end: Int) -> Bool {
            (start..<max(start, end)).allSatisfy { [32, 9, 62].contains(text.character(at: $0)) }
        }
        func contentsEnd(_ index: Int) -> Int {
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: min(index, text.length), length: 0))
            return contentsEnd
        }
        // A fenced code block the selection starts in.
        func holds(_ range: NSRange) -> Bool {
            range.location <= first && (first < NSMaxRange(range) || (first == NSMaxRange(range) && !isBreak(first - 1)))
        }
        if let code = codeBlocks.first(where: { $0.fenced && holds($0.range) }) {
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
            return NotePlace(spot: start, lead: lead(start, in: text), lines: lines)
        }
        // Whole blocks over several lines.
        let start = lineStart(first)
        guard selected, start != lineStart(last) else { return nil }
        let before = text.substring(with: NSRange(start..<first))
        guard before.range(of: #"^[ \t]*((>[ \t]?)|([-*+][ \t]+)|([0-9]{1,9}[.)][ \t]+)|(\[[ xX]\][ \t]*))*$"#, options: .regularExpression) != nil,
              start == 0 || start == body || isBlank(lineStart(start - 1), contentsEnd(start - 1)),
              text.substring(with: NSRange(end..<contentsEnd(end))).trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        let next = NSMaxRange(text.lineRange(for: NSRange(location: min(end, text.length), length: 0)))
        guard next >= text.length || isBlank(next, contentsEnd(next)) else { return nil }
        // Not in indented code: a note there is code.
        let codeBlock = Style([.codeBlock]).rawValue
        guard start >= styles.count || styles[start] & codeBlock == 0 else { return nil }
        return NotePlace(spot: start, lead: lead(start, in: text), lines: nil)
    }

    /// The indent and `>` a line starts with.
    private static func lead(_ start: Int, in text: NSString) -> String {
        var index = start
        while index < text.length, [32, 9, 62].contains(text.character(at: index)) { index += 1 }
        return text.substring(with: NSRange(start..<index))
    }

    /// A note in a table the selection starts or ends in: in the cell where the selection ends.
    /// Above the header row when no cell can hold it: the `---` row, the whole table selected, a
    /// selection that goes past its end. Nil outside tables.
    private static func tableNotePlace(first: Int, end: Int, tables: [TableShape], notes: [NoteShape],
                                       styles: [UInt64], text: NSString) -> NotePlace? {
        func top(_ table: TableShape) -> Int { text.lineRange(for: NSRange(location: table.range.location, length: 0)).location }
        func holds(_ table: TableShape, _ index: Int) -> Bool { top(table) <= index && index <= NSMaxRange(table.range) }
        guard let table = tables.first(where: { holds($0, first) }) ?? tables.first(where: { holds($0, end) }) else { return nil }
        if let spot = cellSpot(first: first, end: end, table: table, notes: notes, styles: styles, text: text) {
            return NotePlace(spot: spot, inCell: true)
        }
        return NotePlace(spot: top(table), lead: lead(top(table), in: text))
    }

    /// Where a note goes in the cell where the selection ends: as in a line, after the selection or
    /// at the caret, and at the end of the cell's text from its start. Always between the cell's
    /// pipes, and after inline code rather than in it.
    private static func cellSpot(first: Int, end: Int, table shape: TableShape, notes: [NoteShape],
                                 styles: [UInt64], text: NSString) -> Int? {
        let table = TableEdit.table(shape, in: text)
        guard let index = table.rows.firstIndex(where: { $0.line.location <= end && end <= NSMaxRange($0.line) }), index != 1 else { return nil }
        let row = table.rows[index]
        /// Only blanks and the pipes between cells.
        func isBare(_ range: Range<Int>, _ row: Int) -> Bool {
            range.allSatisfy { [32, 9].contains(text.character(at: $0)) || shape.rows[row].pipes.contains($0) }
        }
        let head = shape.rows[0].start
        if first < end, index == table.rows.count - 1, isBare(end..<NSMaxRange(row.line), index),
           first <= NSMaxRange(table.rows[0].line), isBare(head..<max(head, first), 0) { return nil }
        // The text selected ends before the pipes and the blanks at its end.
        var spot = end
        while spot > max(first, row.line.location), isBare(spot - 1..<spot, index) { spot -= 1 }
        let number = TableEdit.cell(at: spot, in: row)
        // The parser drops the cells past the header's last.
        guard number < min(row.cells.count, table.columns) else { return nil }
        let cell = row.cells[number]
        let written = (cell.location..<NSMaxRange(cell)).filter { ![32, 9].contains(text.character(at: $0)) }
        guard let start = written.first, let last = written.last else { return TableEdit.caret(in: cell, of: text) }
        spot = min(max(spot, start), last + 1)
        if spot == start { spot = last + 1 }
        if let inside = notes.first(where: { $0.range.location < spot && spot < NSMaxRange($0.range) }) { spot = NSMaxRange(inside.range) }
        func isCode(_ index: Int) -> Bool { index < styles.count && styles[index] & Style.code.rawValue != 0 }
        if isCode(spot - 1) || isCode(spot) {
            while spot <= last, isCode(spot) { spot += 1 }
            while spot <= last, text.character(at: spot) == 96 { spot += 1 }
        }
        // Not after a backslash that escapes: it would escape the comment's `<`.
        var slashes = spot
        while slashes > start, text.character(at: slashes - 1) == 92 { slashes -= 1 }
        if (spot - slashes) % 2 == 1, spot < NSMaxRange(cell) { spot += 1 }
        return spot
    }

    package static func insertion(_ text: String, at place: NotePlace, source: NSString, selection: NSRange) -> FormatEdit.Change {
        let named = place.lines.map { $0.count == 1 ? "line \($0.lowerBound): " : "lines \($0.lowerBound)-\($0.upperBound): " }
            ?? place.words.map { "\"\($0)\": " } ?? ""
        let comment = comment(place.inCell ? escapingPipes(named + text) : named + text)
        guard let lead = place.lead else {
            return FormatEdit.Change(range: NSRange(location: place.spot, length: 0), text: comment,
                selection: NSRange(location: place.spot + (comment as NSString).length, length: 0))
        }
        var end = 0, contentsEnd = 0
        source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: place.spot, length: 0))
        let ending = end > contentsEnd ? source.substring(with: NSRange(contentsEnd..<end)) : "\n"
        let inserted = lead + comment + ending
        let shift = selection.location >= place.spot ? (inserted as NSString).length : 0
        return FormatEdit.Change(range: NSRange(location: place.spot, length: 0), text: inserted,
            selection: NSRange(location: selection.location + shift, length: selection.length))
    }

    static func removal(_ note: NoteShape, text: NSString) -> NSRange {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: note.range.location, length: 0))
        let rest = text.substring(with: NSRange(start..<note.range.location)) + text.substring(with: NSRange(NSMaxRange(note.range)..<contentsEnd))
        return rest.trimmingCharacters(in: CharacterSet(charactersIn: " \t>")).isEmpty ? NSRange(start..<end) : note.range
    }

    static func keeping(_ selection: NSRange, around range: NSRange, becoming length: Int) -> NSRange {
        func moved(_ index: Int) -> Int {
            if index >= NSMaxRange(range) { return index - range.length + length }
            return index > range.location ? range.location + length : index
        }
        let start = moved(selection.location), end = moved(NSMaxRange(selection))
        return NSRange(location: start, length: max(0, end - start))
    }

    package static func replacement(_ note: NoteShape, typed: String, selection: NSRange) -> FormatEdit.Change? {
        guard let text = cleaned(typed), text != note.said else { return nil }
        let named = note.lines == nil && note.names == nil ? "" : String(note.text.dropLast(note.said.count)).trimmingCharacters(in: .whitespaces) + " "
        let value = comment(note.inCell ? escapingPipes(named + text) : named + text)
        return FormatEdit.Change(range: note.range, text: value,
            selection: keeping(selection, around: note.range, becoming: (value as NSString).length))
    }
}
