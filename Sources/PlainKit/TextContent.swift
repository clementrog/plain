#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The text of one document. The string in `storage` is always the raw Markdown of the file:
/// display only ever changes attributes, never characters.
package final class TextContent: NSObject, NSTextStorageDelegate {
    /// Up to this many UTF-16 units, the text is styled again at once after an edit.
    /// Above it, parsing runs off the main thread and typing never waits for it.
    package static let immediateLimit = 100_000

    private static let parseQueue = DispatchQueue(label: "plain.styler", qos: .userInitiated)

    package let storage = NSTextStorage()
    package private(set) var hasBOM = false
    /// A `.yml` or `.yaml` file: shown as typed, see `Styler.asTyped`. Set before the text is loaded.
    package var isYAML = false
    weak var view: EditorTextView?

    /// Links of the styled text, sorted by position.
    private var links: [(range: NSRange, destination: String)] = []
    /// Tables of the styled text, and the styles they were found with.
    package private(set) var tables: [TableShape] = []
    /// The tables drawn as grids, as lined up last. Drawing reads them.
    package private(set) var grids: [TableLayout.Grid] = []
    /// The rows of tables whose cells are laid out each in its own column, as lined up last, by
    /// where their line started then. `TableTypesetter` reads them through `wrappedRow(at:)`.
    private var wrappedRows: [Int: TableLayout.WrappedRow] = [:]
    package var hasWrappedRows: Bool {
#if canImport(UIKit)
        if let plan=compositionPlan() { return !plan.wrappedRows.isEmpty }
#endif
        return !wrappedRows.isEmpty
    }
#if canImport(UIKit)
    private var compositionKey=""
    private var compositionGeometry:TableLayout.Plan?
    /// Composition changes geometry, never the IME's text or attributed range.
    private func compositionPlan() -> TableLayout.Plan? {
        guard !isStyled,let view,view.hasMarkedText() else { return nil }
        let key="\(generation):\(String(describing:view.lineWidth)):\(String(describing:view.revealedLine))"
        if compositionKey != key {
            let text=snapshot(),map=Styler.style(text,yaml:isYAML)
            compositionGeometry=TableLayout.plan(for:map.tables,text:text as NSString,styles:map.styles,revealed:view.revealedLine,available:view.lineWidth)
            compositionKey=key
        }
        return compositionGeometry
    }
    package var phoneGrids:[TableLayout.Grid] { compositionPlan()?.grids ?? grids }
#endif
    /// The text's length when `wrappedRows` was planned, and what edits have touched since: the
    /// characters before `editedFromStart`, and the last `editedFromEnd`, are as they were.
    private var wrappedLength = 0
    private var editedFromStart = Int.max
    private var editedFromEnd = Int.max

    /// The wrapped row whose line starts at `location` in the text as it is now. While styling
    /// catches up with an edit, a row the edits did not touch keeps its cells, moved with the text:
    /// laid out then, it is already right. A touched row has none until the tables are lined up
    /// again, which lays it out again.
    package func wrappedRow(at location: Int) -> TableLayout.WrappedRow? {
#if canImport(UIKit)
        if let plan=compositionPlan() { return plan.wrappedRows[location] }
#endif
        guard !wrappedRows.isEmpty else { return nil }
        // Strictly before: an edit right at a line's end can make it longer, at the end of the text
        // or when "\n" follows a bare "\r".
        if let row = wrappedRows[location], NSMaxRange(row.line) < editedFromStart { return row }
        let length = storage.length, shift = length - wrappedLength
        guard length - location <= editedFromEnd, let row = wrappedRows[location - shift] else { return nil }
        return row.moved(by: shift)
    }
    /// Code blocks of the styled text, sorted. Their copy buttons are drawn from them.
    package private(set) var codeBlocks: [CodeShape] = []
    /// Headings of the styled text, in order. The outline lists them.
    private var headings: [HeadingShape] = [] {
        didSet { if headings != oldValue { view?.headingsChanged() } }
    }
    /// Notes of the styled text, in order. Their marks and the note commands read them.
    package private(set) var notes: [NoteShape] = []
    /// Inline elements of the styled text, sorted by where they start. The caret shows their markers.
    private var inlines: [InlineShape] = []
    /// The Excalidraw drawings of the text, sorted. They move with an edit until the text is styled again.
    package private(set) var diagrams: [DiagramShape] = []
    package private(set) var styles: [UInt64] = []
    /// Where the text after the front matter starts.
    package private(set) var body = 0
    private var hasPads = false
    /// Goes up with every change of characters.
    package private(set) var generation = 0
    /// The generation the styles in the storage were computed for.
    package private(set) var styledGeneration = 0
    /// True while a whole new text is put in: not an edit made in the view.
    package private(set) var isLoading = false
    private var restyleScheduled = false
    private var isParsing = false
    /// For the benchmark: when the last edit happened and when styling caught up with it.
    private(set) var lastEditTime: UInt64 = 0
    package private(set) var lastStyledTime: UInt64 = 0

    /// Every text alive, for a change of font. Main thread only.
    private static let live = NSHashTable<TextContent>.weakObjects()

    static func forEachLive(_ body: (TextContent) -> Void) {
        for content in live.allObjects { body(content) }
    }

    package override init() {
        super.init()
        storage.delegate = self
        Self.live.add(self)
    }

    /// The live text. This is a window onto the storage: it changes when the storage does.
    package var string: String { storage.string }

    /// A copy of the text that stays as it is when the storage changes.
    package func snapshot() -> String {
        var copy = storage.string
        copy.makeContiguousUTF8()
        return copy
    }

    package var isStyled: Bool { styledGeneration == generation }

    /// A whole new text. `hasBOM` is kept for whoever writes the text back to a file.
    package func load(_ text: String, hasBOM: Bool = false) {
        self.hasBOM = hasBOM
#if canImport(UIKit)
        let styleBegan=ProcessInfo.processInfo.systemUptime
#endif
        let map = Styler.style(text, yaml: isYAML)
        let styled = NSMutableAttributedString(string: text, attributes: Theme.base)
        Self.apply(map.styles, to: styled)
#if canImport(UIKit)
        view?.didStyleText((ProcessInfo.processInfo.systemUptime-styleBegan)*1000)
#endif
        // The view forgets what it revealed before the text changes under it.
        view?.contentWillLoad()
        fitLayout(to: (text as NSString).length)
        diagrams = map.diagrams
        isLoading = true
        storage.setAttributedString(styled)
        isLoading = false
        generation += 1
        styledGeneration = generation
        links = map.links
        tables = map.tables
        updateTableLines()
        codeBlocks = map.codeBlocks
        headings = map.headings
        notes = map.notes
        inlines = map.inlines
        styles = map.styles
        body = map.body
        // The attributes of the old text went with it, and so do its grids: a text with no table
        // is not lined up at all, and nothing must be drawn from the old one.
        hasPads = false
        grids = []
        wrappedRows = [:]
        hold = nil
        alignTables()
    }

    /// A text up to `immediateLimit` is laid out whole, a larger one in pieces. Laid out in pieces,
    /// the height of what is not laid out yet is a guess, and the guess changes with each edit that
    /// lays out a table or a revealed marker again: the view then moves while the user types.
    package func fitLayout(to length: Int? = nil) {
        let large = (length ?? storage.length) > Self.immediateLimit
        for layout in storage.layoutManagers where layout.allowsNonContiguousLayout != large {
            layout.allowsNonContiguousLayout = large
        }
    }

    // MARK: Editing

    package func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        // Typed and pasted text always starts from the one font. Styling follows.
        guard editedMask.contains(.editedCharacters), !isLoading, editedRange.length > 0 else { return }
        textStorage.setAttributes(Theme.base, range: editedRange)
    }

    package func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), !isLoading else { return }
        editedFromStart = min(editedFromStart, editedRange.location)
        editedFromEnd = min(editedFromEnd, textStorage.length - NSMaxRange(editedRange))
        holdEdited(editedRange, delta)
        moveDiagrams(editedRange, delta)
        generation += 1
        lastEditTime = DispatchTime.now().uptimeNanoseconds
        view?.contentDidEdit(editedRange)
        scheduleRestyle()
    }

    /// The drawings after an edit go with their lines, so their room stays under them.
    private func moveDiagrams(_ edited: NSRange, _ delta: Int) {
        guard !diagrams.isEmpty else { return }
        let old = NSRange(location: edited.location, length: edited.length - delta)
        diagrams = diagrams.compactMap { shape in
            var shape = shape
            if NSMaxRange(old) <= shape.range.location {
                shape.range.location += delta
            } else if old.location < NSMaxRange(shape.range) {
                // In it: it ends where it ends now. All of it replaced: gone.
                guard old.location > shape.range.location, NSMaxRange(old) < NSMaxRange(shape.range) else { return nil }
                shape.range.length += delta
            }
            return shape
        }
    }

    // MARK: Styling

    private func scheduleRestyle() {
        guard !restyleScheduled else { return }
        restyleScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.restyleScheduled = false
            self.restyle()
        }
    }

    private func restyle() {
        guard !isStyled else { return }
        // Text still being composed (a dead key, an input method) is left alone until it is committed.
        if view?.hasMarkedText() == true { return }
        if storage.length <= Self.immediateLimit {
            restyleNow()
            return
        }
        guard !isParsing else { return }
        isParsing = true
        let text = snapshot()
        let parsed = generation
        let yaml = isYAML
        Self.parseQueue.async {
            let map = Styler.style(text, yaml: yaml)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isParsing = false
                if parsed == self.generation {
                    self.adopt(map, for: parsed)
                } else {
                    self.restyle() // the text moved on while parsing: go again
                }
            }
        }
    }

    /// Parses and styles on the spot, whatever the size.
    package func restyleNow() {
        guard !isStyled else { return }
        adopt(Styler.style(snapshot(), yaml: isYAML), for: generation)
    }

    private func adopt(_ map: StyleMap, for parsed: Int) {
        guard parsed == generation, map.styles.count == storage.length else { return }
#if canImport(UIKit)
        let undo=view?.undoManager, registered=undo?.isUndoRegistrationEnabled == true
        if registered { undo?.disableUndoRegistration() }
        defer { if registered { undo?.enableUndoRegistration() } }
#endif
        // Only the runs whose style changed are touched, so layout is redone only there.
        var changes: [(range: NSRange, style: UInt64)] = []
        var hiddenChanged: [NSRange] = []
        let styles = map.styles
        // A note's first character is a glyph of its own off the revealed line: the note's mark.
        let marker = Style.marker.rawValue | Style.noteStart.rawValue | Style.blockNote.rawValue
        storage.enumerateAttribute(.plainStyle, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            let old = Style.of(value).rawValue
            var index = range.location
            let end = NSMaxRange(range)
            while index < end {
                let style = styles[index]
                var next = index + 1
                while next < end && styles[next] == style { next += 1 }
                if style != old {
                    if let last = changes.last, last.style == style, NSMaxRange(last.range) == index {
                        changes[changes.count - 1].range.length += next - index
                    } else {
                        changes.append((NSRange(location: index, length: next - index), style))
                    }
                    if (style ^ old) & marker != 0 { hiddenChanged.append(NSRange(location: index, length: next - index)) }
                }
                index = next
            }
        }
        if !changes.isEmpty {
            storage.beginEditing()
            for change in changes {
                storage.setAttributes(Style(rawValue: change.style).attributes, range: change.range)
            }
            storage.endEditing()
            for layout in storage.layoutManagers {
                for range in hiddenChanged {
                    layout.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                    layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                }
            }
        }
        if map.diagrams != diagrams {
            // Their lines get their room, or lose it.
            let changed = diagrams.filter { !map.diagrams.contains($0) } + map.diagrams.filter { !diagrams.contains($0) }
            diagrams = map.diagrams
            view?.diagrams.layOutAgain(changed)
        }
        links = map.links
        tables = map.tables
        updateTableLines()
        // A copy button is drawn over the text. The text system redraws lines whose text or style
        // changed, and a button moves only with its line; a block that gains or loses its button
        // may not, so the view is drawn again.
        if map.codeBlocks.count != codeBlocks.count
            || zip(map.codeBlocks, codeBlocks).contains(where: { $0.hasCode != $1.hasCode }) {
            view?.needsDisplay = true
        }
        codeBlocks = map.codeBlocks
        headings = map.headings
        // The marks and lines of notes on blocks are drawn by the view, in the margin and over
        // lines that may not have changed.
        if map.notes.contains(where: { $0.block != nil }) || notes.contains(where: { $0.block != nil }) {
            view?.needsDisplay = true
        }
        notes = map.notes
        inlines = map.inlines
        self.styles = map.styles
        body = map.body
        styledGeneration = parsed
        // The inline elements moved with the edit: the markers shown for the caret follow them.
        // The tables are lined up once, after.
        adopting = true
        view?.updateReveal()
        adopting = false
        alignTables()
        lastStyledTime = DispatchTime.now().uptimeNanoseconds
        let waiting = whenStyled
        whenStyled = []
        for run in waiting { run() }
    }

    /// Run once, the next time the text is styled: styling hides markers, so the layout is known
    /// only then. Main thread only.
    package var whenStyled: [() -> Void] = []

    /// The font or the size of the text changed (View > Font, View > Bigger): every character is
    /// drawn again from its style, and the tables are lined up again for the new widths. Attributes only.
    package func faceChanged() {
        restyleNow()
#if os(macOS)
        view?.conflictBoxes?.forgetHeights()
#endif
        view?.typingAttributes = Theme.base
        // The contents card draws its rows in the text's font.
#if os(macOS)
        MainActor.assumeIsolated { (view?.enclosingScrollView as? PlainEditorView)?.contentsCard?.reload() }
#endif
        guard styles.count == storage.length else { return }
        storage.beginEditing()
        var index = 0
        let count = styles.count
        while index < count {
            let style = styles[index]
            var next = index + 1
            while next < count && styles[next] == style { next += 1 }
            storage.setAttributes(Style(rawValue: style).attributes, range: NSRange(location: index, length: next - index))
            index = next
        }
        storage.endEditing()
        hasPads = false
        grids = []
        wrappedRows = [:]
        hold = nil
        alignTables()
    }

    // MARK: Tables

    /// For the table commands: the text's tables, its styles and where its front matter ends,
    /// brought up to date first.
    package func styledTables() -> (tables: [TableShape], styles: [UInt64], body: Int)? {
        restyleNow()
        guard isStyled, styles.count == storage.length else { return nil }
        return (tables, styles, body)
    }

    /// An inline element the caret's line shows: its range, the markers drawn for it, and its
    /// address when that is folded to `…`.
    package struct RevealedInline: Equatable {
        package var range: NSRange
        package var markers: [NSRange]
        package var folded: NSRange?
    }

    /// The inline elements to show on the caret's line: those the selection is in or next to. A
    /// link's or an image's address is folded unless the selection is inside its parentheses, but
    /// that of a drawn image: its source shows whole, so its rows change once (12 Dec 2026). Nil
    /// for all of them while the styles are behind the text, so that no stale range hides what was
    /// just typed, and on the phone on a row of a table. On the Mac a row of a table is measured
    /// as it is drawn, so it shows what any other line does (8 Dec 2026).
    func revealedInlines(on line: NSRange, for selection: NSRange) -> [RevealedInline]? {
        guard isStyled, styles.count == storage.length else { return nil }
#if canImport(UIKit)
        if tables.contains(where: { NSLocationInRange(line.location, $0.range) || NSLocationInRange($0.range.location, line) }) {
            return nil
        }
#endif
        var shown: [RevealedInline] = []
        for inline in inlines {
            if inline.range.location > NSMaxRange(line) { break }
            let range = inline.range
            guard NSMaxRange(range) >= line.location, range.location <= NSMaxRange(selection),
                  selection.location <= NSMaxRange(range) else { continue }
            guard let fold = inline.fold, !isEmbed(range),
                  selection.location < fold.location || NSMaxRange(selection) > NSMaxRange(fold) else {
                shown.append(RevealedInline(range: range, markers: inline.markers))
                continue
            }
            // The marker that holds the address, `](address)`, is drawn as `](` and `)` around the `…`.
            var markers: [NSRange] = []
            for marker in inline.markers {
                guard NSLocationInRange(fold.location, marker) else {
                    markers.append(marker)
                    continue
                }
                markers.append(NSRange(location: marker.location, length: fold.location - marker.location))
                markers.append(NSRange(location: NSMaxRange(fold), length: NSMaxRange(marker) - NSMaxRange(fold)))
            }
            shown.append(RevealedInline(range: range, markers: markers, folded: fold))
        }
        return shown
    }

    /// The picture or drawing on the line of a character, if that line is one's. Styles are brought
    /// up to date first.
    package func embed(onLineAt index: Int) -> DiagramShape? {
        guard !diagrams.isEmpty || !isStyled else { return nil }
        restyleNow()
        let line = (storage.string as NSString).lineRange(for: NSRange(location: min(index, storage.length), length: 0))
        return diagrams.first { NSIntersectionRange($0.range, line).length > 0 }
    }

    /// Whether this inline element is a drawn image, or inside one: its source shows at once and whole.
    package func isEmbed(_ range: NSRange) -> Bool {
        diagrams.contains { NSLocationInRange(range.location, $0.range) && NSMaxRange(range) <= NSMaxRange($0.range) }
    }

    /// The revealed line changed, or what it shows. A table row is wider with its markers shown, so
    /// if the line is in a table, or was, the table is lined up again.
    func revealChanged(from old: NSRange?, to new: NSRange?) {
        guard isStyled, !tables.isEmpty, !adopting else { return }
        let touched = [old, new].contains { line in
            guard let line else { return false }
            return tables.contains { NSLocationInRange(line.location, $0.range) || NSLocationInRange($0.range.location, line) }
        }
        if touched { alignTables() }
    }

    /// True while styling catches up with an edit: the tables are lined up right after.
    private var adopting = false

    /// While the selection is in a table: the widths it was drawn with, and its lines, kept in
    /// step with edits inside it. Typing then moves no column line, and moving the caret over a
    /// link or bold grows a column at most once. Let go, the table goes back to the widths its
    /// text asks for: when the selection leaves it (`selectionSettled`), on an edit outside it,
    /// a new text, a new font or size, another window width.
    private var hold: TableLayout.Hold?
    private var holdLines = NSRange(location: 0, length: 0)
    private var holdWidth: CGFloat?
    /// A note is being added in a cell: a held column grows by the room of its mark, and no more.
    var noteAdded = false

    private func holdEdited(_ edited: NSRange, _ delta: Int) {
        guard hold != nil else { return }
        let old = NSRange(location: edited.location, length: edited.length - delta)
        if old.location >= holdLines.location, NSMaxRange(old) <= NSMaxRange(holdLines) {
            holdLines.length += delta
        } else {
            hold = nil
        }
    }

    /// Whether a selection is on the lines of a table.
    private func touches(_ selection: NSRange, _ lines: NSRange) -> Bool {
        if NSIntersectionRange(selection, lines).length > 0 || NSLocationInRange(selection.location, lines) { return true }
        // The caret after the last character of a text that ends on a row.
        let text = storage.string as NSString
        return selection.location == NSMaxRange(lines) && selection.location == text.length && text.length > 0
            && ![10, 13].contains(text.character(at: text.length - 1))
    }

    /// The selection came to rest, the mouse button up: a table it left goes back to its own widths.
    func selectionSettled(_ selection: NSRange) {
        guard hold != nil, !touches(selection, holdLines) else { return }
        hold = nil
        alignTables()
    }

    /// The text of the cell of a table a range lies inside, without the blanks around it. Nil when
    /// the range is not inside one cell, or is on a `---` row.
    func tableCell(around range: NSRange) -> NSRange? {
        guard isStyled, styles.count == storage.length else { return nil }
        let text = storage.string as NSString
        for table in tables where NSMaxRange(table.range) <= text.length {
            for (index, row) in table.rows.enumerated() where index != 1 {
                let line = text.lineRange(for: NSRange(location: row.start, length: 0))
                guard range.location >= row.start, range.location < NSMaxRange(line) else { continue }
                var end = NSMaxRange(line)
                while end > row.start, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
                let leading = row.pipes.first == row.start
                var start = leading ? row.start + 1 : row.start
                var cells: [Range<Int>] = []
                for pipe in row.pipes where !(leading && pipe == row.start) {
                    cells.append(start..<pipe)
                    start = pipe + 1
                }
                if start < end { cells.append(start..<end) }
                guard let cell = cells.first(where: { range.location >= $0.lowerBound && NSMaxRange(range) <= $0.upperBound }) else { return nil }
                var from = cell.lowerBound, to = cell.upperBound
                while from < to, [9, 32].contains(text.character(at: from)) { from += 1 }
                while to > from, [9, 32].contains(text.character(at: to - 1)) { to -= 1 }
                return NSRange(location: from, length: to - from)
            }
        }
        return nil
    }

    /// The lines of each table, sorted: laid out from the left edge of the column to the right margin
    /// of the window, where other lines keep to the column. See `ColumnContainer`.
    private var tableLines: [NSRange] = []

    /// After the tables are found again: the lines that start or stop being a table's are laid out again.
    private func updateTableLines() {
        let text = storage.string as NSString
        let lines = tables.compactMap { table -> NSRange? in
            guard table.range.location <= text.length else { return nil }
            return text.lineRange(for: NSRange(location: table.range.location,
                                               length: min(table.range.length, text.length - table.range.location)))
        }
        guard lines != tableLines else { return }
        let changed = tableLines + lines
        tableLines = lines
        for layout in storage.layoutManagers {
            for range in changed where NSMaxRange(range) <= storage.length {
                layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }
    }

    /// Whether this character is on a line of a table.
    func isInTable(_ index: Int) -> Bool {
        var low = 0, high = tableLines.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(tableLines[middle]) <= index { low = middle + 1 } else { high = middle }
        }
        return low < tableLines.count && NSLocationInRange(index, tableLines[low])
    }

    /// Draws the rows of every table so that their pipes line up: extra space after cells, and
    /// for some rows another starting place and their own tab stops. Attributes only.
    package func alignTables() {
        // Needs a view: how far columns can be lined up depends on how wide a line can be.
        guard let view, isStyled, styles.count == storage.length, !tables.isEmpty || hasPads else { return }
#if os(macOS)
        let text = storage.string as NSString
        func lines(of table: TableShape) -> NSRange? {
            guard NSMaxRange(table.range) <= text.length else { return nil }
            return text.lineRange(for: table.range)
        }
        if let held = hold, holdWidth != view.lineWidth || !tables.contains(where: { $0.range.location == held.start }) {
            hold = nil
        }
        let wanted = TableLayout.plan(for: tables, text: text, styles: styles, revealed: view.revealedLine,
                                      inlineMarkers: view.typesetting.inlineMarkers, folded: view.typesetting.folded,
                                      hold: hold, slack: noteAdded ? 0 : TableLayout.slack, available: view.lineWidth)
        noteAdded = false
        // The table the selection is in keeps the widths it is drawn with now.
        let selection = view.selectedRange()
        if view.isArmed, let table = tables.first(where: { lines(of: $0).map { touches(selection, $0) } ?? false }),
           let drawn = wanted.drawn[table.range.location], let tableLines = lines(of: table) {
            hold = drawn
            holdLines = tableLines
            holdWidth = view.lineWidth
        } else if let held = hold, let table = tables.first(where: { $0.range.location == held.start }) {
            hold = wanted.drawn[table.range.location]
            holdLines = lines(of: table) ?? holdLines
        }
#else
        let wanted = TableLayout.plan(for: tables, text: storage.string as NSString, styles: styles,
                                      revealed: view.revealedLine, available: view.lineWidth)
#endif
        // A wrapped row's geometry is not in its attributes: a row whose cells changed is laid out
        // again here. A row before the first edit kept its place; one after the last edit moved with
        // the text, and its layout with it. Either keeps its layout if its cells are the same.
        let previousWrapped = wrappedRows
        let length = storage.length, shift = length - wrappedLength
        wrappedRows = wanted.wrappedRows
        wrappedLength = length
        let changed = wanted.wrappedRows.values.filter { row in
            if NSMaxRange(row.line) < editedFromStart { return previousWrapped[row.line.location] != row }
            if length - row.line.location <= editedFromEnd { return previousWrapped[row.line.location - shift]?.moved(by: shift) != row }
            return true
        }
        editedFromStart = .max
        editedFromEnd = .max
        let geometry = changed.map(\.line.location).min().map { start in
            NSRange(location: start, length: (changed.map { NSMaxRange($0.line) }.max() ?? start) - start)
        }
        // After the attributes below, however this ends.
        defer {
            if let geometry {
                for layout in storage.layoutManagers {
#if canImport(UIKit)
                    layout.invalidateGlyphs(forCharacterRange: geometry, changeInLength: 0, actualCharacterRange: nil)
#endif
                    layout.invalidateLayout(forCharacterRange: geometry, actualCharacterRange: nil)
                }
                view.needsDisplay = true
            }
        }
        let all = NSRange(location: 0, length: storage.length)
        var stalePads: [NSRange] = []
        var padsInPlace = Set<Int>()
        storage.enumerateAttribute(.kern, in: all, options: []) { value, range, _ in
            guard let width = (value as? NSNumber)?.doubleValue else { return }
            if let pad = wanted.pads[range.location], pad.range == range, abs(Double(pad.width) - width) < 0.01 {
                padsInPlace.insert(range.location)
            } else {
                stalePads.append(range)
            }
        }
        var staleRows: [NSRange] = []
        var rowsInPlace = Set<Int>()
        storage.enumerateAttribute(.plainTableRow, in: all, options: []) { value, range, _ in
            guard let key = value as? String else { return }
            if let row = wanted.rows[range.location], row.line == range, row.key == key {
                rowsInPlace.insert(range.location)
            } else {
                staleRows.append(range)
            }
        }
        var staleGrid: [NSRange] = []
        var gridInPlace = Set<Int>()
        storage.enumerateAttribute(.plainGrid, in: all, options: []) { value, range, _ in
            guard let kind = (value as? NSNumber)?.intValue else { return }
            for position in range.location..<NSMaxRange(range) {
                if wanted.gridCharacters[position] == kind {
                    gridInPlace.insert(position)
                } else {
                    staleGrid.append(NSRange(location: position, length: 1))
                }
            }
        }
        let missingGrid = wanted.gridCharacters.filter { !gridInPlace.contains($0.key) }
        let missingPads = wanted.pads.values.filter { !padsInPlace.contains($0.range.location) }
        let missingRows = wanted.rows.values.filter { !rowsInPlace.contains($0.line.location) }
        hasPads = !wanted.isEmpty
        if grids.count != wanted.grids.count || !zip(grids, wanted.grids).allSatisfy({ $0.rows == $1.rows && $0.verticals == $1.verticals
                && $0.left == $1.left && $0.right == $1.right }) {
            grids = wanted.grids
            view.needsDisplay = true
        }
        guard !stalePads.isEmpty || !missingPads.isEmpty || !staleRows.isEmpty || !missingRows.isEmpty
                || !staleGrid.isEmpty || !missingGrid.isEmpty else { return }
        storage.beginEditing()
        for range in stalePads { storage.removeAttribute(.kern, range: range) }
        for range in staleRows {
            // Back to what the line is without a table: plain, or with the indent of its wrapped lines.
            let style = Style.of(storage.attribute(.plainStyle, at: range.location, effectiveRange: nil))
            storage.removeAttribute(.plainTableRow, range: range)
            storage.addAttribute(.paragraphStyle, value: Theme.paragraph(headIndent: CGFloat(style.indent) * Theme.advance,
                                                                         spaceBefore: style.spaceBefore), range: range)
        }
        for pad in missingPads { storage.addAttribute(.kern, value: NSNumber(value: Double(pad.width)), range: pad.range) }
        for row in missingRows {
            storage.addAttribute(.paragraphStyle, value: row.paragraph, range: row.line)
            storage.addAttribute(.plainTableRow, value: row.key, range: row.line)
        }
        for range in staleGrid { storage.removeAttribute(.plainGrid, range: range) }
        for (position, kind) in missingGrid {
            storage.addAttribute(.plainGrid, value: NSNumber(value: kind), range: NSRange(location: position, length: 1))
        }
        storage.endEditing()
    }

    private static func apply(_ styles: [UInt64], to text: NSMutableAttributedString) {
        // In order from the start: each change then splits only the last, still plain, run.
        var index = 0
        let count = styles.count
        while index < count {
            let style = styles[index]
            var next = index + 1
            while next < count && styles[next] == style { next += 1 }
            if style != 0 {
                text.setAttributes(Style(rawValue: style).attributes, range: NSRange(location: index, length: next - index))
            }
            index = next
        }
    }

    // MARK: Code blocks

    /// The code block that covers a character, if any, as styled last.
    func codeBlock(at index: Int) -> CodeShape? {
        var low = 0, high = codeBlocks.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let range = codeBlocks[middle].range
            if index < range.location {
                high = middle - 1
            } else if index >= NSMaxRange(range) {
                low = middle + 1
            } else {
                return codeBlocks[middle]
            }
        }
        return nil
    }

    /// The code blocks whose first line starts in a range of characters, as styled last.
    func codeBlocks(startingIn characters: NSRange) -> ArraySlice<CodeShape> {
        var low = 0, high = codeBlocks.count
        while low < high {
            let middle = (low + high) / 2
            if codeBlocks[middle].range.location < characters.location { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < codeBlocks.count, codeBlocks[end].range.location <= NSMaxRange(characters) { end += 1 }
        return codeBlocks[low..<end]
    }

    // MARK: Headings

    /// For the outline: the text's headings, brought up to date first.
    package func styledHeadings() -> [HeadingShape] {
        restyleNow()
        return headings
    }

    /// The headings as of the last styling, without styling now: for what is drawn after it.
    package func styledHeadingsIfStyled() -> [HeadingShape] { headings }

    // MARK: Notes

    /// For the note commands: the text's notes, brought up to date first.
    package func styledNotes() -> [NoteShape] {
        restyleNow()
        return notes
    }

    // MARK: Links

    /// The destination of the link at a character, if any. Styles are brought up to date first.
    package func link(at index: Int) -> String? {
        restyleNow()
        var low = 0, high = links.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let range = links[middle].range
            if index < range.location {
                high = middle - 1
            } else if index >= NSMaxRange(range) {
                low = middle + 1
            } else {
                return links[middle].destination
            }
        }
        return nil
    }
}
