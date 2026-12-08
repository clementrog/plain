import Foundation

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

package enum NoteEdit {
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

    static func place(selection: NSRange, text: NSString, notes: [NoteShape], codeBlocks: [CodeShape], tables: [TableShape], styles: [UInt64], body: Int) -> NotePlace? {
        var spot = min(NSMaxRange(selection), text.length)
        func isBreak(_ index: Int) -> Bool { index >= 0 && index < text.length && (text.character(at: index) == 10 || text.character(at: index) == 13) }
        if selection.length > 0, spot > selection.location, isBreak(spot - 1) {
            spot -= 1
            if spot > selection.location, text.character(at: spot) == 10, isBreak(spot - 1), text.character(at: spot - 1) == 13 { spot -= 1 }
        }
        if let place = blockNotePlace(first: min(selection.location, text.length), end: spot, selected: selection.length > 0,
                                      tables: tables, styles: styles, text: text, codeBlocks: codeBlocks, body: body) {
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
    private static func blockNotePlace(first: Int, end: Int, selected: Bool, tables: [TableShape], styles: [UInt64],
                                text: NSString, codeBlocks: [CodeShape], body: Int) -> NotePlace? {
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
              start == 0 || start == body || isBlank(lineStart(start - 1), contentsEnd(start - 1)),
              text.substring(with: NSRange(end..<contentsEnd(end))).trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        let next = NSMaxRange(text.lineRange(for: NSRange(location: min(end, text.length), length: 0)))
        guard next >= text.length || isBlank(next, contentsEnd(next)) else { return nil }
        // Not in indented code: a note there is code.
        let codeBlock = Style([.codeBlock]).rawValue
        guard start >= styles.count || styles[start] & codeBlock == 0 else { return nil }
        return NotePlace(spot: start, lead: lead(start), lines: nil)
    }

    static func insertion(_ text: String, at place: NotePlace, source: NSString, selection: NSRange) -> FormatEdit.Change {
        let named = place.lines.map { $0.count == 1 ? "line \($0.lowerBound): " : "lines \($0.lowerBound)-\($0.upperBound): " } ?? ""
        let comment = comment(named + text)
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

    static func replacement(_ note: NoteShape, typed: String, selection: NSRange) -> FormatEdit.Change? {
        guard let text = cleaned(typed), text != note.said else { return nil }
        let named = note.lines == nil ? "" : String(note.text.dropLast(note.said.count)).trimmingCharacters(in: .whitespaces) + " "
        let value = comment(named + text)
        return FormatEdit.Change(range: note.range, text: value,
            selection: keeping(selection, around: note.range, becoming: (value as NSString).length))
    }
}
