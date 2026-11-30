import AppKit

extension NSAttributedString.Key {
    /// On a row of a table that is drawn from another place than a plain line, or with its own
    /// tab stops: what was asked for, as text, so a later pass can tell if it still holds.
    static let plainTableRow = NSAttributedString.Key("PlainTableRow")
    /// On a character of a table drawn as a grid that is drawn as part of its lines, not as itself:
    /// `TableLayout.gridPipe` for a pipe, `TableLayout.gridRule` for the `---` row.
    static let plainGrid = NSAttributedString.Key("PlainGrid")
}

/// Lines the columns of a table up by drawing, never by changing the text.
///
/// A cell is as wide as what is drawn of it: a marker that is hidden takes no room, so widths
/// come from the visible characters in the font each is drawn in, not from a count of characters. When the caret is in a
/// row, that row shows its markers and is measured with them.
///
/// Three things are drawn differently, all of them attributes:
/// - extra space after a cell (`.kern` on its last drawn character);
/// - where a row starts, when rows are not indented alike or one has no leading pipe;
/// - where each tab of a row ends: a tab is as wide as the place it starts from makes it, so
///   every tab of a table row gets its own stop, at the place this layout worked out.
///
/// A table whose columns are all lined up, or all but the last, is drawn as a grid: lines in
/// place of its pipes and between its rows, its `---` row a thin line. Its last column, when it
/// does not fit, wraps inside itself. A table with another column too wide is a grid too: its
/// short columns keep their width, its long ones share the rest, and `TableTypesetter` lays each
/// cell out in its own column, so a row is as tall as its tallest cell. A table whose rows do not
/// all end alike keeps its pipes, dimmed.
package enum TableLayout {
    static let gridPipe = 1
    static let gridRule = 2

    struct Pad {
        /// The character the extra space is drawn after.
        var range: NSRange
        var width: CGFloat
    }

    /// How one row is drawn, when not like a plain line.
    struct Row {
        /// The whole source line, with its line ending.
        var line: NSRange
        /// Where the line starts, from the left margin.
        var indent: CGFloat
        /// Where each tab of the line ends, from the left margin, in order.
        var tabs: [CGFloat]
        /// In a grid whose last column wraps: where its wrapped lines start, from the left margin,
        /// and how far before the right margin they stop.
        var wrapIndent: CGFloat = 0
        var rightIndent: CGFloat = 0
        /// In a grid: room above and below the row's text.
        var padding: CGFloat = 0
        /// A row whose cells are laid out each in its own column: its geometry is in a `WrappedRow`,
        /// not in attributes, so its key does not change with the width.
        var wrappedIdentity: String = ""

        var key: String {
            if !wrappedIdentity.isEmpty { return wrappedIdentity }
            return String(format: "%.2f", indent) + "|" + tabs.map { String(format: "%.2f", $0) }.joined(separator: ",")
                + "|" + String(format: "%.2f|%.2f|%.2f", wrapIndent, rightIndent, padding)
        }

        var paragraph: NSParagraphStyle {
            let style = Theme.paragraph(headIndent: wrapIndent, spaceBefore: padding, spaceAfter: padding)
                .mutableCopy() as! NSMutableParagraphStyle
            style.firstLineHeadIndent = indent
            style.tabStops = tabs.map { NSTextTab(textAlignment: .left, location: $0) }
            if rightIndent > 0 { style.tailIndent = -rightIndent }
            return style
        }
    }

    /// A table drawn as a grid. Positions are from the left margin, as everywhere in a plan.
    package struct Grid {
        /// The source lines of its rows, line endings included, in order. The second is the `---` row.
        package var rows: [NSRange]
        /// Where the vertical lines are.
        var verticals: [CGFloat]
        /// Where the horizontal lines start and stop.
        var left: CGFloat
        var right: CGFloat
    }

    /// A piece of a wrapped row laid out in a space of its own: a cell, a pipe, or what comes
    /// before the row on its line. Positions are from the left margin.
    package struct Cell: Equatable {
        package var range: NSRange
        package var left: CGFloat
        package var width: CGFloat
        /// The text of a cell, not a pipe: blanks at its start stay together.
        var content: Bool
        /// Where its wrapped lines start, from `left`: after the blanks at its start.
        var wrapInset: CGFloat = 0
        var leadingLength: Int = 0
    }

    /// A row of a table whose cells are laid out each in its own column.
    package struct WrappedRow: Equatable {
        /// The whole source line, with its line ending.
        package var line: NSRange
        package var cells: [Cell]
        /// The `---` row.
        package var rule: Bool

        /// The same row after the text before it grew or shrank by `offset` characters.
        func moved(by offset: Int) -> WrappedRow {
            var row = self
            row.line.location += offset
            for index in row.cells.indices { row.cells[index].range.location += offset }
            return row
        }
    }

    struct Plan {
        /// Keyed by the position of the character the space goes after.
        var pads: [Int: Pad] = [:]
        /// Keyed by the position where the row's line starts.
        var rows: [Int: Row] = [:]
        var grids: [Grid] = []
        /// Keyed by the position where the row's line starts.
        var wrappedRows: [Int: WrappedRow] = [:]
        /// What each character drawn as part of a grid is: `gridPipe` or `gridRule`.
        var gridCharacters: [Int: Int] = [:]
        var isEmpty: Bool { pads.isEmpty && rows.isEmpty && grids.isEmpty }
    }

    private static var measured: [String: CGFloat] = [:]
    private static var tabInterval: CGFloat { Theme.advance * 4 }

    /// A tab ends at the next stop, every four character cells from the left margin.
    private static func stop(after x: CGFloat) -> CGFloat {
        (floor(x / tabInterval + 0.0001) + 1) * tabInterval
    }

    /// `available` is the width a line can take. Columns are lined up from the left for as long
    /// as their right edge fits in it. From the first column that would not fit, cells are left
    /// as typed: padding them would push every row past the edge of the window and wrap them all.
    static func plan(for tables: [TableShape], text: NSString, styles: [UInt64], revealed: NSRange?,
                     available: CGFloat?) -> Plan {
        var plan = Plan()
        let marker = Style.marker.rawValue

        /// Walks what is drawn of a stretch of text, from a place on the line.
        /// Answers where it ends, the last character drawn, and where each tab ends.
        func walk(_ range: Range<Int>, from start: CGFloat, shown: Bool) -> (end: CGFloat, last: Int?, tabs: [(at: Int, end: CGFloat)]) {
            var x = start
            var last: Int?
            var tabs: [(at: Int, end: CGFloat)] = []
            var cells = 0 // plain ASCII characters of the mono font waiting to be counted
            var other = "" // anything else waiting to be measured, all in `otherFont`
            var otherFont: NSFont?
            func flush() {
                x += CGFloat(cells) * Theme.advance
                if let otherFont, !other.isEmpty { x += measure(other, in: otherFont) }
                cells = 0
                other = ""
                otherFont = nil
            }
            var position = range.lowerBound
            while position < range.upperBound {
                // Printable ASCII not followed by a combining mark (they start at U+0300) is a whole
                // character: asking the text system for each one was most of a keystroke.
                let first = text.character(at: position)
                let character = first >= 0x20 && first <= 0x7E && (position + 1 == text.length || text.character(at: position + 1) < 0x300)
                    ? NSRange(location: position, length: 1) : text.rangeOfComposedCharacterSequence(at: position)
                defer { position = max(NSMaxRange(character), position + 1) }
                guard shown || styles[position] & marker == 0 else {
                    // A note's mark has the room of its first character.
                    if styles[position] & Style.noteStart.rawValue != 0 {
                        flush()
                        x += Notes.markRoom
                    }
                    continue
                }
                let unit = text.character(at: position)
                // The font the character is drawn in: bold and italic are wider in the sans font.
                // In the mono font every weight and slant is one cell wide.
                let font = Theme.face == .mono ? Theme.mono : Style(rawValue: styles[position]).font
                if unit == 9 {
                    flush()
                    x = stop(after: x)
                    tabs.append((position, x))
                } else if font.isFixedPitch, character.length == 1, unit >= 0x20, unit <= 0x7E {
                    if !other.isEmpty { flush() }
                    cells += 1
                } else {
                    // The sans font, accents, emoji, wide characters: ask the text system how wide
                    // they draw, a run of one font at a time.
                    if cells > 0 || (otherFont != nil && otherFont !== font) { flush() }
                    otherFont = font
                    other += text.substring(with: character)
                }
                last = position
            }
            flush()
            return (x, last, tabs)
        }

        /// Short columns keep their width; the long ones share what is left of `available`, alike.
        /// Each piece of each row gets its own space: what comes before the row, each pipe, each cell.
        func wrap(_ table: TableShape,
                  _ rows: [(line: NSRange, shown: Bool, hasLeadingPipe: Bool, before: CGFloat,
                            cells: [(content: Range<Int>, pipe: Int)], tail: Range<Int>, isClosed: Bool)],
                  origin: CGFloat, anyLeadingPipe: Bool, available: CGFloat) {
            func contents(_ row: (cells: [(content: Range<Int>, pipe: Int)], tail: Range<Int>, isClosed: Bool)) -> [Range<Int>] {
                row.cells.map(\.content) + (row.isClosed ? [] : [row.tail])
            }
            let count = rows.map { contents(($0.cells, $0.tail, $0.isClosed)).count }.max() ?? 0
            guard count > 0 else { return }
            // What each column needs, its markers hidden, so that moving the caret into a row does
            // not move the columns. The --- row needs nothing: its dashes are not read.
            var demands = Array(repeating: Theme.advance * 2, count: count)
            for (index, row) in rows.enumerated() where index != 1 {
                for (column, content) in contents((row.cells, row.tail, row.isClosed)).enumerated() {
                    demands[column] = max(demands[column], walk(content, from: 0, shown: false).end)
                }
            }
            // A pipe is one cell of the mono font, less in a window too narrow for that.
            let pipeWidth = min(Theme.advance, max(available - origin, 1) / CGFloat(count * 3 + 1))
            let lead = anyLeadingPipe ? pipeWidth : 0
            let budget = max(CGFloat(count), available - origin - lead - CGFloat(count) * pipeWidth)
            var widths = Array(repeating: CGFloat(0), count: count)
            var remaining = budget
            var pending = Array(0..<count)
            while !pending.isEmpty {
                let share = remaining / CGFloat(pending.count)
                let short = pending.filter { demands[$0] <= share }
                if short.isEmpty {
                    for column in pending { widths[column] = share }
                    break
                }
                for column in short { widths[column] = demands[column]; remaining -= demands[column] }
                pending.removeAll { short.contains($0) }
            }
            // Where each column's text starts, and where the pipe after it does.
            var starts: [CGFloat] = [], pipes: [CGFloat] = []
            var x = origin + lead
            for width in widths {
                starts.append(x)
                pipes.append(x + width)
                x += width + pipeWidth
            }
            let allClosed = rows.allSatisfy(\.isClosed)
            // As for the other grids: the outer lines at the outer edges of the first and last pipes,
            // the others in the middle of their pipes.
            let right = allClosed ? pipes[count - 1] + pipeWidth : available
            var verticals = (anyLeadingPipe ? [origin] : []) + pipes.dropLast().map { $0 + pipeWidth / 2 }
            if allClosed { verticals.append(right) }
            plan.grids.append(Grid(rows: rows.map(\.line), verticals: verticals, left: origin, right: right))
            for (index, row) in rows.enumerated() {
                var cells: [Cell] = []
                func add(_ range: Range<Int>, _ left: CGFloat, _ width: CGFloat, content: Bool = false) {
                    guard !range.isEmpty else { return }
                    var end = range.lowerBound
                    if content { while end < range.upperBound, [9, 32].contains(text.character(at: end)) { end += 1 } }
                    let inset = content ? min(walk(range.lowerBound..<end, from: 0, shown: row.shown).end, width / 2) : 0
                    cells.append(Cell(range: NSRange(range), left: left, width: max(width, 1), content: content,
                                      wrapInset: inset, leadingLength: end - range.lowerBound))
                }
                let source = table.rows[index]
                let contentStart = row.hasLeadingPipe ? source.start + 1 : source.start
                // What comes before the row, and its leading pipe, end where the first column starts.
                add(row.line.location..<contentStart, origin - row.before, row.before + (row.hasLeadingPipe ? lead : 0))
                for (column, content) in contents((row.cells, row.tail, row.isClosed)).enumerated() {
                    // What comes after the last pipe holds the line ending too: the caret at the end
                    // of the line is drawn after its text.
                    let open = column == row.cells.count
                    add(open ? content.lowerBound..<NSMaxRange(row.line) : content, starts[column], widths[column], content: true)
                    if column < row.cells.count {
                        let pipe = row.cells[column].pipe
                        add(pipe..<pipe + 1, pipes[column], pipeWidth)
                    }
                }
                // Blanks after the last pipe and the line ending still belong to the row.
                let consumed = cells.last.map { NSMaxRange($0.range) } ?? contentStart
                let lastPipe = row.cells.count > 0 ? pipes[min(row.cells.count, count) - 1] : origin
                add(consumed..<NSMaxRange(row.line), lastPipe + pipeWidth, pipeWidth)
                plan.wrappedRows[row.line.location] = WrappedRow(line: row.line, cells: cells, rule: index == 1)
                plan.rows[row.line.location] = Row(line: row.line, indent: 0, tabs: [], wrappedIdentity: "wrapped:\(index)")
                if index == 1 {
                    for position in row.line.location..<NSMaxRange(row.line) { plan.gridCharacters[position] = gridRule }
                } else {
                    for pipe in source.pipes { plan.gridCharacters[pipe] = gridPipe }
                }
            }
        }

        for table in tables {
            guard table.rows.count > 1, NSMaxRange(table.range) <= text.length, NSMaxRange(table.range) <= styles.count else { continue }

            // What each row is made of: what comes before it on its line, and its cells. A cell
            // ends at a pipe. A row may start with a pipe or not: that pipe ends no cell.
            struct Facts {
                var line: NSRange
                var shown: Bool
                var hasLeadingPipe: Bool
                /// Width of what is drawn before the row on its line: an indent, the `>` of a quote.
                var before: CGFloat
                var beforeTabs: [(at: Int, end: CGFloat)]
                /// Each cell that a pipe closes, and that pipe.
                var cells: [(content: Range<Int>, pipe: Int)]
                /// What comes after the last pipe, up to the end of the line.
                var tail: Range<Int>
                /// The last pipe is the last thing on the row, but for blanks.
                var isClosed: Bool
            }
            var rows: [Facts] = []
            for row in table.rows {
                let line = text.lineRange(for: NSRange(location: row.start, length: 0))
                let shown = revealed.map { NSLocationInRange(row.start, $0) } ?? false
                let before = walk(line.location..<row.start, from: 0, shown: true)
                let hasLeadingPipe = row.pipes.first == row.start
                var cells: [(content: Range<Int>, pipe: Int)] = []
                var cellStart = row.start
                for pipe in row.pipes {
                    if pipe > row.start || !hasLeadingPipe { cells.append((cellStart..<pipe, pipe)) }
                    cellStart = pipe + 1
                }
                var contentsEnd = NSMaxRange(line)
                while contentsEnd > cellStart, [10, 13].contains(text.character(at: contentsEnd - 1)) { contentsEnd -= 1 }
                let tail = cellStart..<max(cellStart, contentsEnd)
                let isClosed = tail.allSatisfy { [9, 32].contains(text.character(at: $0)) }
                rows.append(Facts(line: line, shown: shown, hasLeadingPipe: hasLeadingPipe, before: before.end,
                                  beforeTabs: before.tabs, cells: cells, tail: tail, isClosed: isClosed))
            }

            // Every row starts at the same place: the widest of what comes before the rows. A row
            // without a leading pipe starts one pipe further, where the first cell of the others is.
            let origin = rows.map(\.before).max() ?? 0
            let anyLeadingPipe = rows.contains { $0.hasLeadingPipe }
            let firstCell = origin + (anyLeadingPipe ? Theme.advance : 0)

            // Columns, from the left. A cell is walked from where its column starts, because that
            // decides how wide its tabs are.
            let columns = rows.map(\.cells.count).max() ?? 0
            var edges: [CGFloat] = [] // where the pipe that closes each column is drawn
            var cellStart = firstCell
            for column in 0..<columns {
                var widest = cellStart
                for row in rows where column < row.cells.count {
                    widest = max(widest, walk(row.cells[column].content, from: cellStart, shown: row.shown).end)
                }
                if let available, widest + Theme.advance > available { break }
                edges.append(widest)
                cellStart = widest + Theme.advance
            }
            // A grid when every column is lined up, or every column but the last, which then wraps
            // inside itself. The last column is the last one a pipe closes when every row ends with
            // a pipe, and what comes after the last pipe when none does.
            let allClosed = rows.allSatisfy(\.isClosed), noneClosed = !rows.contains(where: \.isClosed)
            let half = Theme.advance / 2
            var open: (start: CGFloat, column: Int?)? // where the last column starts; nil: it is lined up
            var isGrid = false
            if allClosed, columns > 0, edges.count == columns {
                isGrid = true
            } else if allClosed, edges.count == columns - 1, let available, available > cellStart + Theme.advance {
                isGrid = true
                open = (cellStart, columns - 1)
            } else if noneClosed, edges.count == columns, let available, available > cellStart + Theme.advance {
                isGrid = true
                open = (cellStart, nil)
            }
            // A column other than the last does not fit: every cell is laid out in a column of its
            // own, and wraps there.
            if !isGrid, allClosed || noneClosed, let available, columns > 0 {
                wrap(table, rows.map { ($0.line, $0.shown, $0.hasLeadingPipe, $0.before, $0.cells, $0.tail, $0.isClosed) },
                     origin: origin, anyLeadingPipe: anyLeadingPipe, available: available)
                continue
            }
            // Nothing lined up and no grid: the table stays as typed. A table of one column too wide
            // for the window is a grid whose only column wraps.
            guard !edges.isEmpty || isGrid else { continue }
            if isGrid {
                // The lines between columns are in the middle of their pipes. The outer ones are at
                // the outer edge of the first and last pipes: the grid starts at the left edge of
                // the text, as the text and code blocks do.
                let right: CGFloat
                var verticals = (anyLeadingPipe ? [origin] : []) + edges.map { $0 + half }
                if let open, open.column != nil, let available {
                    right = available // the right edge of the text: the last pipe of each row is drawn as that line
                    verticals.append(right)
                } else if open != nil, let available {
                    right = available
                } else {
                    right = edges[edges.count - 1] + Theme.advance
                    verticals[verticals.count - 1] = right
                }
                plan.grids.append(Grid(rows: rows.map(\.line), verticals: verticals, left: origin, right: right))
                for (index, row) in rows.enumerated() {
                    if index == 1 {
                        for position in row.line.location..<NSMaxRange(row.line) { plan.gridCharacters[position] = gridRule }
                        continue
                    }
                    if row.hasLeadingPipe, let first = table.rows[index].pipes.first { plan.gridCharacters[first] = gridPipe }
                    for (column, cell) in row.cells.enumerated() where column < edges.count || open?.column == column {
                        plan.gridCharacters[cell.pipe] = gridPipe
                    }
                }
            }

            for (index, row) in rows.enumerated() {
                let shift = origin - row.before + (anyLeadingPipe && !row.hasLeadingPipe ? Theme.advance : 0)
                var tabs = row.beforeTabs.map { $0.end + shift }
                var start = firstCell
                for (column, cell) in row.cells.enumerated() where column < edges.count {
                    let drawn = walk(cell.content, from: start, shown: row.shown)
                    let missing = edges[column] - drawn.end
                    var ends = drawn.tabs.map(\.end)
                    if let last = drawn.last, text.character(at: last) == 9 {
                        // The cell ends with a tab: that tab runs to the edge of the column.
                        ends[ends.count - 1] = edges[column]
                    } else if missing > 0.01 {
                        // The space goes after the last character drawn in the cell, or after
                        // the pipe before an empty cell.
                        let anchor = drawn.last ?? (cell.content.lowerBound > row.line.location
                            && text.character(at: cell.content.lowerBound - 1) == 124 ? cell.content.lowerBound - 1 : nil)
                        if let anchor {
                            let range = text.rangeOfComposedCharacterSequence(at: anchor)
                            plan.pads[range.location] = Pad(range: range, width: (plan.pads[range.location]?.width ?? 0) + missing)
                        }
                    }
                    tabs += ends
                    start = edges[column] + Theme.advance
                }
                var wrapIndent: CGFloat = 0, rightIndent: CGFloat = 0
                // The last pipe of a row whose last column wraps is drawn as the line at the right
                // edge, not where it is: it takes no room, or a long cell that fills its last line
                // would push it onto a line of its own, empty. Revealed, it is drawn as typed.
                if let open, let column = open.column, index != 1, !row.shown, column < row.cells.count {
                    let pipe = row.cells[column].pipe
                    plan.pads[pipe] = Pad(range: NSRange(location: pipe, length: 1), width: -Theme.advance)
                }
                if let open, index != 1 {
                    // The wrapped lines of the last cell start where its text does, and stop short of
                    // the line at the right edge of the window.
                    let content: Range<Int>? = open.column.map { $0 < row.cells.count ? row.cells[$0].content : nil } ?? row.tail
                    var blanks = content?.lowerBound ?? 0
                    if let content { while blanks < content.upperBound, [9, 32].contains(text.character(at: blanks)) { blanks += 1 } }
                    wrapIndent = content.map { walk($0.lowerBound..<blanks, from: open.start, shown: row.shown).end } ?? open.start
                    if open.column != nil { rightIndent = Theme.advance }
                }
                // The rows of a grid are taller than a line of text; its --- row is a thin line.
                let padding = isGrid && index != 1 ? Theme.tableRowPadding : 0
                if shift > 0.01 || !tabs.isEmpty || wrapIndent > 0 || padding > 0 {
                    plan.rows[row.line.location] = Row(line: row.line, indent: shift, tabs: tabs,
                                                       wrapIndent: wrapIndent, rightIndent: rightIndent, padding: padding)
                }
            }
        }
        return plan
    }

    private static func measure(_ string: String, in font: NSFont) -> CGFloat {
        let key = font.fontName + "\u{0}\(font.pointSize)\u{0}" + string
        if let known = measured[key] { return known }
        if measured.count > 4000 { measured.removeAll() }
        let width = NSAttributedString(string: string, attributes: [.font: font]).size().width
        measured[key] = width
        return width
    }
}
