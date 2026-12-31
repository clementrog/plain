import Foundation
import Markdown

/// What the parser says about a text: one `Style` per UTF-16 unit, and where the links are.
package struct StyleMap {
    package var styles: [UInt64]
    /// Sorted by position. `range` is what can be ⌘-clicked.
    package var links: [(range: NSRange, destination: String)]
    /// Sorted by position.
    package var tables: [TableShape] = []
    /// Sorted by position.
    package var codeBlocks: [CodeShape] = []
    /// Where the text after the front matter starts: 0 when there is none.
    package var body = 0
    /// Every heading, in order. Empty in YAML.
    package var headings: [HeadingShape] = []
    /// Every note, `<!-- note: … -->`, in order. Empty in YAML.
    package var notes: [NoteShape] = []
    /// Every inline element with hidden markers, sorted by where it starts.
    package var inlines: [InlineShape] = []
    /// Every Excalidraw drawing, sorted by position. Empty in YAML.
    package var diagrams: [DiagramShape] = []
}

/// A local picture or drawing alone on its line in a paragraph of the text itself.
package struct DiagramShape: Equatable {
    /// The image as typed, from its `!` to its `)`.
    package var range: NSRange
    /// Where the file is, as written.
    package var destination: String
    package var caption: String?
    /// Where the path and the words of the title are in the source, counted from the start of
    /// `range`, so they go with it when it moves. Nil for a reference, `![alt][ref]`: they are in
    /// its definition.
    package var path: NSRange?
    package var title: NSRange?
}

/// An inline element whose markers are hidden: bold, italic, struck, code, a link, an image, a note.
package struct InlineShape: Equatable {
    /// From its first marker to its last, both included.
    package var range: NSRange
    /// Its own markers: `**` and `**`, or `[` and `](address)`. Not those of an element inside it.
    package var markers: [NSRange]
    /// A link's or an image's address and title, between its `(` and `)`: on the revealed line it is
    /// folded to `…` unless the caret is inside the parentheses. Nil for any other element.
    package var fold: NSRange?
}

/// A note: an HTML comment that starts with `note:`, on one line, where the parser reads HTML.
/// Not in code, front matter or YAML: there it is text.
package struct NoteShape: Equatable {
    /// The whole comment, from `<!--` to `-->`.
    package var range: NSRange
    /// What follows `note:`, without the blanks around it. In a table cell, a `\|` is read as `|`.
    package var text: String
    /// A note alone on its line right above a fenced code block or a table is on that block: from
    /// the start of the block's first line to the end of its last. Nil for any other note.
    package var block: NSRange?
    /// The lines of code it names, `line 2:` or `lines 2-3:`, counted from the first line after the
    /// opening fence. Nil when it names none, or is not on a code block.
    package var lines: ClosedRange<Int>?
    /// The source lines it marks, from the start of the first to the end of the last one's text:
    /// the lines it names, or the whole block when it names none or lines past the block's end.
    package var marked: NSRange?
    /// The block is a table.
    package var onTable = false
    /// In a cell of a table.
    package var inCell = false
    /// The words it is about, when its text names them, `"these words": …`, and they are there.
    package var words: NSRange?
    /// The start of its text that names lines or words, up to the colon.
    fileprivate(set) var names: String?

    package init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }

    /// On a whole block: its underline shows only while its mark is pointed at or its card is open.
    package var isOnWholeBlock: Bool { block != nil && marked == block }

    /// What its card says: the text after `lines 2-3:` or `"these words":` when it names some.
    package var said: String {
        if let names { return text.dropFirst(names.count).trimmingCharacters(in: .whitespaces) }
        return lines == nil ? text : (Self.named(text)?.rest ?? text)
    }

    /// The lines a note's text starts with, `line 2:` or `lines 2-3:`, and the text after them.
    static func named(_ text: String) -> (lines: ClosedRange<Int>, rest: String)? {
        guard let match = text.range(of: #"^lines?[ \t]+[0-9]{1,6}([ \t]*[-–][ \t]*[0-9]{1,6})?[ \t]*:"#,
                                     options: [.regularExpression, .caseInsensitive]) else { return nil }
        let numbers = text[match].split { !$0.isNumber }.compactMap { Int($0) }
        guard let first = numbers.first, first >= 1 else { return nil }
        let last = numbers.count > 1 ? numbers[1] : first
        guard last >= first else { return nil }
        return (first...last, text[match.upperBound...].trimmingCharacters(in: .whitespaces))
    }
}

/// A heading as the outline lists it: its level, where its line starts, and its text as drawn,
/// without its markers.
package struct HeadingShape: Equatable {
    package var level: Int
    package var lineStart: Int
    package var title: String

    package init(level: Int, lineStart: Int, title: String) {
        self.level = level
        self.lineStart = lineStart
        self.title = title
    }
}

/// A code block: the lines it covers, and its code as the parser reads it, without its fences and
/// without the indent or `>` of a list item or quote around it. Its copy button copies that code.
package struct CodeShape: Equatable {
    /// From the start of its first line, a fence or not, to the end of its last, line ending included.
    package var range: NSRange
    package var code: String
    /// Opened by a fence line, its first; and closed by one, its last.
    var fenced = false
    var closed = false

    /// What the copy button puts on the pasteboard: the code without its last line ending.
    package var copied: String {
        var text = code
        if text.last?.isNewline == true { text.removeLast() }
        return text
    }

    /// A block with nothing but blanks in it has no button.
    package var hasCode: Bool { !code.allSatisfy(\.isWhitespace) }
}

/// Where the rows and the pipes of a table are. Enough to line its columns up.
package struct TableShape {
    package struct Row {
        /// Where the row starts on its line, after any indent or quote marker.
        package var start: Int
        /// The pipes that separate cells, in order.
        package var pipes: [Int]
    }

    package var rows: [Row]
    /// From the start of the first row to the end of the last.
    var range: NSRange
}

/// Markdown text in, styles out. Pure: touches no view and no storage, safe on any thread.
///
/// The parser's positions are not trusted blindly. A marker is hidden only when the characters
/// at that position are the marker it should be; otherwise the text stays as typed.
package enum Styler {
    package static func style(_ text: String) -> StyleMap {
        let source = Source(text)
        var walker = Walker(source: source)
        let body = walker.frontMatter()
        if body.start < source.units.count {
            // The text after the front matter, cut from the string itself: decoding it again from
            // UTF-16 units costs more than parsing it.
            let markdown = body.start == 0 ? text : String(text[String.Index(utf16Offset: body.start, in: text)...])
            walker.lineOffset = body.line
            _ = walker.visit(Markdown.Document(parsing: markdown, options: [.disableSmartOpts]))
            // Math and the definitions of footnotes stay as typed. The parser knows neither: it
            // reads Markdown in them, and pairs a `*` inside with one outside. So a text that
            // holds any is read a second time with those characters blanked out, and that
            // reading is the one that is kept.
            let asTyped = walker.asTypedRanges()
            if !asTyped.isEmpty {
                let blanked = walker.blanked(asTyped, from: body.start)
                walker = Walker(source: source)
                _ = walker.frontMatter()
                walker.lineOffset = body.line
                walker.asTyped = asTyped
                _ = walker.visit(Markdown.Document(parsing: blanked, options: [.disableSmartOpts]))
                walker.keepAsTyped()
            }
        }
        walker.bareURLs()
        walker.findCellNotes()
        walker.findBlockNotes()
        walker.findNotedWords()
        walker.keepLoneMarkersVisible()
        let rawBit = Style.raw.rawValue
        for index in walker.styles.indices where walker.styles[index] & rawBit != 0 {
            walker.styles[index] &= ~rawBit
        }
        walker.wrapIndents()
        walker.links.sort { $0.range.location < $1.range.location }
        return StyleMap(styles: walker.styles, links: walker.links, tables: walker.tables, codeBlocks: walker.codeBlocks,
                        body: body.start, headings: walker.outline(), notes: walker.notes,
                        inlines: walker.inlines.sorted { $0.range.location < $1.range.location },
                        diagrams: walker.diagrams)
    }

    /// A YAML file: as typed, in the mono font, nothing in it read as Markdown. Its indent is its
    /// structure, so it stays mono in System Sans too, and a line that wraps goes on under its text:
    /// after its indent and the `- ` of a list item. With no table, no link and no code block found,
    /// the commands on those do nothing, and `/table` is text, as in code.
    static func asTyped(_ text: String) -> StyleMap {
        let source = Source(text)
        var styles = [UInt64](repeating: Style.mono.rawValue, count: source.units.count)
        for line in 0..<source.lineCount {
            let start = source.lineStarts[line], end = source.lineEnds[line]
            var index = start
            var columns = 0
            while index < end {
                let unit = source.units[index]
                if unit == Unit.space || unit == Unit.tab {
                    // A tab runs to the next stop, every four character cells.
                    columns += unit == Unit.tab ? 4 - columns % 4 : 1
                } else if unit == Unit.dash, index + 1 < end, source.units[index + 1] == Unit.space {
                    columns += 1
                } else {
                    break
                }
                index += 1
            }
            // Nothing but blanks and dashes on the line, or an indent too deep to be useful: left alone.
            guard columns > 0, columns <= Style.maxIndent, index < end else { continue }
            let bits = UInt64(columns) << Style.indentShift
            for position in start..<source.lineLimit(line) { styles[position] |= bits }
        }
        return StyleMap(styles: styles, links: [])
    }

    package static func style(_ text: String, yaml: Bool) -> StyleMap { yaml ? asTyped(text) : style(text) }
}

// MARK: - The source, by line

private enum Unit {
    static let tab: UInt16 = 9, newline: UInt16 = 10, carriageReturn: UInt16 = 13, space: UInt16 = 32
    static let bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35, dollar: UInt16 = 36, apostrophe: UInt16 = 39
    static let openParen: UInt16 = 40, closeParen: UInt16 = 41, star: UInt16 = 42, dash: UInt16 = 45
    static let dot: UInt16 = 46, slash: UInt16 = 47, colon: UInt16 = 58, less: UInt16 = 60
    static let equals: UInt16 = 61, greater: UInt16 = 62, openBracket: UInt16 = 91, backslash: UInt16 = 92
    static let closeBracket: UInt16 = 93, caret: UInt16 = 94, underscore: UInt16 = 95, backtick: UInt16 = 96
    static let pipe: UInt16 = 124, tilde: UInt16 = 126
}

private struct Source {
    let units: [UInt16]
    /// Lines as the parser counts them: ended by \n, \r\n or \r.
    private(set) var lineStarts: [Int] = []
    /// Where the text of each line stops, before its line ending.
    private(set) var lineEnds: [Int] = []
    private(set) var lineIsASCII: [Bool] = []

    init(_ text: String) {
        units = Array(text.utf16)
        var start = 0
        var ascii = true
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == Unit.newline || unit == Unit.carriageReturn {
                lineStarts.append(start)
                lineEnds.append(index)
                lineIsASCII.append(ascii)
                if unit == Unit.carriageReturn, index + 1 < units.count, units[index + 1] == Unit.newline { index += 1 }
                start = index + 1
                ascii = true
            } else if unit >= 0x80 {
                ascii = false
            }
            index += 1
        }
        lineStarts.append(start)
        lineEnds.append(units.count)
        lineIsASCII.append(ascii)
    }

    var lineCount: Int { lineStarts.count }

    func at(_ index: Int) -> UInt16? { index >= 0 && index < units.count ? units[index] : nil }

    /// Index of the line that holds this offset. A line ending belongs to the line it ends.
    func line(of offset: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Where the line stops, line ending included.
    func lineLimit(_ line: Int) -> Int { line + 1 < lineStarts.count ? lineStarts[line + 1] : units.count }

    /// A place in a line: so many UTF-8 bytes from its start, which is this UTF-16 offset in the text.
    struct Place {
        var line: Int
        var bytes: Int
        var index: Int
    }

    /// The parser gives a 1-based line and a 1-based column counted in UTF-8 bytes.
    /// The text view counts UTF-16 units: `é` is 2 bytes and 1 unit, `👍` is 4 bytes and 2 units.
    /// Counting restarts from `known` when that is a place earlier on the same line, so a long
    /// line with accents is walked once, not once per node.
    func place(line: Int, column: Int, after known: Place?) -> Place? {
        guard line >= 1, column >= 1 else { return nil }
        guard line <= lineCount else { return Place(line: line, bytes: 0, index: units.count) }
        let start = lineStarts[line - 1], end = lineEnds[line - 1]
        let wanted = column - 1
        if lineIsASCII[line - 1] { return Place(line: line, bytes: wanted, index: min(start + wanted, end)) }
        var bytes = 0, index = start
        if let known, known.line == line, known.bytes <= wanted {
            bytes = known.bytes
            index = known.index
        }
        while index < end && bytes < wanted {
            let unit = units[index]
            if unit < 0x80 {
                bytes += 1
                index += 1
            } else if unit < 0x800 {
                bytes += 2
                index += 1
            } else if unit >= 0xD800 && unit <= 0xDBFF {
                bytes += 4
                index += 2
            } else {
                bytes += 3
                index += 1
            }
        }
        return Place(line: line, bytes: bytes, index: min(index, end))
    }
}

// MARK: - The walk

private struct Walker: MarkupVisitor {
    typealias Result = Range<Int>?

    let source: Source
    var styles: [UInt64]
    var links: [(range: NSRange, destination: String)] = []
    var tables: [TableShape] = []
    var codeBlocks: [CodeShape] = []
    var notes: [NoteShape] = []
    var inlines: [InlineShape] = []
    var diagrams: [DiagramShape] = []
    /// Lines taken by the front matter, which the parser never sees.
    var lineOffset = 0
    private var quoteDepth = 0
    /// Lines of list items and quotes: when one wraps, the rest starts under its text.
    private var wraps: [Bool]
    /// Where the parser says a list item starts, at its marker, and how deep in lists it is, from 0.
    private var itemStarts: [Int: Int] = [:]
    /// The first paragraph of a list item, by where the item starts: the text of a task, which
    /// may go on over several lines.
    private var itemText: [Int: Range<Int>] = [:]
    private var listDepth = 0
    /// The text of each heading, which is bold as a whole.
    private var headings: [Range<Int>] = []
    /// Each heading for the outline: its level, the start of its first line, its text.
    private var outlined: [(level: Int, line: Int, text: Range<Int>)] = []
    /// What the parser took for a paragraph, a heading or a cell of a table: the pieces of text
    /// in which math and a footnote definition are looked for.
    private var pieces: [Range<Int>] = []
    /// Math and footnote definitions, sorted. Set for the second reading only.
    var asTyped: [Range<Int>] = []

    init(source: Source) {
        self.source = source
        styles = [UInt64](repeating: 0, count: source.units.count)
        wraps = [Bool](repeating: false, count: source.lineCount)
    }

    private func at(_ index: Int) -> UInt16? { source.at(index) }

    private mutating func paint(_ style: Style, _ range: Range<Int>) {
        let low = max(range.lowerBound, 0), high = min(range.upperBound, styles.count)
        guard low < high else { return }
        if style.contains(.marker) {
            // A line ending is never hidden.
            for index in low..<high where source.units[index] != Unit.newline && source.units[index] != Unit.carriageReturn {
                styles[index] |= style.rawValue
            }
        } else {
            for index in low..<high { styles[index] |= style.rawValue }
        }
    }

    /// The markers of an inline element: hidden, and shown on the caret's line only when the
    /// caret is in or next to the element.
    private mutating func inline(_ range: Range<Int>, markers: [Range<Int>], fold: Range<Int>? = nil) {
        for marker in markers { paint([.marker, .inline], marker) }
        inlines.append(InlineShape(range: NSRange(range), markers: markers.map { NSRange($0) }, fold: fold.map { NSRange($0) }))
    }

    /// Where the last node started. Nodes come in the order of the text, so the next one starts further on.
    private var lastStart: Source.Place?

    /// The columns of the `\|` in the table cell being read, as the parser counts them, in order: it
    /// counts each as one character, so what follows it in the cell is one column further on.
    private var escapedPipes: [Int] = []

    private mutating func range(_ node: Markup) -> Range<Int>? {
        func column(_ parsed: Int) -> Int {
            var low = 0, high = escapedPipes.count
            while low < high {
                let middle = (low + high) / 2
                if escapedPipes[middle] < parsed { low = middle + 1 } else { high = middle }
            }
            return parsed + low
        }
        guard let parsed = node.range,
              let low = source.place(line: parsed.lowerBound.line + lineOffset, column: column(parsed.lowerBound.column), after: lastStart),
              let high = source.place(line: parsed.upperBound.line + lineOffset, column: column(parsed.upperBound.column), after: low),
              low.index <= high.index else { return nil }
        lastStart = low
        return low.index..<high.index
    }

    /// The first and last line a block covers. A block that ends at the start of a line stops before it.
    private func lines(_ range: Range<Int>) -> ClosedRange<Int> {
        let first = source.line(of: range.lowerBound)
        let last = source.line(of: max(range.lowerBound, range.upperBound - 1))
        return first...max(first, last)
    }

    // MARK: Front matter

    /// Front matter is found before parsing and kept away from the parser, which would read it
    /// as a rule and a heading. Returns where the Markdown starts.
    mutating func frontMatter() -> (start: Int, line: Int) {
        func isFence(_ line: Int, _ characters: [UInt16]) -> Bool {
            var index = source.lineStarts[line]
            let end = source.lineEnds[line]
            guard end - index >= 3, characters.contains(source.units[index]),
                  source.units[index + 1] == source.units[index], source.units[index + 2] == source.units[index] else { return false }
            index += 3
            while index < end {
                if source.units[index] != Unit.space && source.units[index] != Unit.tab { return false }
                index += 1
            }
            return true
        }
        guard source.lineCount >= 3, isFence(0, [Unit.dash]) else { return (0, 0) }
        for line in 1..<source.lineCount where isFence(line, [Unit.dash, Unit.dot]) {
            for inside in 0...line {
                paint([.dim, .raw, .mono], source.lineStarts[inside]..<source.lineEnds[inside])
            }
            return (source.lineLimit(line), line + 1)
        }
        return (0, 0)
    }

    // MARK: Nodes

    // The parser hands each node to the method for its kind. An inline node answers with the part
    // of the text it covers, markers included, so the node around it can find its own markers.

    mutating func defaultVisit(_ markup: Markup) -> Range<Int>? {
        for child in markup.children { _ = visit(child) }
        return nil
    }

    mutating func visitText(_ text: Text) -> Range<Int>? { range(text) }

    mutating func visitHeading(_ heading: Heading) -> Range<Int>? {
        if let range = range(heading) { pieces.append(range) }
        style(heading: heading)
        return defaultVisit(heading)
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> Range<Int>? {
        if let range = range(paragraph) { pieces.append(range) }
        return defaultVisit(paragraph)
    }

    mutating func visitStrong(_ strong: Strong) -> Range<Int>? {
        delimited(strong, widths: [2], with: [Unit.star, Unit.underscore], inner: .bold)
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> Range<Int>? {
        delimited(emphasis, widths: [1], with: [Unit.star, Unit.underscore], inner: .italic)
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> Range<Int>? {
        delimited(strikethrough, widths: [2, 1], with: [Unit.tilde], inner: .strike)
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> Range<Int>? {
        let range = range(inlineCode)
        if let range { style(inlineCode: range) }
        return range
    }

    mutating func visitLink(_ link: Link) -> Range<Int>? {
        let range = range(link)
        let content = contentEnd(of: link)
        if let range { style(link: range, textEndsAt: content, destination: link.destination, bracketAt: 0) }
        return range
    }

    mutating func visitImage(_ image: Image) -> Range<Int>? {
        let range = range(image)
        let content = contentEnd(of: image)
        if let range {
            style(link: range, textEndsAt: content, destination: image.source, bracketAt: 1)
            diagram(image, range)
        }
        return range
    }

    private mutating func diagram(_ image: Image, _ range: Range<Int>) {
        guard let destination = image.source, Diagrams.fileExtension(destination) != nil,
              image.parent is Paragraph, image.parent?.parent is Markdown.Document,
              at(range.lowerBound) == Unit.bang, at(range.lowerBound + 1) == Unit.openBracket else { return }
        let line = source.line(of: range.lowerBound)
        func isBlank(_ part: Range<Int>) -> Bool {
            source.units[part].allSatisfy { $0 == Unit.space || $0 == Unit.tab }
        }
        guard range.upperBound <= source.lineEnds[line], isBlank(source.lineStarts[line]..<range.lowerBound),
              isBlank(range.upperBound..<source.lineEnds[line]) else { return }
        let title = image.title?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var shape = DiagramShape(range: NSRange(range), destination: destination, caption: title?.isEmpty == false ? title : nil)
        if let address = inlines.last(where: { $0.range == shape.range })?.fold {
            let parts = parts(ofAddress: address.location..<NSMaxRange(address))
            shape.path = NSRange(location: parts.path.lowerBound - range.lowerBound, length: parts.path.count)
            shape.title = parts.title.map { NSRange(location: $0.lowerBound - range.lowerBound, length: $0.count) }
        }
        diagrams.append(shape)
        paint(.diagram, source.lineStarts[line]..<source.lineLimit(line))
        // The alt text is dimmed like its markers when the source shows.
        for index in range where styles[index] & Style.link.rawValue != 0 {
            styles[index] = styles[index] & ~Style.link.rawValue | Style.dim.rawValue
        }
    }

    /// In what is between the `(` and `)` of an image, `path "title"`: where the path is, and the
    /// words of the title between their quotes.
    private func parts(ofAddress address: Range<Int>) -> (path: Range<Int>, title: Range<Int>?) {
        func isBlank(_ index: Int) -> Bool {
            [Unit.space, Unit.tab, Unit.newline, Unit.carriageReturn].contains(source.units[index])
        }
        var index = address.lowerBound
        while index < address.upperBound, isBlank(index) { index += 1 }
        let start = index
        if at(index) == Unit.less {
            while index < address.upperBound, at(index) != Unit.greater { index += at(index) == Unit.backslash ? 2 : 1 }
            index = min(index + 1, address.upperBound)
        } else {
            while index < address.upperBound, !isBlank(index) { index += 1 }
        }
        let path = start..<index
        while index < address.upperBound, isBlank(index) { index += 1 }
        var close = address.upperBound
        while close > index, isBlank(close - 1) { close -= 1 }
        let closes: [UInt16: UInt16] = [Unit.quote: Unit.quote, Unit.apostrophe: Unit.apostrophe, Unit.openParen: Unit.closeParen]
        guard close - index >= 2, let open = at(index), let closing = closes[open], at(close - 1) == closing else { return (path, nil) }
        return (path, index + 1..<close - 1)
    }

    /// Visits the children and tells where the last of them ends.
    private mutating func contentEnd(of node: Markup) -> Int? {
        var end: Int?
        for child in node.children {
            if let covered = visit(child) { end = max(end ?? 0, covered.upperBound) }
        }
        return end
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> Range<Int>? {
        quoteDepth += 1
        if let range = range(blockQuote) {
            style(quote: range, depth: quoteDepth)
            for line in lines(range) { wraps[line] = true }
        }
        _ = defaultVisit(blockQuote)
        quoteDepth -= 1
        return nil
    }

    mutating func visitListItem(_ listItem: ListItem) -> Range<Int>? {
        if let range = range(listItem) {
            for line in lines(range) { wraps[line] = true }
            itemStarts[range.lowerBound] = listDepth
            itemGap(listItem, at: range.lowerBound)
            if let paragraph = listItem.child(at: 0) as? Paragraph, let text = self.range(paragraph) {
                itemText[range.lowerBound] = text
            }
        }
        listDepth += 1
        defer { listDepth -= 1 }
        return defaultVisit(listItem)
    }

    /// An item right under another item of its list, with no blank line between, gets a little room
    /// above its first line, so the items read apart. Its own wrapped and later lines stay tight.
    private mutating func itemGap(_ listItem: ListItem, at start: Int) {
        let line = source.line(of: start)
        guard listItem.indexInParent > 0, line > 0 else { return }
        let above = source.lineStarts[line - 1]..<source.lineEnds[line - 1]
        guard above.contains(where: { source.units[$0] != Unit.space && source.units[$0] != Unit.tab && source.units[$0] != Unit.greater })
        else { return }
        for index in source.lineStarts[line]..<source.lineLimit(line) { styles[index] |= Style.itemGap.rawValue }
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> Range<Int>? {
        if let range = range(codeBlock) {
            let fences = fences(of: codeBlock, at: range)
            style(codeBlock: range, fenced: fences.fenced, closed: fences.closed)
            let covered = lines(range)
            codeBlocks.append(CodeShape(range: NSRange(source.lineStarts[covered.lowerBound]..<source.lineLimit(covered.upperBound)),
                                        code: codeBlock.code, fenced: fences.fenced, closed: fences.closed))
            for line in covered { wraps[line] = false } // code wraps to the left edge, as typed
        }
        return nil
    }

    mutating func visitTable(_ table: Table) -> Range<Int>? {
        if let range = range(table) {
            style(table: range)
            for line in lines(range) { wraps[line] = false } // a wide table wraps to the left edge
        }
        return defaultVisit(table)
    }

    mutating func visitTableCell(_ cell: Table.Cell) -> Range<Int>? {
        defer { escapedPipes = [] }
        if let range = range(cell), range.contains(where: { at($0) == Unit.backslash && at($0 + 1) == Unit.pipe }) {
            // One pass from the start of the row: a cell can hold thousands of them.
            var index = source.lineStarts[source.line(of: range.lowerBound)], column = 1
            for scalar in String(decoding: source.units[index..<range.upperBound], as: UTF16.self).unicodeScalars {
                if index >= range.lowerBound, scalar == "\\", at(index + 1) == Unit.pipe {
                    escapedPipes.append(column - escapedPipes.count)
                }
                index += UTF16.width(scalar)
                column += UTF8.width(scalar)
            }
        }
        return defaultVisit(cell)
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> Range<Int>? {
        if let range = range(thematicBreak) {
            paint([.marker, .rule], range.lowerBound..<source.lineEnds[source.line(of: range.lowerBound)])
        }
        return nil
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> Range<Int>? {
        if let range = range(html) {
            paint([.raw, .mono], range)
            findNotes(in: range)
        }
        return nil
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> Range<Int>? {
        let range = range(inlineHTML)
        if let range {
            paint(.raw, range)
            findNotes(in: range)
        }
        return range
    }

    /// The notes in a stretch the parser reads as HTML. Comments are read the way HTML reads them:
    /// each one ends at the first `-->` after its `<!--`. A comment that starts with `note:`, after
    /// any blanks, and ends on its own line is a note: hidden like a marker, its first character
    /// drawn as the note's mark. The marker of a table of contents is hidden too, its line given no
    /// room. Any other comment stays as typed.
    private mutating func findNotes(in range: Range<Int>) {
        let units = source.units
        let end = min(range.upperBound, units.count)
        let open: [UInt16] = [Unit.less, Unit.bang, Unit.dash, Unit.dash]
        let note: [UInt16] = Array("note:".utf16)
        func matches(_ pattern: [UInt16], at index: Int) -> Bool {
            index + pattern.count <= end && pattern.indices.allSatisfy { units[index + $0] == pattern[$0] }
        }
        var index = range.lowerBound
        while index < end {
            guard matches(open, at: index) else {
                index += 1
                continue
            }
            let start = index
            var close = start + 4
            var oneLine = true
            while close < end, !matches([Unit.dash, Unit.dash, Unit.greater], at: close) {
                if units[close] == Unit.newline || units[close] == Unit.carriageReturn { oneLine = false }
                close += 1
            }
            guard close < end else { return } // not closed in this stretch
            index = close + 3
            var text = start + 4
            while text < close, units[text] == Unit.space || units[text] == Unit.tab { text += 1 }
            guard oneLine else { continue }
            guard matches(note, at: text), text + note.count <= close else {
                // The marker of a table of contents, alone on its line: hidden, but on the revealed line.
                let line = source.line(of: start)
                let whole = String(decoding: units[source.lineStarts[line]..<source.lineEnds[line]], as: UTF16.self)
#if os(macOS)
                if Contents.isMarker(whole) { paint([.marker, .tocMarker], start..<index) }
#endif
                continue
            }
            paint(.note, start..<index)
#if os(macOS)
            paint(.foldedNote, start..<index)
#endif
            inline(start..<index, markers: [start..<index])
            styles[start] |= Style.noteStart.rawValue
            let said = String(decoding: units[(text + note.count)..<close], as: UTF16.self)
            notes.append(NoteShape(range: NSRange(start..<index), text: said.trimmingCharacters(in: .whitespaces)))
        }
    }

    /// A `|` in a table cell is written `\|`, in a note too.
    mutating func findCellNotes() {
        guard !notes.isEmpty, !tables.isEmpty else { return }
        for index in notes.indices where tables.contains(where: { NSLocationInRange(notes[index].range.location, $0.range) }) {
            notes[index].inCell = true
            notes[index].text = NoteEdit.unescapingPipes(notes[index].text)
        }
    }

    /// A note alone on its line, but for an indent and the `>` of a quote, with a fenced code block
    /// or a table starting on the next line, is on that block: its line takes no room off the revealed
    /// line, and the lines it names, or the whole block, are marked.
    mutating func findBlockNotes() {
        guard !notes.isEmpty, !codeBlocks.isEmpty || !tables.isEmpty else { return }
        let units = source.units
        for index in notes.indices {
            let start = notes[index].range.location, end = NSMaxRange(notes[index].range)
            let line = source.line(of: start)
            guard line + 1 < source.lineCount else { continue }
            let lineStart = source.lineStarts[line], lineEnd = source.lineEnds[line]
            guard (lineStart..<start).allSatisfy({ units[$0] == Unit.space || units[$0] == Unit.tab || units[$0] == Unit.greater }),
                  (end..<lineEnd).allSatisfy({ units[$0] == Unit.space || units[$0] == Unit.tab }) else { continue }
            let next = source.lineStarts[line + 1]
            var block: NSRange?, marked: NSRange?, lines: ClosedRange<Int>?
            if let code = codeBlocks.first(where: { $0.fenced && $0.range.location == next }) {
                block = code.range
                // The lines of code: after the opening fence, up to the closing one.
                let first = line + 2
                var last = source.line(of: max(NSMaxRange(code.range) - 1, next))
                if code.closed { last -= 1 }
                if let named = NoteShape.named(notes[index].text) {
                    lines = named.lines
                    if first + named.lines.upperBound - 1 <= last {
                        marked = NSRange(source.lineStarts[first + named.lines.lowerBound - 1]..<source.lineEnds[first + named.lines.upperBound - 1])
                    }
                }
            } else if let table = tables.first(where: { source.line(of: $0.range.location) == line + 1 }) {
                block = NSRange(next..<NSMaxRange(table.range))
                notes[index].onTable = true
            }
            guard let block else { continue }
            notes[index].block = block
            notes[index].lines = lines
            notes[index].marked = marked ?? block
            for character in start..<end {
                styles[character] = styles[character] & ~Style.foldedNote.rawValue | Style.blockNote.rawValue
            }
        }
    }

    /// The words a note names, `"these words": …`, as `NoteEdit.words` writes them: just before it on
    /// its line, or below it for one alone on its line. The name is part of what it says when they
    /// are not there, or are not those any more.
    mutating func findNotedWords() {
        for index in notes.indices where notes[index].block == nil && notes[index].text.hasPrefix("\"") {
            let text = notes[index].text
            let first = text.index(after: text.startIndex)
            // The words can hold `":` too: the longest that are there. A few tries: a file can hold thousands.
            var from = first
            for _ in 0..<8 {
                guard let close = text.range(of: "\":", range: from..<text.endIndex) else { break }
                if let words = words(String(text[first..<close.lowerBound]), of: notes[index].range) {
                    notes[index].words = NSRange(words)
                    notes[index].names = String(text[..<close.upperBound])
                }
                from = close.upperBound
            }
            if let words = notes[index].words { paint(.noted, words.location..<NSMaxRange(words)) }
        }
    }

    private func words(_ named: String, of note: NSRange) -> Range<Int>? {
        let units = source.units, far = 20_000
        let line = source.line(of: note.location)
        func isBare(_ range: Range<Int>) -> Bool { range.allSatisfy { [Unit.space, Unit.tab, Unit.greater].contains(units[$0]) } }
        let below = isBare(source.lineStarts[line]..<note.location) && isBare(NSMaxRange(note)..<source.lineEnds[line])
        /// The nearest place of a text to the note, but in a note.
        func find(_ text: String, in range: Range<Int>) -> Range<Int>? {
            let wanted = Array(text.utf16)
            guard let start = wanted.first, range.count >= wanted.count else { return nil }
            let places = range.lowerBound...(range.upperBound - wanted.count)
            func isIt(_ at: Int) -> Bool {
                units[at] == start && wanted.indices.allSatisfy { units[at + $0] == wanted[$0] }
                    && !notes.contains { NSIntersectionRange($0.range, NSRange(location: at, length: wanted.count)).length > 0 }
            }
            return (below ? places.first(where: isIt) : places.last(where: isIt)).map { $0..<$0 + wanted.count }
        }
        let near = below ? NSMaxRange(note)..<min(units.count, NSMaxRange(note) + far) : source.lineStarts[line]..<note.location
        if let whole = find(named, in: near) { return whole }
        guard let gap = named.range(of: NoteEdit.gap) else { return nil }
        let head = String(named[..<gap.lowerBound]), tail = String(named[gap.upperBound...])
        if below {
            guard let start = find(head, in: near), let end = find(tail, in: start.upperBound..<near.upperBound) else { return nil }
            return start.lowerBound..<end.upperBound
        }
        guard let end = find(tail, in: near), let start = find(head, in: max(0, end.lowerBound - far)..<end.lowerBound) else { return nil }
        return start.lowerBound..<end.upperBound
    }

    private mutating func style(heading: Heading) {
        guard let range = range(heading) else { return }
        let start = range.lowerBound
        let line = source.line(of: start)
        if at(start) == Unit.hash {
            var hashes = start
            while at(hashes) == Unit.hash { hashes += 1 }
            guard hashes - start <= 6 else { return }
            var text = hashes
            let end = source.lineEnds[line]
            while text < end, at(text) == Unit.space || at(text) == Unit.tab { text += 1 }
            paint(.marker, start..<text)
            // A closing run of `#` after a space, as in `# Title ##`, is a marker too.
            var textEnd = end
            var last = end
            while last > text, at(last - 1) == Unit.space || at(last - 1) == Unit.tab { last -= 1 }
            var closing = last
            while closing > text, at(closing - 1) == Unit.hash { closing -= 1 }
            if closing < last, closing == text || at(closing - 1) == Unit.space || at(closing - 1) == Unit.tab {
                textEnd = closing
                while textEnd > text, at(textEnd - 1) == Unit.space || at(textEnd - 1) == Unit.tab { textEnd -= 1 }
                paint(.marker, textEnd..<last)
            }
            paint(.bold, text..<textEnd)
            large(heading, start..<end)
            headings.append(text..<textEnd)
            outlined.append((heading.level, source.lineStarts[line], text..<textEnd))
            spaceAbove(heading, line: line)
            return
        }
        // Underlined heading: the last line is the underline row.
        let covered = lines(range)
        let underline = covered.upperBound
        guard underline > covered.lowerBound else { return }
        var index = source.lineStarts[underline]
        let end = source.lineEnds[underline]
        while index < end, at(index) == Unit.space || at(index) == Unit.tab || at(index) == Unit.greater { index += 1 }
        let rowStart = index
        guard index < end, let character = at(index), character == Unit.equals || character == Unit.dash else { return }
        while index < end, at(index) == character { index += 1 }
        let rowEnd = index
        while index < end, at(index) == Unit.space || at(index) == Unit.tab { index += 1 }
        guard index == end else { return }
        paint([.marker, .rule], rowStart..<rowEnd)
        paint(.bold, start..<source.lineEnds[underline - 1])
        large(heading, start..<source.lineEnds[underline - 1])
        headings.append(start..<source.lineEnds[underline - 1])
        outlined.append((heading.level, source.lineStarts[covered.lowerBound], start..<source.lineEnds[underline - 1]))
        spaceAbove(heading, line: covered.lowerBound)
    }

    /// The headings for the outline, once styling is done: the text of each without the markers
    /// hidden in it, and with its line breaks and runs of blanks made one space.
    func outline() -> [HeadingShape] {
        let hidden = Style.marker.rawValue
        return outlined.map { entry in
            var kept: [UInt16] = []
            for index in entry.text where styles[index] & hidden == 0 { kept.append(source.units[index]) }
            let title = String(decoding: kept, as: UTF16.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return HeadingShape(level: entry.level, lineStart: entry.line, title: title)
        }
    }

    /// A level 1, 2 or 3 heading is drawn a step larger: every line of it, its markers too.
    /// (Styling runs off the main thread: the step itself is read when drawing, from `Theme`.)
    private mutating func large(_ heading: Heading, _ range: Range<Int>) {
        guard heading.level <= 3 else { return }
        paint(Style(rawValue: Style.large.rawValue | UInt64(max(heading.level, 1) - 1) << Style.levelShift), range)
    }

    /// Room above a heading's first line, more for a higher level, so the levels read as a hierarchy.
    private mutating func spaceAbove(_ heading: Heading, line: Int) {
        let space = UInt64(heading.level <= 1 ? 3 : heading.level == 2 ? 2 : 1) << Style.spaceShift
        for index in source.lineStarts[line]..<source.lineLimit(line) { styles[index] |= space }
    }

    /// `**bold**`, `*italic*`, `~~struck~~`: the same marker on both sides.
    ///
    /// The markers are looked for right around the content first, then at the ends of the range the
    /// parser gives: for `***both***` the parser's ranges of the two nodes do not nest cleanly.
    private mutating func delimited(_ node: Markup, widths: [Int], with characters: [UInt16], inner: Style) -> Range<Int>? {
        let own = range(node)
        var content: Range<Int>?
        for child in node.children {
            guard let covered = visit(child) else { continue }
            content = content.map { min($0.lowerBound, covered.lowerBound)..<max($0.upperBound, covered.upperBound) } ?? covered
        }
        for width in widths {
            var candidates: [Range<Int>] = []
            if let content, content.lowerBound >= width { candidates.append(content.lowerBound - width..<content.upperBound + width) }
            if let own, own.count >= width * 2 { candidates.append(own) }
            for candidate in candidates where hasMarkers(candidate, width: width, characters) {
                inline(candidate, markers: [candidate.lowerBound..<candidate.lowerBound + width,
                                            candidate.upperBound - width..<candidate.upperBound])
                paint(inner, candidate.lowerBound + width..<candidate.upperBound - width)
                return candidate
            }
        }
        return own
    }

    private func hasMarkers(_ range: Range<Int>, width: Int, _ characters: [UInt16]) -> Bool {
        guard let character = at(range.lowerBound), characters.contains(character) else { return false }
        for offset in 0..<width {
            guard at(range.lowerBound + offset) == character, at(range.upperBound - 1 - offset) == character else { return false }
        }
        return true
    }

    private mutating func style(inlineCode range: Range<Int>) {
        var ticks = 0
        while at(range.lowerBound + ticks) == Unit.backtick, range.lowerBound + ticks < range.upperBound { ticks += 1 }
        guard ticks > 0, range.count > ticks * 2 else { return }
        for offset in 0..<ticks where at(range.upperBound - 1 - offset) != Unit.backtick { return }
        inline(range, markers: [range.lowerBound..<range.lowerBound + ticks, range.upperBound - ticks..<range.upperBound])
        paint([.code, .raw], range.lowerBound + ticks..<range.upperBound - ticks)
    }

    /// `[text](url)`, `[text][ref]`, `[text]`, `<url>`, and with `bracketAt: 1`, `![alt](src)`.
    private mutating func style(link range: Range<Int>, textEndsAt contentEnd: Int?, destination: String?, bracketAt: Int) {
        let start = range.lowerBound
        if bracketAt == 0, at(start) == Unit.less, at(range.upperBound - 1) == Unit.greater {
            paint([.url, .raw], range)
            if let destination, !destination.isEmpty { links.append((NSRange(range), destination)) }
            return
        }
        guard at(start + bracketAt) == Unit.openBracket, bracketAt == 0 || at(start) == Unit.bang else { return }
        let textStart = start + bracketAt + 1
        guard at(textStart) != Unit.caret else { return } // a footnote stays as typed
        var textEnd = max(textStart, contentEnd ?? textStart)
        if at(textEnd) != Unit.closeBracket || textEnd >= range.upperBound {
            guard let matched = closingBracket(from: start + bracketAt, before: range.upperBound) else { return }
            textEnd = matched
        }
        let after = textEnd + 1
        let end = range.upperBound
        let wellFormed: Bool
        if after == end {
            wellFormed = true
        } else if at(after) == Unit.openParen {
            wellFormed = at(end - 1) == Unit.closeParen
        } else if at(after) == Unit.openBracket {
            wellFormed = at(end - 1) == Unit.closeBracket
        } else {
            wellFormed = false
        }
        guard wellFormed else { return }
        paint(.raw, textEnd..<end)
        let address = at(after) == Unit.openParen && end - after > 2 ? after + 1..<end - 1 : nil
        inline(start..<end, markers: [start..<textStart, textEnd..<end], fold: address)
        paint(.link, textStart..<textEnd)
        if let destination, !destination.isEmpty, textStart < textEnd {
            links.append((NSRange(textStart..<textEnd), destination))
        }
    }

    private func closingBracket(from open: Int, before limit: Int) -> Int? {
        var depth = 0
        var index = open
        while index < limit {
            // A bracket inside math is a character of the math.
            if !asTyped.isEmpty, isAsTyped(index) {
                index += 1
                continue
            }
            switch source.units[index] {
            case Unit.backslash: index += 1
            case Unit.openBracket: depth += 1
            case Unit.closeBracket:
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
            index += 1
        }
        return nil
    }

    /// A quote's text keeps the colour of the text: only its `>` changes, drawn as a bar.
    private mutating func style(quote range: Range<Int>, depth: Int) {
        let covered = lines(range)
        if at(range.lowerBound) == Unit.greater { paint([.dim, .quoteMark], range.lowerBound..<range.lowerBound + 1) }
        guard covered.count > 1 else { return }
        for line in covered.dropFirst() {
            // The marker of this quote is the depth-th `>` at the start of the line.
            var index = source.lineStarts[line]
            let end = source.lineEnds[line]
            var seen = 0
            while index < end {
                let unit = source.units[index]
                if unit == Unit.greater {
                    seen += 1
                    if seen == depth {
                        paint([.dim, .quoteMark], index..<index + 1)
                        break
                    }
                } else if unit != Unit.space && unit != Unit.tab {
                    break
                }
                index += 1
            }
        }
    }

    /// Whether a code block opens with a fence, and whether a fence closes it, from what the parser
    /// kept as its code: it does not say so itself.
    ///
    /// An indented block's code is its lines from the first, with the indent taken off, up to its
    /// last line that is not blank: its first line is where the block starts, and there are as many
    /// code lines as that. A fenced block's code never holds its opening line, and holds exactly the
    /// lines between its fences when a fence closes it.
    private func fences(of codeBlock: CodeBlock, at range: Range<Int>) -> (fenced: Bool, closed: Bool) {
        let code = codeBlock.code
        let codeLines = code.isEmpty ? 0 : code.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } + (code.hasSuffix("\n") ? 0 : 1)
        let covered = lines(range)
        let first = covered.lowerBound, last = covered.upperBound
        // Blank: spaces and tabs only, and the `>` of a quote around the block, which the walk has
        // marked already. A `>` that is not a quote's is code.
        let quoteMark = Style.quoteMark.rawValue
        func isBlank(_ line: Int) -> Bool {
            (source.lineStarts[line]..<source.lineEnds[line]).allSatisfy { index in
                let unit = source.units[index]
                return unit == Unit.space || unit == Unit.tab || (unit == Unit.greater && styles[index] & quoteMark != 0)
            }
        }
        var lastText = last
        while lastText > first, isBlank(lastText) { lastText -= 1 }
        var firstCodeLine = Substring(code.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if firstCodeLine.hasSuffix("\r") { firstCodeLine = firstCodeLine.dropLast() }
        let firstLine = String(decoding: source.units[range.lowerBound..<source.lineEnds[first]], as: UTF16.self)
        let indented = firstCodeLine == firstLine && codeLines == lastText - first + 1
        guard !indented else { return (false, false) }
        return (true, last > first && codeLines == last - first - 1)
    }

    private mutating func style(codeBlock range: Range<Int>, fenced: Bool, closed: Bool) {
        let covered = lines(range)
        let first = covered.lowerBound, last = covered.upperBound
        paint([.codeBlock, .raw], source.lineStarts[first]..<source.lineLimit(last))
        guard fenced, let fence = at(range.lowerBound), fence == Unit.backtick || fence == Unit.tilde,
              at(range.lowerBound + 1) == fence, at(range.lowerBound + 2) == fence else { return }
        paint(.dim, range.lowerBound..<source.lineEnds[first])
        // The fence lines are not drawn: the whole line, with what comes before the fence.
        paint(.fence, source.lineStarts[first]..<source.lineEnds[first])
        paint(.fenceText, range.lowerBound..<source.lineEnds[first])
        // A last line that only looks like a fence (shorter than the opening one, too far in) is code.
        guard closed, last > first else { return }
        // The last line is the closing fence when it holds nothing but the fence.
        var index = source.lineStarts[last]
        let end = source.lineEnds[last]
        while index < end, at(index) == Unit.space || at(index) == Unit.tab || at(index) == Unit.greater { index += 1 }
        let closeStart = index
        while index < end, at(index) == fence { index += 1 }
        let run = index - closeStart
        while index < end, at(index) == Unit.space || at(index) == Unit.tab { index += 1 }
        // As long as the opening fence at least, and nothing after it.
        var opening = range.lowerBound
        while at(opening) == fence { opening += 1 }
        if run >= 3, run >= opening - range.lowerBound, index == end {
            paint(.dim, closeStart..<end)
            paint(.fence, source.lineStarts[last]..<end)
            paint(.fenceText, closeStart..<end)
        }
    }

    private mutating func style(table range: Range<Int>) {
        let covered = lines(range)
#if canImport(UIKit)
        paint(.phoneTable, source.lineStarts[covered.lowerBound]..<source.lineLimit(covered.upperBound))
#endif
        var rows: [TableShape.Row] = []
        for line in covered {
            var index = line == covered.lowerBound ? range.lowerBound : source.lineStarts[line]
            let end = source.lineEnds[line]
            while index < end, at(index) == Unit.space || at(index) == Unit.tab || at(index) == Unit.greater { index += 1 }
            var row = TableShape.Row(start: index, pipes: [])
            let isRule = line == covered.lowerBound + 1
            let isHeader = line == covered.lowerBound
            if isRule { paint(.dim, index..<end) } // the --- row
            // Each cell is a piece of text of its own: a pipe always ends a cell, as for the parser.
            var cell = index
            while index < end {
                if source.units[index] == Unit.backslash {
                    index += 2
                    continue
                }
                if source.units[index] == Unit.pipe {
                    // In the mono font, one cell wide whatever the font of the text.
                    paint([.dim, .mono], index..<index + 1)
                    row.pipes.append(index)
                    if !isRule, cell < index { pieces.append(cell..<index) }
                    if isHeader { paint(.bold, cell..<index) }
                    cell = index + 1
                }
                index += 1
            }
            if !isRule, cell < end { pieces.append(cell..<end) }
            if isHeader { paint(.bold, cell..<end) } // the header row is bold
            rows.append(row)
        }
        guard let first = rows.first, let last = covered.last else { return }
        tables.append(TableShape(rows: rows, range: NSRange(first.start..<source.lineEnds[last])))
    }

    // MARK: After the walk

    // Math and footnotes

    /// Where the math and the footnote definitions are, in order.
    ///
    /// Math is `$…$` on one line (it opens before a character that is not a space, and closes
    /// after one and not before a digit, so `$5 and $10` is two prices) and `$$…$$`, which may
    /// run over the lines of one paragraph. A footnote definition is a paragraph that starts
    /// with `[^label]:`, to its end: the next block is not part of it.
    ///
    /// Read from left to right inside each piece of text, the way inline code is: whichever
    /// opens first, code or math, takes everything up to its own end.
    func asTypedRanges() -> [Range<Int>] {
        let units = source.units
        let count = units.count
        let codeBlock = Style.codeBlock.rawValue, raw = Style.raw.rawValue, code = Style.code.rawValue
        // Not looked into: lines of code and HTML, front matter, inline HTML, the address of a link.
        // Inline code is: it is matched again here, from left to right.
        func isOpaque(_ index: Int) -> Bool {
            let style = styles[index]
            return style & codeBlock != 0 || (style & raw != 0 && style & code == 0)
        }
        func isBlank(_ line: Int) -> Bool {
            for index in source.lineStarts[line]..<source.lineEnds[line] where units[index] != Unit.space && units[index] != Unit.tab {
                return false
            }
            return true
        }
        func isEscaped(_ index: Int) -> Bool {
            var slashes = 0
            while index - 1 - slashes >= 0, units[index - 1 - slashes] == Unit.backslash { slashes += 1 }
            return slashes % 2 == 1
        }
        func isIndented(_ line: Int) -> Bool {
            let start = source.lineStarts[line], end = source.lineEnds[line]
            if start < end, units[start] == Unit.tab { return true }
            return start + 4 <= end && units[start..<start + 4].allSatisfy { $0 == Unit.space }
        }
        /// A footnote goes on, after an empty line, with lines indented by four spaces or a tab.
        /// The parser takes those for a code block. Where they end, or nil when there are none.
        func footnoteEnd(after paragraphEnd: Int) -> Int? {
            var last = paragraphEnd
            while true {
                var next = last + 1
                while next < source.lineCount, isBlank(next) { next += 1 }
                guard next > last + 1, next < source.lineCount, isIndented(next) else { break }
                last = next
                while last + 1 < source.lineCount, !isBlank(last + 1), isIndented(last + 1) { last += 1 }
            }
            return last > paragraphEnd ? source.lineLimit(last) : nil
        }
        /// `[^label]:` at this place, with nothing before it on its line but spaces and `>`.
        func definesFootnote(_ index: Int) -> Bool {
            let line = source.line(of: index)
            let end = source.lineEnds[line]
            for before in source.lineStarts[line]..<index
            where units[before] != Unit.space && units[before] != Unit.tab && units[before] != Unit.greater {
                return false
            }
            guard index + 3 < end, units[index] == Unit.openBracket, units[index + 1] == Unit.caret else { return false }
            var label = index + 2
            while label < end, units[label] != Unit.closeBracket, units[label] != Unit.space, units[label] != Unit.tab { label += 1 }
            return label > index + 2 && label + 1 < end && units[label] == Unit.closeBracket && units[label + 1] == Unit.colon
        }

        var found: [Range<Int>] = []
        let ordered = pieces.sorted { $0.lowerBound < $1.lowerBound }
        var done = 0
        for piece in ordered {
            let end = min(piece.upperBound, count)
            var index = max(piece.lowerBound, done)
            guard index < end else { continue }
            if index == piece.lowerBound, !isOpaque(index), definesFootnote(index) {
                let stop = footnoteEnd(after: source.line(of: end - 1)) ?? end
                found.append(index..<stop)
                done = stop
                continue
            }
            while index < end {
                let unit = units[index]
                if isOpaque(index) {
                    index += 1
                } else if unit == Unit.backslash {
                    index += 2 // an escaped character opens nothing
                } else if unit == Unit.backtick {
                    // Inline code: closed by the next run of as many backticks. Nothing in it is math.
                    var run = 1
                    while index + run < end, units[index + run] == Unit.backtick { run += 1 }
                    var close = index + run
                    var closed = false
                    while close < end {
                        guard units[close] == Unit.backtick else {
                            close += 1
                            continue
                        }
                        var length = 1
                        while close + length < end, units[close + length] == Unit.backtick { length += 1 }
                        if length == run {
                            closed = true
                            break
                        }
                        close += length
                    }
                    index = closed ? close + run : index + run
                } else if unit == Unit.dollar, index + 1 < count, units[index + 1] == Unit.dollar {
                    // `$$ … $$`, inside this piece of text. When the `$$` opens its line, as a
                    // fence does, it runs to the next `$$` before an empty line, even through
                    // lines the parser took for a list or a heading: they are lines of the math.
                    var limit = end
                    let line = source.line(of: index)
                    var opensLine = true
                    for before in source.lineStarts[line]..<index
                    where units[before] != Unit.space && units[before] != Unit.tab && units[before] != Unit.greater {
                        opensLine = false
                    }
                    if opensLine {
                        var last = line
                        while last + 1 < source.lineCount, !isBlank(last + 1),
                              styles[source.lineStarts[last + 1]] & codeBlock == 0 { last += 1 }
                        limit = source.lineEnds[last]
                    }
                    var close = index + 2
                    var closed = false
                    while close + 1 < limit {
                        if units[close] == Unit.dollar, units[close + 1] == Unit.dollar, !isEscaped(close) {
                            closed = true
                            break
                        }
                        close += 1
                    }
                    if closed {
                        found.append(index..<close + 2)
                        index = close + 2
                    } else {
                        index += 2
                    }
                } else if unit == Unit.dollar {
                    let lineEnd = min(source.lineEnds[source.line(of: index)], end)
                    var close = index + 1
                    var closed = false
                    if close < lineEnd, units[close] != Unit.space, units[close] != Unit.tab {
                        close += 1
                        while close < lineEnd {
                            if units[close] == Unit.dollar, !isOpaque(close), !isEscaped(close),
                               units[close - 1] != Unit.space, units[close - 1] != Unit.tab,
                               !(close + 1 < count && units[close + 1] >= 48 && units[close + 1] <= 57) {
                                closed = true
                                break
                            }
                            close += 1
                        }
                    }
                    if closed {
                        found.append(index..<close + 1)
                        index = close + 1
                    } else {
                        index += 1
                    }
                } else {
                    index += 1
                }
            }
            done = max(done, index)
        }

        // `[^1]: https://…` alone is a link definition to the parser, which then reports no
        // paragraph for it. Such a line is a footnote definition all the same.
        for line in 0..<source.lineCount {
            var index = source.lineStarts[line]
            let end = source.lineEnds[line]
            while index < end, units[index] == Unit.space || units[index] == Unit.tab || units[index] == Unit.greater { index += 1 }
            guard index < end, units[index] == Unit.openBracket, !isOpaque(index), definesFootnote(index),
                  !ordered.contains(where: { $0.lowerBound <= index && index < $0.upperBound }),
                  !found.contains(where: { $0.lowerBound <= index && index < $0.upperBound }) else { continue }
            found.append(index..<(footnoteEnd(after: line) ?? end))
        }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The text for the second reading: in these ranges, every character that can mean something
    /// in Markdown is replaced by a letter. Same length, same lines, so every position holds.
    func blanked(_ ranges: [Range<Int>], from start: Int) -> String {
        var units = Array(source.units[start...])
        for range in ranges where range.lowerBound >= start {
            let firstLine = source.line(of: range.lowerBound)
            // The `>` of a quote at the start of the later lines stay: they are the quote, not its text.
            var depth = 0
            var index = source.lineStarts[firstLine]
            while index < range.lowerBound, source.units[index] == Unit.space || source.units[index] == Unit.tab
                    || source.units[index] == Unit.greater {
                if source.units[index] == Unit.greater { depth += 1 }
                index += 1
            }
            var line = firstLine
            var position = range.lowerBound
            while position < range.upperBound {
                let lineEnd = min(source.lineEnds[line], range.upperBound)
                if line > firstLine {
                    var seen = 0
                    while position < lineEnd, source.units[position] == Unit.space || source.units[position] == Unit.tab
                            || (source.units[position] == Unit.greater && seen < depth) {
                        if source.units[position] == Unit.greater { seen += 1 }
                        position += 1
                    }
                }
                while position < lineEnd {
                    let unit = source.units[position]
                    if (unit >= 33 && unit <= 47) || (unit >= 58 && unit <= 64) || (unit >= 91 && unit <= 96) || (unit >= 123 && unit <= 126) {
                        units[position - start] = 120 // x
                    }
                    position += 1
                }
                line += 1
                guard line < source.lineCount else { break }
                position = max(position, source.lineStarts[line])
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private func isAsTyped(_ index: Int) -> Bool {
        var low = 0, high = asTyped.count - 1
        while low <= high {
            let middle = (low + high) / 2
            if index < asTyped[middle].lowerBound {
                high = middle - 1
            } else if index >= asTyped[middle].upperBound {
                low = middle + 1
            } else {
                return true
            }
        }
        return false
    }

    /// After the second reading. What is around math still reaches over it: the bold of `**a $x$ b**`,
    /// the colour of a link. Inside the math and the footnote definitions that is taken back.
    /// What a block gave stays: the colour of a quote, what is dimmed, the bold of a heading.
    /// A bare URL is not looked for in there.
    mutating func keepAsTyped() {
        let kept = Style([.dim, .secondary, .mono]).rawValue
        // The size of a level 1 or 2 heading stays too, with the level that says which.
        let large = Style.large.rawValue | 0x3 << Style.levelShift
        for range in asTyped {
            for index in range {
                styles[index] = (styles[index] & (styles[index] & Style.large.rawValue != 0 ? kept | large : kept)) | Style.raw.rawValue
            }
            for heading in headings {
                let low = max(range.lowerBound, heading.lowerBound), high = min(range.upperBound, heading.upperBound)
                if low < high { for index in low..<high { styles[index] |= Style.bold.rawValue } }
            }
        }
    }

    /// A bare `https://…` is drawn in the link colour, as typed. The parser does not report these.
    mutating func bareURLs() {
        let units = source.units
        let blocked = Style([.marker, .code, .codeBlock, .raw, .link, .url]).rawValue
        let http: [UInt16] = Array("http".utf16)
        var index = 0
        let count = units.count
        while index + 7 < count {
            guard units[index] == http[0], units[index + 1] == http[1], units[index + 2] == http[2], units[index + 3] == http[3] else {
                index += 1
                continue
            }
            var cursor = index + 4
            if units[cursor] == 115 { cursor += 1 } // s
            guard cursor + 2 < count, units[cursor] == Unit.colon, units[cursor + 1] == Unit.slash, units[cursor + 2] == Unit.slash,
                  styles[index] & blocked == 0, index == 0 || !isWordCharacter(units[index - 1]) else {
                index += 1
                continue
            }
            let hostStart = cursor + 3
            cursor = hostStart
            while cursor < count, !endsURL(units[cursor]), styles[cursor] & blocked == 0 { cursor += 1 }
            // Punctuation at the end belongs to the sentence, not to the URL.
            var end = cursor
            trimming: while end > hostStart {
                switch units[end - 1] {
                case Unit.dot, 44, Unit.colon, 59, Unit.bang, 63, Unit.apostrophe, Unit.star, Unit.underscore, Unit.tilde, Unit.closeBracket:
                    end -= 1
                case Unit.closeParen:
                    let opens = units[index..<end].filter { $0 == Unit.openParen }.count
                    let closes = units[index..<end].filter { $0 == Unit.closeParen }.count
                    if closes > opens { end -= 1 } else { break trimming }
                default:
                    break trimming
                }
            }
            if end > hostStart {
                paint(.url, index..<end)
                links.append((NSRange(index..<end), String(decoding: units[index..<end], as: UTF16.self)))
            }
            index = max(cursor, index + 1)
        }
    }

    /// A wrapped line of a list item or a quote starts under its text, not under its marker.
    /// The indent is the width of what comes before the text: blanks, the `>` of a quote, a list
    /// marker, a task box. Which `>` is a quote and which `-` is a list marker is the parser's
    /// word, not a guess from the characters: a `>` or a `-` that is text is where the text begins.
    mutating func wrapIndents() {
        let units = source.units
        let dim = Style.dim.rawValue
        for line in 0..<source.lineCount where wraps[line] {
            let start = source.lineStarts[line], end = source.lineEnds[line]
            var index = start
            var columns = 0
            // A tab runs to the next stop, every four character cells.
            func skipBlanks() {
                while index < end, units[index] == Unit.space || units[index] == Unit.tab {
                    columns += units[index] == Unit.tab ? 4 - columns % 4 : 1
                    index += 1
                }
            }
            scanning: while index < end {
                skipBlanks()
                guard index < end else { break }
                let unit = units[index]
                if unit == Unit.greater, styles[index] & dim != 0 {
                    // The marker of a quote, which the walk dimmed.
                    columns += 1
                    index += 1
                } else if let depth = itemStarts[index] {
                    // A list marker: - * + or digits then . or ), with the blanks after it.
                    var marker = index
                    let isBullet = unit == Unit.dash || unit == Unit.star || unit == 43
                    if isBullet {
                        marker += 1
                    } else {
                        while marker < end, units[marker] >= 48, units[marker] <= 57, marker - index < 9 { marker += 1 }
                        guard marker > index, marker < end,
                              units[marker] == Unit.dot || units[marker] == Unit.closeParen else { break scanning }
                        marker += 1
                    }
                    let markerStart = index
                    columns += marker - index
                    index = marker
                    skipBlanks()
                    // A task box, `[ ]` or `[x]` with a blank after it, belongs to the marker. The
                    // parser does not report the box of a task inside a quote, so it is read
                    // here. After it comes the text of the task, whatever it looks like: a `>`
                    // or a `-` there is text.
                    if index + 3 < end, units[index] == Unit.openBracket, units[index + 2] == Unit.closeBracket,
                       units[index + 1] == Unit.space || units[index + 1] == 120 || units[index + 1] == 88,
                       units[index + 3] == Unit.space || units[index + 3] == Unit.tab {
                        let done = units[index + 1] != Unit.space
                        let box: Style = done ? [.box, .done] : .box
                        if isBullet, !units[marker..<index].contains(Unit.tab) {
                            // The box takes the place of the bullet: it is drawn over the `-` and the `]`,
                            // and what is between them is a marker, hidden. The `-` itself stays: hidden
                            // characters at the very start of a line would make the text system lay
                            // the line out as a wrapped one, from the wrap indent.
                            paint(box, markerStart..<index + 3)
                            paint(.marker, marker..<index + 2)
                            columns -= index + 2 - marker // spaces, `[` and what is in the box: one cell each, now none
                        } else {
                            // After a number, or with a tab in between: the box is drawn over `[ ]`.
                            paint(box, index..<index + 3)
                        }
                        columns += 3
                        index += 3
                        skipBlanks()
                        // The text of a done task is in the secondary colour, all its lines.
                        if done { paint(.secondary, index..<max(end, itemText[markerStart]?.upperBound ?? end)) }
                        break scanning
                    }
                    if isBullet {
                        styles[markerStart] |= Style.bullet.rawValue | (UInt64(depth % 3) << Style.levelShift)
                    }
                    // What follows may be a quote or another list inside the item: on to its text.
                } else {
                    break scanning
                }
            }
            // Nothing but a marker on the line, or an indent too deep to be useful: leave it alone.
            guard columns > 0, columns <= Style.maxIndent, index < end else { continue }
            let bits = UInt64(columns) << Style.indentShift
            for position in start..<source.lineLimit(line) { styles[position] |= bits }
            // What comes before the text is in the mono font, so the indent is `columns` cells
            // whatever the font of the text.
            for position in start..<index { styles[position] |= Style.mono.rawValue }
        }
    }

    private func isWordCharacter(_ unit: UInt16) -> Bool {
        (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit >= 0x80
    }

    private func endsURL(_ unit: UInt16) -> Bool {
        unit <= Unit.space || unit == Unit.less || unit == Unit.greater || unit == Unit.pipe
            || unit == Unit.backtick || unit == Unit.quote || unit == 0x7F
    }

    /// Only markers inside a line of text are hidden. On a line where hiding would leave nothing
    /// to see, the markers stay, dimmed.
    /// A note counts as something to see: its mark is drawn. The marker of a table of contents
    /// stays hidden: its line is meant to take no room.
    mutating func keepLoneMarkersVisible() {
        let marker = Style.marker.rawValue, dim = Style.dim.rawValue, note = Style.note.rawValue
        let rule = Style.rule.rawValue, toc = Style.tocMarker.rawValue
        for line in 0..<source.lineCount {
            let start = source.lineStarts[line], end = source.lineEnds[line]
            var hasMarker = false, hasText = false
            for index in start..<end {
                // A rule is drawn in place of its characters: they stay hidden.
                if styles[index] & (note | rule | toc) != 0 {
                    hasText = true
                    break
                } else if styles[index] & marker != 0 {
                    hasMarker = true
                } else if source.units[index] != Unit.space && source.units[index] != Unit.tab {
                    hasText = true
                    break
                }
            }
            guard hasMarker && !hasText else { continue }
            for index in start..<end where styles[index] & marker != 0 {
                styles[index] = (styles[index] & ~marker) | dim
            }
        }
    }
}
