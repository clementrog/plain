import Foundation

/// What Return does in a quote, a list item, a task or a code block: the next line goes on with
/// the same markers, and an empty one steps out. Pure, like `FormatEdit`: a text, a selection and
/// what the parser found in it in; one replacement and the caret after it out, or nil where
/// Return types a plain line ending. The text view makes the replacement as one undo step.
///
/// Not in front matter or tables, and in code only the line's leading blanks go on. A numbered
/// list counts by one again, see `ListEdit.Steps`.
package enum ReturnEdit {
    /// The change Return makes, or nil for a plain line ending. `styles` are the parser's, one per
    /// UTF-16 unit, and `body` where the text after the front matter starts.
    package static func change(selection: NSRange, text: NSString, styles: [UInt64], codeBlocks: [CodeShape],
                               tables: [TableShape], body: Int) -> FormatEdit.Change? {
        guard selection.location >= body, NSMaxRange(selection) <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
        // A selection that runs past the line's text: a plain line ending in its place.
        guard NSMaxRange(selection) <= contentsEnd else { return nil }
        // A table's range starts after the quote of its first row.
        if tables.contains(where: { NSLocationInRange(line.location, $0.range) || NSLocationInRange($0.range.location, line) }) {
            return nil
        }
        if let block = codeBlocks.first(where: { NSLocationInRange(line.location, $0.range) }) {
            return inCode(block, line: line.location, contentsEnd: contentsEnd, selection: selection, text: text, styles: styles)
        }
        return continued(line: NSRange(line.location..<contentsEnd), selection: selection, text: text,
                         code: codeBlocks.map(\.range))
    }

    // MARK: Code

    /// On the opening fence of a block that is never closed, at its end: an empty line and the
    /// closing fence. Elsewhere in code, the new line starts with the leading blanks of this one,
    /// and the `>` of a quote around the block.
    private static func inCode(_ block: CodeShape, line start: Int, contentsEnd: Int, selection: NSRange,
                               text: NSString, styles: [UInt64]) -> FormatEdit.Change? {
        let quoteMark = Style.quoteMark.rawValue
        var index = start
        while index < contentsEnd {
            let unit = text.character(at: index)
            let isQuote = unit == 62 && styles.count == text.length && styles[index] & quoteMark != 0
            guard TableEdit.isBlank(unit) || isQuote else { break }
            index += 1
        }
        let prefix = text.substring(with: NSRange(start..<min(index, selection.location)))
        if block.fenced, !block.closed, start == block.range.location, selection.length == 0, selection.location == contentsEnd,
           index < contentsEnd, text.character(at: index) == 96 || text.character(at: index) == 126 {
            let unit = text.character(at: index)
            var end = index
            while end < contentsEnd, text.character(at: end) == unit { end += 1 }
            let fence = text.substring(with: NSRange(index..<end))
            let fencePrefix = text.substring(with: NSRange(start..<index))
            let inserted = "\n" + fencePrefix + "\n" + fencePrefix + fence
            let caret = selection.location + 1 + (fencePrefix as NSString).length
            return FormatEdit.Change(range: selection, text: inserted, selection: NSRange(location: caret, length: 0))
        }
        guard !prefix.isEmpty else { return nil }
        return newLine(prefix, selection: selection)
    }

    // MARK: Quotes and lists

    /// What starts a line: its quote markers, then maybe a list item's marker and task box.
    struct Prefix {
        /// From the start of the line to the end of the last `>` and the blank after it.
        var quote = 0
        /// How many `>`.
        var depth = 0
        /// The list item, if any: where its indent starts (after the quote) and its marker.
        var item: Item?
        /// Where the text of the line starts.
        var end = 0
    }

    struct Item {
        var indentStart: Int
        var markerStart: Int
        /// `-`, `*`, `+`, or the number's `.` or `)`.
        var delimiter: unichar
        var number: Int?
        /// The blanks after the marker, as typed.
        var gap: String
        /// The blanks after a task box, if the item has one.
        var boxGap: String?
        /// Where the blanks after the marker end.
        var gapEnd = 0
    }

    /// Reads the markers at the start of a line, the way the text shows them. Code, front matter
    /// and tables were set apart before.
    static func prefix(of line: NSRange, in text: NSString) -> Prefix {
        var result = Prefix()
        var index = line.location
        let end = NSMaxRange(line)
        func skipBlanks() { while index < end, TableEdit.isBlank(text.character(at: index)) { index += 1 } }
        // Quote markers: blanks, `>`, one blank after it, again.
        while true {
            var at = index
            while at < end, TableEdit.isBlank(text.character(at: at)) { at += 1 }
            guard at < end, text.character(at: at) == 62 else { break }
            at += 1
            if at < end, text.character(at: at) == 32 { at += 1 }
            index = at
            result.depth += 1
            result.quote = index
        }
        if result.depth == 0 { result.quote = line.location }
        result.end = index
        // A list item: blanks, a marker, at least one blank after it.
        let indentStart = index
        skipBlanks()
        let markerStart = index
        guard index < end else { return result }
        let unit = text.character(at: index)
        var number: Int?
        if unit == 45 || unit == 42 || unit == 43 {
            index += 1
        } else {
            while index < end, index - markerStart < 9, (48...57).contains(text.character(at: index)) { index += 1 }
            guard index > markerStart, index < end, text.character(at: index) == 46 || text.character(at: index) == 41 else { return result }
            number = Int(text.substring(with: NSRange(markerStart..<index)))
            index += 1
        }
        let delimiter = text.character(at: index - 1)
        let gapStart = index
        skipBlanks()
        guard index > gapStart else { return result }
        var item = Item(indentStart: indentStart, markerStart: markerStart, delimiter: delimiter, number: number,
                        gap: text.substring(with: NSRange(gapStart..<index)))
        item.gapEnd = index
        // A task box, `[ ]`, `[x]` or `[X]`, then blanks or the end of the line.
        if index + 2 < end, text.character(at: index) == 91, text.character(at: index + 2) == 93,
           [32, 120, 88].contains(text.character(at: index + 1)),
           index + 3 == end || TableEdit.isBlank(text.character(at: index + 3)) {
            index += 3
            let boxGapStart = index
            skipBlanks()
            item.boxGap = text.substring(with: NSRange(boxGapStart..<index))
        }
        result.item = item
        result.end = index
        return result
    }

    /// A rule, `- - -` or `* * *`: three or more of one marker and blanks, nothing else.
    static func isRule(_ range: NSRange, in text: NSString) -> Bool {
        let rest = text.substring(with: range).filter { $0 != " " && $0 != "\t" }
        guard rest.count >= 3, let first = rest.first, "-*_".contains(first) else { return false }
        return rest.allSatisfy { $0 == first }
    }

    /// The marker of the next item after this one: the same bullet, the next number, an empty box.
    private static func nextMarker(_ item: Item, in text: NSString) -> String {
        var marker = text.substring(with: NSRange(item.indentStart..<item.markerStart))
        if let number = item.number { marker += String(number + 1) }
        marker += String(utf16CodeUnits: [item.delimiter], count: 1) + item.gap
        if let boxGap = item.boxGap { marker += "[ ]" + (boxGap.isEmpty ? " " : boxGap) }
        return marker
    }

    static func columns(_ blanks: String) -> Int {
        blanks.reduce(0) { total, character in character == "\t" ? total + 4 - total % 4 : total + 1 }
    }

    private static func continued(line: NSRange, selection: NSRange, text: NSString, code: [NSRange]) -> FormatEdit.Change? {
        let found = prefix(of: line, in: text)
        guard found.depth > 0 || found.item != nil else { return nil }
        if isRule(NSRange(found.quote..<NSMaxRange(line)), in: text) { return nil }
        // In the markers themselves, Return types a plain line ending.
        guard selection.location >= found.end else { return nil }
        let quote = text.substring(with: NSRange(line.location..<found.quote))
        let isEmpty = (found.end..<NSMaxRange(line)).allSatisfy { TableEdit.isBlank(text.character(at: $0)) }
        if let item = found.item {
            let number = item.number ?? 0
            if !isEmpty {
                // The items below count on from the new one.
                return numbered(newLine(quote + nextMarker(item, in: text), selection: selection), item, found: found,
                                line: line, in: text, code: code, first: number + 2)
            }
            // An empty item ends the list: nested, it goes out one level; at the top, the marker goes.
            let out = outer(item, depth: found.depth, line: line, in: text)
            let change = replaceLine(line, with: quote + (out?.marker ?? ""))
            // At the top, the item below takes its number: first in its place, or one more than the
            // item above. Nested, the items left below are nested under it now: their own list, from 1.
            guard let out else { return numbered(change, item, found: found, line: line, in: text, code: code, first: number) }
            var joined: ListEdit.Count?
            if let (_, parent) = out.parent, let parentNumber = parent.number {
                // In the list it joins, the items below count on from it.
                let level = ListEdit.Level(depth: found.depth, indent: ListEdit.indentColumns(parent, in: text),
                                           delimiter: parent.delimiter)
                joined = ListEdit.Count(start: line.location, level: level, first: parentNumber + 1, changed: line.location)
            }
            return numbered(change, item, found: found, line: line, in: text, code: code, first: 1, joined: joined)
        }
        if !isEmpty { return newLine(quote, selection: selection) }
        // An empty quote line steps out of one quote: `> > ` becomes `> `, `> ` an empty line.
        var last = found.quote - 1
        while text.character(at: last) != 62 { last -= 1 }
        return replaceLine(line, with: text.substring(with: NSRange(line.location..<last)))
    }

    /// Return's change on an item, then the numbers: its list counts by one, the items below it
    /// from `first` when no item of the list is above them; `joined`, the list an item going out
    /// joins, counts by one too, and so do the numbered lists next to the change, which an empty
    /// bullet that goes may join. A bullet's own list has none.
    private static func numbered(_ change: FormatEdit.Change, _ item: Item, found: Prefix, line: NSRange, in text: NSString,
                                 code: [NSRange], first: Int, joined: ListEdit.Count? = nil) -> FormatEdit.Change {
        var steps = ListEdit.Steps(text, selection: change.selection, code: code)
        steps.apply([ListEdit.Edit(range: change.range, text: change.text)])
        steps.selection = change.selection
        var lists = (joined.map { [$0] } ?? [])
            + ListEdit.around(change.range.location, change.range.location + (change.text as NSString).length,
                              in: steps.text, code: steps.code)
        guard item.number != nil || !lists.isEmpty else { return change }
        if item.number != nil {
            // From the line after the one the item ends on: after the new item, or the emptied one.
            let level = ListEdit.Level(depth: found.depth, indent: ListEdit.indentColumns(item, in: text), delimiter: item.delimiter)
            let end = change.range.location + (change.text as NSString).length
            lists.append(ListEdit.Count(start: NSMaxRange(steps.text.lineRange(for: NSRange(location: end, length: 0))),
                                        level: level, first: first, changed: change.range.location))
        }
        steps.count(lists)
        return steps.change ?? change
    }

    /// For an empty item with an indent: the marker of the next item of the list it is nested in,
    /// found on a line above with less indent and as many `>`, and that item with its line.
    /// Without one, the same marker with no indent. Nil for an item with no indent.
    private static func outer(_ item: Item, depth: Int, line: NSRange, in text: NSString) -> (marker: String, parent: (NSRange, Item)?)? {
        let indent = columns(text.substring(with: NSRange(item.indentStart..<item.markerStart)))
        guard indent > 0 else { return nil }
        var start = line.location
        var looked = 0
        while start > 0, looked < 500 {
            looked += 1
            let above = text.lineRange(for: NSRange(location: start - 1, length: 0))
            start = above.location
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: above.location, length: 0))
            let found = prefix(of: NSRange(above.location..<contentsEnd), in: text)
            guard found.depth == depth else { break }
            if let parent = found.item {
                if columns(text.substring(with: NSRange(parent.indentStart..<parent.markerStart))) < indent {
                    return (nextMarker(parent, in: text), (NSRange(above.location..<contentsEnd), parent))
                }
            } else if found.quote < contentsEnd, !TableEdit.isBlank(text.character(at: found.quote)) {
                // Text with no indent: the list ended above.
                break
            }
        }
        var flat = item
        flat.indentStart = item.markerStart
        return (nextMarker(flat, in: text), nil)
    }

    /// A line ending at the selection, then `prefix`: the caret after it.
    private static func newLine(_ prefix: String, selection: NSRange) -> FormatEdit.Change {
        let inserted = "\n" + prefix
        return FormatEdit.Change(range: selection, text: inserted,
                                 selection: NSRange(location: selection.location + (inserted as NSString).length, length: 0))
    }

    /// The line's text becomes `replacement`, the caret at its end.
    private static func replaceLine(_ line: NSRange, with replacement: String) -> FormatEdit.Change {
        FormatEdit.Change(range: line, text: replacement,
                          selection: NSRange(location: line.location + (replacement as NSString).length, length: 0))
    }
}
