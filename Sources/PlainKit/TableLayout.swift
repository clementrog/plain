#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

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
/// row, that row is measured as it is drawn: with its pipes, and the markers the caret shows.
///
/// Three things are drawn differently, all of them attributes:
/// - extra space after a cell (`.kern` on its last drawn character);
/// - where a row starts, when rows are not indented alike or one has no leading pipe;
/// - where each tab of a row ends: a tab is as wide as the place it starts from makes it, so
///   every tab of a table row gets its own stop, at the place this layout worked out.
///
/// A uniform table is drawn as a grid: lines in place of its pipes and between its rows, its
/// `---` row a thin line. When every column fits, each keeps its natural width. When a table is
/// too wide for the window, weighted water-filling decides the widths: short columns keep their
/// width, long columns share the rest by how much text they hold, above a single-word floor. When
/// only the last column wraps (or there is one column), it wraps inside itself; otherwise
/// `TableTypesetter` lays each cell out in its own column, so a row is as tall as its tallest cell.
/// A table whose rows do not all end alike keeps its pipes, dimmed.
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

    /// The column widths a table was drawn with. Kept from the time the selection is in the table,
    /// they are the least each column is drawn with: typing in a cell moves no column line, and a
    /// column that must grow grows by a few characters at once (`slack`). See `TextContent`.
    package struct Hold: Equatable {
        /// Its columns, the open one after the last pipe included.
        var columns: Int
        /// Each lined-up column, from where its text starts to where the pipe after it is drawn.
        var widths: [CGFloat]
        /// Laid out by `wrap`, each cell in its own column.
        var wrapped: Bool
    }

    /// How much a held column grows by, past what its text needs.
    static var slack: CGFloat { Theme.advance * 3 }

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
        /// The widths each table is drawn with, by where it starts.
        var drawn: [Int: Hold] = [:]
        var isEmpty: Bool { pads.isEmpty && rows.isEmpty && grids.isEmpty }
    }

    /// Which hidden markers a stretch of text is measured with.
    enum Shown {
        /// None: they take no room.
        case none
        /// Every one, but a note's: it stays its mark.
        case all
        /// Those the revealed line draws: see `Typesetting.shows`. A folded address takes the room of its `…`.
        case drawn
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
    ///
    /// The revealed line is measured as it is drawn: with `inlineMarkers`, the markers of the
    /// inline elements it shows, and `folded`, the addresses drawn as `…` (nil: every marker shows).
    /// `holds` gives the widths of the tables the selection is in or was in, by where each starts:
    /// see `Hold`. A column of one that must grow grows by `slack` more than its text needs.
    static func plan(for tables: [TableShape], text: NSString, styles: [UInt64], revealed: NSRange?,
                     inlineMarkers: [NSRange]? = nil, folded: [NSRange] = [], holds: [Int: Hold] = [:], slack: CGFloat = slack,
                     available: CGFloat?) -> Plan {
        var plan = Plan()
        let marker = Style.marker.rawValue
#if os(macOS)
        let inMono = Style([.mono, .code, .codeBlock]).rawValue
#endif
        let foldStarts = Set(folded.map(\.location))

        /// Walks what is drawn of a stretch of text, from a place on the line.
        /// Answers where it ends, the last character drawn, and where each tab ends.
        func walk(_ range: Range<Int>, from start: CGFloat, shown: Bool) -> (end: CGFloat, last: Int?, tabs: [(at: Int, end: CGFloat)]) {
            walk(range, from: start, shown ? .all : .none)
        }
        func walk(_ range: Range<Int>, from start: CGFloat, _ shown: Shown) -> (end: CGFloat, last: Int?, tabs: [(at: Int, end: CGFloat)]) {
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
                let hidden: Bool
                switch shown {
                case .all: hidden = styles[position] & Style.foldedNote.rawValue != 0
                case .none: hidden = styles[position] & marker != 0
                case .drawn: hidden = styles[position] & marker != 0
                    && !Typesetting.shows(position, Style(rawValue: styles[position]), revealed, inlineMarkers)
                }
                guard !hidden else {
                    if shown == .drawn, foldStarts.contains(position) {
                        // A folded address: its first character takes the room of the `…`.
                        flush()
                        x += Typesetting.ellipsisWidth(Style(rawValue: styles[position]).font)
                    } else if styles[position] & Style.noteStart.rawValue != 0 {
                        // A note's mark has the room of its first character.
                        flush()
#if os(macOS)
                        x += Notes.markRoom
#endif
                    }
                    continue
                }
                let unit = text.character(at: position)
                // The font the character is drawn in: bold and italic are wider in any but the mono font.
                // In that one every weight and slant is one cell wide.
#if os(macOS)
                let font = Theme.isMono ? Theme.mono : Style(rawValue: styles[position]).font
                let takesCell = Theme.isMono || styles[position] & inMono != 0
#else
                let font = Theme.isMono ? Theme.mono : Style(rawValue: styles[position]).font
                let takesCell = Theme.isMono || font.isFixedPitch
#endif
                if unit == 9 {
                    flush()
                    x = stop(after: x)
                    tabs.append((position, x))
                } else if takesCell, character.length == 1, unit >= 0x20, unit <= 0x7E {
                    if !other.isEmpty { flush() }
                    cells += 1
                } else {
                    // Any other font, accents, emoji, wide characters: ask the text system how wide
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

        /// Widest single visible word in a cell, plus the cell's leading and trailing blanks.
        /// Markers are hidden so hidden URLs or emphasis marks do not widen the floor.
        func widestWord(in range: Range<Int>) -> CGFloat {
            var start = range.lowerBound, end = range.upperBound
            while start < end, [9, 32].contains(text.character(at: start)) { start += 1 }
            while end > start, [9, 32].contains(text.character(at: end - 1)) { end -= 1 }
            guard start < end else { return 0 }
            let padding = walk(range.lowerBound..<start, from: 0, shown: false).end
                + walk(end..<range.upperBound, from: 0, shown: false).end
            var widest: CGFloat = 0
            var wordStart: Int?
            var position = start
            while position < end {
                let hidden = styles[position] & marker != 0
                if !hidden, [9, 32].contains(text.character(at: position)) {
                    if let from = wordStart {
                        widest = max(widest, walk(from..<position, from: 0, shown: false).end)
                        wordStart = nil
                    }
                } else if !hidden || styles[position] & Style.noteStart.rawValue != 0 {
                    if wordStart == nil { wordStart = position }
                }
                position += 1
            }
            if let from = wordStart {
                widest = max(widest, walk(from..<end, from: 0, shown: false).end)
            }
            return widest > 0 ? padding + widest : 0
        }

        // What each row is made of: what comes before it on its line, and its cells. A cell
        // ends at a pipe. A row may start with a pipe or not: that pipe ends no cell.
        struct Facts {
            var line: NSRange
            var shown: Bool
            /// What of its markers it is measured with: as drawn, on the revealed line.
            var measure: Shown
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
            var contents: [Range<Int>] { cells.map(\.content) + (isClosed ? [] : [tail]) }
        }

        /// A pipe is one cell of the mono font, less in a window too narrow for that.
        func pipeRoom(_ count: Int, origin: CGFloat, available: CGFloat) -> CGFloat {
            min(Theme.advance, max(available - origin, 1) / CGFloat(count * 3 + 1))
        }

        /// Weighted water-filling for a uniform table whose natural widths exceed `available`.
        /// Short columns keep their natural width; long columns share the rest by quantized
        /// `sqrt(mean)` cells so typing does not move borders on each keystroke, above a
        /// single-word floor capped so one long token cannot starve its neighbours.
        func allocate(_ rows: [Facts], origin: CGFloat, anyLeadingPipe: Bool, available: CGFloat)
            -> (widths: [CGFloat], demands: [CGFloat], pipeWidth: CGFloat, lead: CGFloat)? {
            let count = rows.map(\.contents.count).max() ?? 0
            guard count > 0 else { return nil }
            // What each column needs, its markers hidden, so that moving the caret into a row does
            // not move the columns. The --- row needs nothing: its dashes are not read.
            var demands = Array(repeating: Theme.advance * 2, count: count)
            var totals = Array(repeating: CGFloat(0), count: count)
            var minWidths = Array(repeating: CGFloat(0), count: count)
            var nonRuleRows = 0
            for (index, row) in rows.enumerated() where index != 1 {
                nonRuleRows += 1
                for (column, content) in row.contents.enumerated() {
#if canImport(UIKit)
                    let width = walk(content, from: 0, shown: false).end + 20
#else
                    let width = walk(content, from: 0, shown: false).end
#endif
                    demands[column] = max(demands[column], width)
                    totals[column] += width
#if canImport(UIKit)
                    minWidths[column] = max(minWidths[column], widestWord(in: content) + 20)
#else
                    minWidths[column] = max(minWidths[column], widestWord(in: content))
#endif
                }
            }
            let allClosed = rows.allSatisfy(\.isClosed)
#if canImport(UIKit)
            let pipeWidth:CGFloat = 0
#else
            let pipeWidth = pipeRoom(count, origin: origin, available: available)
#endif
            let lead = anyLeadingPipe ? pipeWidth : 0
            let pipeCount = allClosed ? count : count - 1
            let budget = max(CGFloat(count), available - origin - lead - CGFloat(pipeCount) * pipeWidth)
            let floorCap = budget / CGFloat(count)
            for column in 0..<count {
                minWidths[column] = min(minWidths[column], demands[column], floorCap)
            }
            let floorSum = minWidths.reduce(0, +)
            if floorSum > budget, floorSum > 0 {
                let scale = budget / floorSum
                for column in 0..<count { minWidths[column] *= scale }
            }
            let meanDivisor = CGFloat(max(nonRuleRows, 1)) * max(Theme.advance, 1)
            let weights = totals.map { max(CGFloat(1), sqrt($0 / meanDivisor).rounded()) }

            if demands.reduce(0, +) <= budget {
                return (demands, demands, pipeWidth, lead)
            }
            if minWidths.reduce(0, +) >= budget {
                return (minWidths, demands, pipeWidth, lead)
            }

            // Solve sum_c clamp(lambda * weight[c], minWidths[c], demands[c]) == budget exactly.
            // Piecewise linear in lambda, with a knot where each column leaves its floor or hits
            // its demand.
            var events: [(at: CGFloat, delta: CGFloat)] = []
            events.reserveCapacity(count * 2)
            for column in 0..<count {
                let weight = weights[column]
                events.append((minWidths[column] / weight, weight))
                events.append((demands[column] / weight, -weight))
            }
            events.sort { $0.at < $1.at }

            var used = minWidths.reduce(0, +)
            var slope: CGFloat = 0
            var current: CGFloat = 0
            var lambda = events.last?.at ?? 0
            var index = 0
            while index < events.count {
                let next = events[index].at
                if slope > 0, next > current {
                    let gain = slope * (next - current)
                    if used + gain >= budget {
                        lambda = current + (budget - used) / slope
                        break
                    }
                    used += gain
                }
                current = next
                while index < events.count, events[index].at == current {
                    slope += events[index].delta
                    index += 1
                }
            }
            let widths = (0..<count).map { column in
                min(demands[column], max(minWidths[column], lambda * weights[column]))
            }
            return (widths, demands, pipeWidth, lead)
        }

        /// Lays out each piece of each row in its allocated column width: what comes before the
        /// row, each pipe, each cell.
        func wrap(_ table: TableShape, _ rows: [Facts], widths: [CGFloat], pipeWidth: CGFloat, lead: CGFloat,
                  origin: CGFloat, anyLeadingPipe: Bool, available: CGFloat) {
            let count = widths.count
            guard count > 0 else { return }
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
                    let inset = content ? min(walk(range.lowerBound..<end, from: 0, row.measure).end, width / 2) : 0
#if canImport(UIKit)
                    let cellLeft=content ? left+10-inset : left
                    let cellWidth=content ? width-20+inset : width
                    cells.append(Cell(range:NSRange(range),left:cellLeft,width:max(cellWidth,1),content:content,wrapInset:inset,leadingLength:end-range.lowerBound))
#else
                    cells.append(Cell(range: NSRange(range), left: left, width: max(width, 1), content: content,
                                      wrapInset: inset, leadingLength: end - range.lowerBound))
#endif
                }
                let source = table.rows[index]
                let contentStart = row.hasLeadingPipe ? source.start + 1 : source.start
                // What comes before the row, and its leading pipe, end where the first column starts.
                add(row.line.location..<contentStart, origin - row.before, row.before + (row.hasLeadingPipe ? lead : 0))
                for (column, content) in row.contents.enumerated() {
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
                let measure: Shown = !shown ? .none : inlineMarkers == nil && folded.isEmpty ? .all : .drawn
                rows.append(Facts(line: line, shown: shown, measure: measure, hasLeadingPipe: hasLeadingPipe, before: before.end,
                                  beforeTabs: before.tabs, cells: cells, tail: tail, isClosed: isClosed))
            }

#if canImport(UIKit)
            // Every phone grid uses the same padded cell layout, including tables that fit naturally.
            if let available,rows.allSatisfy({ $0.isClosed == rows.first?.isClosed && $0.contents.count == rows.first?.contents.count }),
               let allocated=allocate(rows,origin:rows.map(\.before).max() ?? 0,anyLeadingPipe:rows.contains { $0.hasLeadingPipe },available:available) {
                wrap(table,rows,widths:allocated.widths,pipeWidth:allocated.pipeWidth,lead:allocated.lead,
                     origin:rows.map(\.before).max() ?? 0,anyLeadingPipe:rows.contains { $0.hasLeadingPipe },available:available)
                continue
            }
#endif
            // Every row starts at the same place: the widest of what comes before the rows. A row
            // without a leading pipe starts one pipe further, where the first cell of the others is.
            let origin = rows.map(\.before).max() ?? 0
            let anyLeadingPipe = rows.contains { $0.hasLeadingPipe }
            let firstCell = origin + (anyLeadingPipe ? Theme.advance : 0)
            let allClosed = rows.allSatisfy(\.isClosed), noneClosed = !rows.contains(where: \.isClosed)
            let count = rows.map(\.contents.count).max() ?? 0
            let held = holds[table.range.location].flatMap { $0.columns == count ? $0 : nil }

            // Held after being laid out cell by cell: the same widths again, whatever the text now
            // holds. A cell that grew wraps inside its column.
            if let held, held.wrapped, allClosed || noneClosed, let available {
                let pipeWidth = pipeRoom(count, origin: origin, available: available)
                wrap(table, rows, widths: held.widths, pipeWidth: pipeWidth, lead: anyLeadingPipe ? pipeWidth : 0,
                     origin: origin, anyLeadingPipe: anyLeadingPipe, available: available)
                plan.drawn[table.range.location] = held
                continue
            }

            // Columns, from the left. A cell is walked from where its column starts, because that
            // decides how wide its tabs are. A held column is never narrower than it was drawn, and
            // one that must grow grows by `grow` more than its text needs.
            let columns = rows.map(\.cells.count).max() ?? 0
            let keep = held?.widths
            func lineUp(_ grow: CGFloat) -> (edges: [CGFloat], widths: [CGFloat], next: CGFloat, grew: Bool) {
                var edges: [CGFloat] = [], widths: [CGFloat] = [] // where the pipe that closes each column is drawn
                var cellStart = firstCell, grew = false
                for column in 0..<columns {
                    var widest = cellStart
                    for row in rows where column < row.cells.count {
                        widest = max(widest, walk(row.cells[column].content, from: cellStart, row.measure).end)
                    }
                    if let keep, column < keep.count {
                        if widest <= cellStart + keep[column] + 0.01 {
                            widest = cellStart + keep[column]
                        } else {
                            widest += grow
                            grew = true
                        }
                    }
                    if let available, widest + Theme.advance > available { break }
                    edges.append(widest)
                    widths.append(widest - cellStart)
                    cellStart = widest + Theme.advance
                }
                return (edges, widths, cellStart, grew)
            }
            var lined = lineUp(keep == nil ? 0 : slack)
            // The few characters more would push a column out of the window: a held grid is laid out
            // cell by cell below; any other table grows by only what its text needs.
            let wrapsHeld = keep?.count == columns && allClosed && columns > 0 && available != nil
            if let keep, lined.grew, lined.edges.count < min(columns, keep.count), !wrapsHeld { lined = lineUp(0) }
            let edges = lined.edges
            let cellStart = lined.next

            // A held grid that no longer fits: its columns keep their widths, those that grew take
            // a few characters more than they need, or what is left of the window, and their cells
            // wrap inside them. They move at most once, and then no more while held.
            if let keep, let available, wrapsHeld, edges.count < columns {
                let pipeWidth = pipeRoom(count, origin: origin, available: available), lead = anyLeadingPipe ? pipeWidth : 0
                var widths = keep
                var room = available - origin - lead - CGFloat(columns) * pipeWidth - keep.reduce(0, +)
                if room >= 0 {
                    for column in 0..<columns where room > 0 {
                        let needs = rows.filter { column < $0.cells.count }
                            .map { walk($0.cells[column].content, from: 0, $0.measure).end }.max() ?? 0
                        guard needs > widths[column] + 0.01 else { continue }
                        let grow = min(needs + slack - widths[column], room)
                        widths[column] += grow
                        room -= grow
                    }
                    wrap(table, rows, widths: widths, pipeWidth: pipeWidth, lead: lead,
                         origin: origin, anyLeadingPipe: anyLeadingPipe, available: available)
                    plan.drawn[table.range.location] = Hold(columns: count, widths: widths, wrapped: true)
                    continue
                }
            }
            // A grid when every column fits, or for a uniform table too wide for the window.
            // When the table exceeds `available`, the allocator decides column widths so earlier
            // columns cannot starve the last one. The lightweight `open` path stays when there is
            // one column, or when every column before the last keeps its demand under allocation.
            let half = Theme.advance / 2
            var open: (start: CGFloat, column: Int?)? // where the last column starts; nil: it is lined up
            var isGrid = false
            if allClosed, columns > 0, edges.count == columns {
                isGrid = true
            } else if allClosed || noneClosed, let available {
                let noneClosedFits = noneClosed && edges.count == columns && available > cellStart + Theme.advance
                    && rows.enumerated().allSatisfy { $0.offset == 1 || walk($0.element.tail, from: cellStart, $0.element.measure).end <= available }
                if noneClosedFits {
                    isGrid = true
                    open = (cellStart, nil)
                } else if allClosed, columns == 1, available > cellStart + Theme.advance {
                    isGrid = true
                    open = (cellStart, 0)
                } else if noneClosed, columns == 0, available > cellStart + Theme.advance {
                    isGrid = true
                    open = (cellStart, nil)
                } else if let allocated = allocate(rows, origin: origin, anyLeadingPipe: anyLeadingPipe, available: available) {
                    let count = allocated.widths.count
                    let keepsEarlier = count <= 1 || (0..<(count - 1)).allSatisfy { allocated.widths[$0] >= allocated.demands[$0] - 0.01 }
                    if keepsEarlier, allClosed, edges.count == columns - 1, available > cellStart + Theme.advance {
                        isGrid = true
                        open = (cellStart, columns - 1)
                    } else if keepsEarlier, noneClosed, edges.count == columns, available > cellStart + Theme.advance {
                        isGrid = true
                        open = (cellStart, nil)
                    } else {
                        wrap(table, rows, widths: allocated.widths, pipeWidth: allocated.pipeWidth, lead: allocated.lead,
                             origin: origin, anyLeadingPipe: anyLeadingPipe, available: available)
                        plan.drawn[table.range.location] = Hold(columns: count, widths: allocated.widths, wrapped: true)
                        continue
                    }
                }
            }
            // Nothing lined up and no grid: the table stays as typed. A table of one column too wide
            // for the window is a grid whose only column wraps.
            guard !edges.isEmpty || isGrid else { continue }
            plan.drawn[table.range.location] = Hold(columns: count, widths: lined.widths, wrapped: false)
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
                    let drawn = walk(cell.content, from: start, row.measure)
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
                    // Nor does the space before it, which may be the one that crosses the edge.
                    if pipe > row.cells[column].content.lowerBound, text.character(at: pipe - 1) == 32 {
                        let space = measure(" ", in: Style(rawValue: styles[pipe - 1]).font)
                        plan.pads[pipe - 1] = Pad(range: NSRange(location: pipe - 1, length: 1), width: -space)
                    }
                }
                if let open, index != 1 {
                    // The wrapped lines of the last cell start where its text does, and stop short of
                    // the line at the right edge of the window.
                    let content: Range<Int>? = open.column.map { $0 < row.cells.count ? row.cells[$0].content : nil } ?? row.tail
                    var blanks = content?.lowerBound ?? 0
                    if let content { while blanks < content.upperBound, [9, 32].contains(text.character(at: blanks)) { blanks += 1 } }
                    wrapIndent = content.map { walk($0.lowerBound..<blanks, from: open.start, row.measure).end } ?? open.start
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
