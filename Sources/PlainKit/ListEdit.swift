import Foundation

/// What Tab, ⇧Tab and ⌫ do on a list item or a task: the item goes one level in or out, with the
/// lines nested under it. Pure, like `ReturnEdit`, whose reading of a line's markers it uses: a
/// text, a selection and what the parser found in it in; one replacement and the selection after
/// it out. The text view makes the replacement as one undo step.
///
/// Not in front matter, tables or code. The numbers of a numbered list are not changed.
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
    /// styled: ⌫ is pressed often, and typing never waits on a parse it does not need.
    package static func mayTake(_ key: Key, selection: NSRange, text: NSString) -> Bool {
        guard let (_, found) = itemLine(selection: selection, text: text) else { return false }
        return key != .deleteBackward || (selection.length == 0 && selection.location == found.end)
    }

    /// What the key does. `styles` are the parser's, one per UTF-16 unit, and `body` where the text
    /// after the front matter starts.
    package static func outcome(_ key: Key, selection: NSRange, text: NSString, styles: [UInt64], codeBlocks: [CodeShape],
                                tables: [TableShape], body: Int) -> Outcome {
        guard mayTake(key, selection: selection, text: text), selection.location >= body,
              let (line, found) = itemLine(selection: selection, text: text), let item = found.item else { return .plain }
        if tables.contains(where: { NSLocationInRange(line.location, $0.range) || NSLocationInRange($0.range.location, line) }) {
            return .plain
        }
        if codeBlocks.contains(where: { NSLocationInRange(line.location, $0.range) }) { return .plain }
        let indent = indentColumns(item, in: text)
        switch key {
        case .tab:
            guard let sibling = sibling(of: item, indent: indent, depth: found.depth, line: line, in: text) else { return .still }
            let wanted = ReturnEdit.columns(text.substring(with: NSRange(sibling.indentStart..<sibling.gapEnd)))
            return .change(move(item, line: line, depth: found.depth, to: String(repeating: " ", count: wanted),
                                selection: selection, in: text))
        case .backtab, .deleteBackward:
            if indent == 0 {
                guard key == .deleteBackward else { return .still }
                // At the top, ⌫ takes the marker, the box and the blanks after them; the text stays.
                return .change(FormatEdit.Change(range: NSRange(item.markerStart..<found.end), text: "",
                                                 selection: NSRange(location: item.markerStart, length: 0)))
            }
            let outer = parent(of: item, indent: indent, depth: found.depth, line: line, in: text)
                .map { text.substring(with: NSRange($0.indentStart..<$0.markerStart)) } ?? ""
            return .change(move(item, line: line, depth: found.depth, to: outer, selection: selection, in: text))
        }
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

    private static func contents(of line: NSRange, in text: NSString) -> NSRange {
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: line.location, length: 0))
        return NSRange(line.location..<contentsEnd)
    }

    private static func indentColumns(_ item: ReturnEdit.Item, in text: NSString) -> Int {
        ReturnEdit.columns(text.substring(with: NSRange(item.indentStart..<item.markerStart)))
    }

    /// A line's indent at the item's level: the blanks after the first `depth` quote markers, the
    /// item's quote. A `>` after them is the line's own text, a quote nested in an item. Nil for a
    /// line with fewer quotes, and `isBlank` when nothing follows.
    private struct Indent {
        var blanks: NSRange
        var columns: Int
        var isBlank: Bool
    }

    private static func indent(of line: NSRange, depth: Int, in text: NSString) -> Indent? {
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
    private static func linesAbove(_ line: NSRange, depth: Int, in text: NSString,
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
    private static func move(_ item: ReturnEdit.Item, line: NSRange, depth: Int, to newIndent: String,
                             selection: NSRange, in text: NSString) -> FormatEdit.Change {
        let oldIndent = NSRange(item.indentStart..<item.markerStart)
        let old = indentColumns(item, in: text)
        let shift = ReturnEdit.columns(newIndent) - old
        var end = NSMaxRange(line)
        var edits: [(range: NSRange, text: String)] = [(oldIndent, newIndent)]
        var next = NSMaxRange(text.lineRange(for: NSRange(location: line.location, length: 0)))
        while next < text.length {
            let whole = text.lineRange(for: NSRange(location: next, length: 0))
            next = NSMaxRange(whole)
            let below = contents(of: whole, in: text)
            guard let indent = indent(of: below, depth: depth, in: text), !indent.isBlank, indent.columns > old else { break }
            let blankText = text.substring(with: indent.blanks)
            // Spaces before a tab may not move the line: an indent with a tab is written again in spaces.
            let shifted = shift < 0 ? dropColumns(-shift, from: blankText)
                : blankText.contains("\t") ? String(repeating: " ", count: indent.columns + shift)
                : String(repeating: " ", count: shift) + blankText
            edits.append((indent.blanks, shifted))
            end = NSMaxRange(below)
        }
        let span = NSRange(item.indentStart..<end)
        var replacement = ""
        var at = span.location
        for edit in edits {
            replacement += text.substring(with: NSRange(at..<edit.range.location)) + edit.text
            at = NSMaxRange(edit.range)
        }
        replacement += text.substring(with: NSRange(at..<NSMaxRange(span)))
        // The selection keeps its place in the item's text; in the old indent, it goes to the new one.
        let grown = (newIndent as NSString).length - oldIndent.length
        func moved(_ index: Int) -> Int {
            index >= item.markerStart ? index + grown : item.indentStart + min(index - item.indentStart, (newIndent as NSString).length)
        }
        let start = moved(selection.location)
        return FormatEdit.Change(range: span, text: replacement,
                                 selection: NSRange(location: start, length: moved(NSMaxRange(selection)) - start))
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
