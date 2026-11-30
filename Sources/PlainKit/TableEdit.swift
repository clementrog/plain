import Foundation

/// What the table commands do to the raw Markdown: `/table` then Return, Table > Insert Table,
/// Tab and ⇧Tab in a table. Pure: a text, its styles and its tables in, one replacement and
/// where the caret goes out. The text view makes the replacement the way typing does.
///
/// Only the bytes a command must change are changed. A new row is written `|  |  |`, with both
/// outer pipes whatever the other rows look like: a row whose first or last cell is empty needs
/// its outer pipe, or the parser does not see that cell.
package enum TableEdit {
    package struct Change: Equatable {
        /// What to replace, in the text before the change, and with what. Nil: the caret only moves.
        package var range: NSRange?
        package var text = ""
        /// Where the caret goes, in the text after the change.
        package var caret: Int
    }

    /// One row of a table, as it is in the text.
    struct Row {
        /// The line, without its line ending.
        var line: NSRange
        /// `\n`, `\r\n`, or nothing on the last line of the text.
        var ending: String
        /// What comes before the row on its line: an indent, the `>` of a quote.
        var prefix: String
        /// The content of each cell, between its pipes. A pipe at the start of the row opens the
        /// first cell and ends none; what follows the last pipe is a cell unless it is only blanks.
        var cells: [NSRange]
    }

    struct Table {
        /// In order. The second is the `---` row.
        var rows: [Row]

        /// As many as the header row has: the parser reads that many in every row.
        var columns: Int { rows.first?.cells.count ?? 0 }

        /// The line ending of the table's rows.
        var ending: String { rows.first { !$0.ending.isEmpty }?.ending ?? "\n" }
    }

    /// An empty table has this many columns, and this many rows under its header.
    static let newColumns = 3
    static let newRows = 2

    // MARK: Reading a table

    static func table(_ shape: TableShape, in text: NSString) -> Table {
        Table(rows: shape.rows.map { shapeRow in
            let line = lineContents(at: shapeRow.start, in: text)
            let end = NSMaxRange(text.lineRange(for: NSRange(location: shapeRow.start, length: 0)))
            let opens = shapeRow.pipes.first == shapeRow.start
            var cells: [NSRange] = []
            var cellStart = shapeRow.start
            for pipe in shapeRow.pipes {
                if pipe > shapeRow.start || !opens { cells.append(NSRange(cellStart..<pipe)) }
                cellStart = pipe + 1
            }
            if (cellStart..<NSMaxRange(line)).contains(where: { !isBlank(text.character(at: $0)) }) {
                cells.append(NSRange(cellStart..<NSMaxRange(line)))
            }
            return Row(line: line, ending: text.substring(with: NSRange(NSMaxRange(line)..<end)),
                       prefix: text.substring(with: NSRange(line.location..<shapeRow.start)), cells: cells)
        })
    }

    /// The table, row and cell that hold the selection, when it stays inside one row.
    static func locate(_ selection: NSRange, in tables: [TableShape], text: NSString) -> (table: Table, row: Int, cell: Int)? {
        for shape in tables {
            guard let first = shape.rows.first, let last = shape.rows.last else { continue }
            let top = text.lineRange(for: NSRange(location: first.start, length: 0)).location
            let bottom = NSMaxRange(lineContents(at: last.start, in: text))
            guard selection.location >= top, selection.location <= bottom else { continue }
            let table = table(shape, in: text)
            guard let row = table.rows.firstIndex(where: {
                selection.location >= $0.line.location && NSMaxRange(selection) <= NSMaxRange($0.line)
            }) else { return nil }
            return (table, row, cell(at: selection.location, in: table.rows[row]))
        }
        return nil
    }

    /// The cell a position is in: the first one that ends at or after it, or the last one.
    static func cell(at position: Int, in row: Row) -> Int {
        row.cells.firstIndex { position <= NSMaxRange($0) } ?? max(row.cells.count - 1, 0)
    }

    /// Where the caret goes in a cell: after its text, or after the first blank of an empty cell.
    static func caret(in cell: NSRange, of text: NSString) -> Int {
        var end = NSMaxRange(cell)
        while end > cell.location, isBlank(text.character(at: end - 1)) { end -= 1 }
        return end > cell.location ? end : cell.location + min(cell.length, 1)
    }

    // MARK: Tab

    /// Tab and ⇧Tab in a table: the next or the previous cell, row after row, over the `---` row.
    /// Tab in the last cell adds a row. ⇧Tab in the first cell stays there. Nil when the selection
    /// is not inside one row of a table.
    package static func nextCell(forward: Bool, selection: NSRange, text: NSString, tables: [TableShape]) -> Change? {
        guard let (table, row, cell) = locate(selection, in: tables, text: text) else { return nil }
        let rows = table.rows
        func usable(_ index: Int) -> Bool { index != 1 && !rows[index].cells.isEmpty }
        var target: (row: Int, cell: Int)?
        if forward {
            if row != 1, cell + 1 < rows[row].cells.count {
                target = (row, cell + 1)
            } else if let next = rows.indices.first(where: { $0 > row && usable($0) }) {
                target = (next, 0)
            }
        } else {
            if row != 1, cell > 0 {
                target = (row, cell - 1)
            } else if let previous = rows.indices.last(where: { $0 < row && usable($0) }) {
                target = (previous, rows[previous].cells.count - 1)
            }
        }
        if let target { return Change(caret: caret(in: rows[target.row].cells[target.cell], of: text)) }
        guard forward else { return Change(caret: selection.location) }
        return addRow(after: rows.count - 1, in: table, column: 0)
    }

    // MARK: New rows

    /// An empty row: `|  |  |`, after the prefix of the row it goes next to.
    static func emptyRow(_ columns: Int, prefix: String) -> String {
        prefix + "|" + Array(repeating: "  ", count: max(columns, 1)).joined(separator: "|") + "|"
    }

    /// Where the caret goes in cell `column` of a row made by `emptyRow`, from the start of its line.
    static func caretInEmptyRow(_ column: Int, prefix: String) -> Int {
        prefix.utf16.count + 3 * column + 2
    }

    /// An empty row under row `index`, in the table's line ending, with the caret in its cell `column`.
    static func addRow(after index: Int, in table: Table, column: Int) -> Change {
        let row = table.rows[index]
        let ending = table.ending
        let new = emptyRow(table.columns, prefix: row.prefix)
        let caret = caretInEmptyRow(min(column, max(table.columns - 1, 0)), prefix: row.prefix)
        guard row.ending.isEmpty else {
            let at = NSMaxRange(row.line) + row.ending.utf16.count
            return Change(range: NSRange(location: at, length: 0), text: new + ending, caret: at + caret)
        }
        // The last line of the text: the row goes after a line ending of its own.
        let at = NSMaxRange(row.line)
        return Change(range: NSRange(location: at, length: 0), text: ending + new, caret: at + ending.utf16.count + caret)
    }

    // MARK: Rows and columns

    /// The commands of the Table menu that change a table.
    package enum Command: Int, CaseIterable {
        case rowAbove, rowBelow, columnLeft, columnRight, deleteRow, deleteColumn
    }

    /// A command on the table, row and cell that hold the selection. Nil where the command is off:
    /// outside a table, a row above the header, deleting the header, the `---` row or the last column.
    package static func edit(_ command: Command, selection: NSRange, text: NSString, tables: [TableShape]) -> Change? {
        guard let (table, row, cell) = locate(selection, in: tables, text: text), table.columns > 0 else { return nil }
        let column = min(cell, table.columns - 1)
        switch command {
        case .rowAbove:
            guard row >= 2 else { return nil }
            return addRow(before: row, in: table, column: column)
        case .rowBelow:
            return addRow(after: max(row, 1), in: table, column: column)
        case .deleteRow:
            guard row >= 2 else { return nil }
            return deleteRow(row, in: table, column: column, text: text)
        case .columnLeft, .columnRight:
            let at = command == .columnLeft ? column : column + 1
            return rewrite(table, text: text, caretRow: row) { index, cells in
                guard at <= cells.count, !cells.isEmpty else { return nil }
                cells.insert(index == 1 ? "---" : "  ", at: at)
                return at
            }
        case .deleteColumn:
            guard table.columns > 1 else { return nil }
            return rewrite(table, text: text, caretRow: row) { _, cells in
                guard column < cells.count else { return nil }
                cells.remove(at: column)
                return min(column, cells.count - 1)
            }
        }
    }

    /// An empty row above row `index`, with its prefix, the caret in its cell `column`.
    private static func addRow(before index: Int, in table: Table, column: Int) -> Change {
        let row = table.rows[index]
        let at = row.line.location
        return Change(range: NSRange(location: at, length: 0), text: emptyRow(table.columns, prefix: row.prefix) + table.ending,
                      caret: at + caretInEmptyRow(column, prefix: row.prefix))
    }

    /// Row `index` goes, line ending and all. The caret goes to the row that takes its place, or
    /// to the row before when it was the last, in the same column.
    private static func deleteRow(_ index: Int, in table: Table, column: Int, text: NSString) -> Change {
        let row = table.rows[index]
        // The last line of the text has no line ending: the one before it goes instead.
        let range = row.ending.isEmpty
            ? NSRange(NSMaxRange(table.rows[index - 1].line)..<NSMaxRange(row.line))
            : NSRange(row.line.location..<NSMaxRange(row.line) + row.ending.utf16.count)
        let target = index + 1 < table.rows.count ? index + 1 : (index - 1 >= 2 ? index - 1 : 0)
        let cells = table.rows[target].cells
        var caret = cells.isEmpty ? table.rows[target].line.location + table.rows[target].prefix.utf16.count
            : self.caret(in: cells[min(column, cells.count - 1)], of: text)
        if caret >= NSMaxRange(range) { caret -= range.length }
        return Change(range: range, text: "", caret: caret)
    }

    /// Every row of a table written again, its cells changed by `change`, as one replacement of the
    /// table's lines. `change` gets a row's index and its cells as text, and answers the cell the
    /// caret goes to in that row, or nil to leave the row as it is. Rows it leaves keep their bytes.
    ///
    /// A changed row whose first or last cell is now empty needs that outer pipe, and a row left
    /// with no pipe at all needs a closing one: it would no longer be a row of a table. A row whose
    /// first cell changed gets an opening pipe too: without it, a cell that now starts the line,
    /// `# B` or `- c`, would start a heading or a list. When one changed row needs an outer pipe,
    /// every changed row gets it, so the rows still end alike and the table is still drawn as a
    /// grid. A row left with no cell is written `||`, one empty cell. A pipe written after a cell
    /// that ends in an odd run of backslashes gets a blank before it, or the last backslash would
    /// escape it: only the last cell of a row with no closing pipe can end that way.
    private static func rewrite(_ table: Table, text: NSString, caretRow: Int,
                                _ change: (_ index: Int, _ cells: inout [String]) -> Int?) -> Change? {
        struct Changed {
            var cells: [String]
            var target: Int
            var opens: Bool
            var closes: Bool
            /// The blanks after the closing pipe.
            var after: String
            /// Its first cell is not the one it had.
            var newFirst: Bool
        }
        func isEmpty(_ cell: String?) -> Bool { cell.map { $0.utf16.allSatisfy(isBlank) } ?? false }
        var changed: [Int: Changed] = [:]
        for (index, row) in table.rows.enumerated() {
            let before = row.cells.map { text.substring(with: $0) }
            var cells = before
            guard let target = change(index, &cells) else { continue }
            let rowStart = row.line.location + row.prefix.utf16.count
            let last = row.cells.last.map(NSMaxRange) ?? rowStart
            let closes = !row.cells.isEmpty && last < NSMaxRange(row.line) && text.character(at: last) == 124
            changed[index] = Changed(cells: cells, target: target,
                                     opens: rowStart < NSMaxRange(row.line) && text.character(at: rowStart) == 124, closes: closes,
                                     after: closes ? text.substring(with: NSRange(last + 1..<NSMaxRange(row.line))) : "",
                                     newFirst: cells.first != before.first)
        }
        let leading = changed.values.contains { !$0.opens && (isEmpty($0.cells.first) || $0.newFirst) }
        let trailing = changed.values.contains { !$0.closes && (isEmpty($0.cells.last) || (!$0.opens && !leading && $0.cells.count < 2)) }

        let start = table.rows[0].line.location
        let end = NSMaxRange(table.rows[table.rows.count - 1].line)
        var written = ""
        var caret: Int?
        for (index, row) in table.rows.enumerated() {
            if index != 0 { written += table.rows[index - 1].ending }
            guard let new = changed[index] else {
                written += text.substring(with: row.line)
                continue
            }
            func pipe() {
                var backslashes = 0
                for unit in line.utf16.reversed() {
                    guard unit == 92 else { break }
                    backslashes += 1
                }
                line += backslashes % 2 == 1 ? " |" : "|"
            }
            let none = new.cells.isEmpty
            var line = row.prefix + (new.opens || leading || none ? "|" : "")
            for (number, cell) in new.cells.enumerated() {
                if number > 0 { pipe() }
                if index == caretRow, number == new.target {
                    let inCell = self.caret(in: NSRange(location: 0, length: cell.utf16.count), of: cell as NSString)
                    caret = start + written.utf16.count + line.utf16.count + inCell
                }
                line += cell
            }
            // A row left with no cell: the caret goes after its opening pipe.
            if index == caretRow, caret == nil { caret = start + written.utf16.count + line.utf16.count }
            if new.closes || trailing || none { pipe() }
            written += line + new.after
        }
        guard let caret else { return nil }
        return Change(range: NSRange(start..<end), text: written, caret: caret)
    }

    // MARK: New tables

    /// `/table` alone on the caret's line, with the caret after it, then Return: the line becomes
    /// an empty table. Not in code, front matter, HTML or a table, where it is text like any other.
    package static func slashTable(selection: NSRange, text: NSString, styles: [UInt64], tables: [TableShape], body: Int) -> Change? {
        guard selection.length == 0 else { return nil }
        let line = lineContents(at: selection.location, in: text)
        let start = prefixEnd(of: line, in: text)
        let word = NSRange(location: start, length: 6)
        guard NSMaxRange(word) <= NSMaxRange(line), text.substring(with: word) == "/table",
              (NSMaxRange(word)..<NSMaxRange(line)).allSatisfy({ isBlank(text.character(at: $0)) }),
              selection.location >= NSMaxRange(word), isPlain(line, text: text, styles: styles, body: body),
              !holdsTable(line, text: text, tables: tables) else { return nil }
        return template(on: line, replacing: true, prefix: text.substring(with: NSRange(line.location..<start)), text: text,
                        check: endsAfterCode(line, text: text, styles: styles))
    }

    /// Table > Insert Table: an empty table on the caret's line when it holds nothing else, or
    /// below it, in the same quote or indent. Not in code, front matter, HTML or a table.
    package static func insertTable(selection: NSRange, text: NSString, styles: [UInt64], tables: [TableShape], body: Int) -> Change? {
        let line = lineContents(at: selection.location, in: text)
        guard NSMaxRange(selection) <= NSMaxRange(line), isPlain(line, text: text, styles: styles, body: body),
              !holdsTable(line, text: text, tables: tables) else { return nil }
        if let slash = slashTable(selection: NSRange(location: NSMaxRange(line), length: 0), text: text, styles: styles,
                                  tables: tables, body: body) {
            return slash
        }
        let start = prefixEnd(of: line, in: text)
        let empty = (start..<NSMaxRange(line)).allSatisfy { isBlank(text.character(at: $0)) }
        return template(on: line, replacing: empty, prefix: text.substring(with: NSRange(line.location..<start)), text: text,
                        check: endsAfterCode(line, text: text, styles: styles))
    }

    /// An empty table that takes the place of a line, or goes below it. A blank line goes between
    /// it and a line of text before or after it: without one the parser does not see a table.
    ///
    /// The rows take the line's indent and quote markers. Four blanks or more can turn them into
    /// code once a blank line is above them, as for the lazy continuation of a paragraph; and the
    /// empty last line after code may still be in that code (`check`). In both cases the parser
    /// decides. When it sees no table, the rows keep only the quote markers, and if that is all
    /// they had, nothing is made.
    private static func template(on line: NSRange, replacing: Bool, prefix: String, text: NSString, check: Bool) -> Change? {
        let whole = text.lineRange(for: NSRange(location: line.location, length: 0))
        let ending = whole.length > line.length ? text.substring(with: NSRange(NSMaxRange(line)..<NSMaxRange(whole)))
            : firstLineEnding(in: text)
        // A blank line in the same quote: its `>` and nothing after.
        var blank = prefix
        while let last = blank.utf16.last, isBlank(last) { blank.removeLast() }
        let rule = prefix + "|" + Array(repeating: "---", count: newColumns).joined(separator: "|") + "|"
        let rows = [emptyRow(newColumns, prefix: prefix), rule] + Array(repeating: emptyRow(newColumns, prefix: prefix), count: newRows)
        var before = ""
        if !replacing {
            before = ending + blank + ending
        } else if line.location > 0, !isBlankLine(lineContents(at: line.location - 1, in: text), text: text) {
            before = blank + ending
        }
        var after = ""
        if NSMaxRange(whole) < text.length, !isBlankLine(lineContents(at: NSMaxRange(whole), in: text), text: text) {
            after = ending + blank
        }
        let range = replacing ? line : NSRange(location: NSMaxRange(line), length: 0)
        let change = Change(range: range, text: before + rows.joined(separator: ending) + after,
                            caret: range.location + before.utf16.count + caretInEmptyRow(0, prefix: prefix))
        guard check || prefix.contains("\t") || prefix.contains("    ") else { return change }
        let header = range.location + before.utf16.count + prefix.utf16.count
        let made = text.replacingCharacters(in: range, with: change.text)
        if Styler.style(made).tables.contains(where: { $0.rows.first?.start == header }) { return change }
        let quotes = String(repeating: "> ", count: prefix.filter { $0 == ">" }.count)
        guard quotes != prefix else { return nil }
        return template(on: line, replacing: replacing, prefix: quotes, text: text, check: check)
    }

    // MARK: Lines

    static func lineContents(at position: Int, in text: NSString) -> NSRange {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: min(position, text.length), length: 0))
        return NSRange(start..<contentsEnd)
    }

    private static func firstLineEnding(in text: NSString) -> String {
        let newline = text.range(of: "\n")
        guard newline.location != NSNotFound else { return "\n" }
        return newline.location > 0 && text.character(at: newline.location - 1) == 13 ? "\r\n" : "\n"
    }

    static func isBlank(_ unit: unichar) -> Bool { unit == 32 || unit == 9 }

    /// Where a line's indent and quote markers end.
    private static func prefixEnd(of line: NSRange, in text: NSString) -> Int {
        var index = line.location
        while index < NSMaxRange(line), isBlank(text.character(at: index)) || text.character(at: index) == 62 { index += 1 }
        return index
    }

    /// A line of blanks and quote markers only.
    private static func isBlankLine(_ line: NSRange, text: NSString) -> Bool {
        prefixEnd(of: line, in: text) == NSMaxRange(line)
    }

    /// A line the parser reads as Markdown: not in front matter, code or HTML. Code and HTML are
    /// in the mono font, and so are the markers of a quote or a list item: the line is judged by
    /// the last character of its text, or by its line ending when it has none. The empty last line
    /// of a text has neither: it is judged by the line before, and after code the parser decides,
    /// see `endsAfterCode`.
    private static func isPlain(_ line: NSRange, text: NSString, styles: [UInt64], body: Int) -> Bool {
        guard line.location >= body, styles.count == text.length else { return false }
        let code = Style([.codeBlock, .mono]).rawValue
        var last = NSMaxRange(line) - 1
        let start = prefixEnd(of: line, in: text)
        while last >= start, isBlank(text.character(at: last)) { last -= 1 }
        if last >= start { return styles[last] & code == 0 }
        if NSMaxRange(line) < text.length { return styles[NSMaxRange(line)] & code == 0 }
        guard line.location > 0 else { return true }
        let before = styles[line.location - 1]
        return before & code == 0 || before & Style.codeBlock.rawValue != 0
    }

    /// The last line of a text, blank (blanks and quote markers only), right after code: whether the
    /// code goes on into it or ended before (a closing fence, a quote that ends) only the parser can say.
    private static func endsAfterCode(_ line: NSRange, text: NSString, styles: [UInt64]) -> Bool {
        isBlankLine(line, text: text) && NSMaxRange(line) == text.length && line.location > 0 && styles.count == text.length
            && styles[line.location - 1] & Style.codeBlock.rawValue != 0
    }

    private static func holdsTable(_ line: NSRange, text: NSString, tables: [TableShape]) -> Bool {
        tables.contains { shape in
            shape.rows.contains { NSLocationInRange($0.start, NSRange(location: line.location, length: line.length + 1)) }
        }
    }
}
