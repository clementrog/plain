#if os(macOS)
import AppKit

/// Mention a file: `@` at the start of a word opens a list of the Markdown files near the
/// document, under the `@`. The keyboard stays in the text: what is typed after the `@` narrows
/// the list, ↑ and ↓ move in it, Return or a click picks, Escape closes it and leaves the text as
/// typed. A pick replaces the `@` and what follows it with a Markdown link, one undo step.
/// The files, the matching and the link are in MentionScan.swift.
@MainActor
package final class Mention {
    /// Where the `@` is in the text.
    package let anchor: Int
    /// Where what was typed after the `@` ends. Only that is the mention: the text after it is not
    /// read as part of it, nor replaced by a pick.
    private var end: Int
    /// The length of the text at the last edit seen.
    private var length: Int
    package let document: URL?
    private let root: URL?
    private weak var view: EditorTextView?
    private var open: [URL] = []
    private var base: [MentionScan.File] = []
    /// What the list shows now, best first.
    package private(set) var rows: [MentionScan.File] = []
    package let list: List
    private var scanned = false

    /// The last scan of each folder, with when it was made. One scanned less than this long ago is
    /// used as it is; an older one is shown while a new one runs.
    private static var scans: [String: (time: Date, files: [MentionScan.File])] = [:]
    private static let fresh: TimeInterval = 15
    private static let scanQueue = DispatchQueue(label: "plain.mention.scan", qos: .userInitiated)

    /// The paths of the list as it shows them now. For the checks.
    package var paths: [String] { rows.map(\.path) }
    package var selectedPath: String? { rows.indices.contains(list.table.selectedRow) ? rows[list.table.selectedRow].path : nil }

    init(view: EditorTextView, anchor: Int, end: Int) {
        self.view = view
        self.anchor = anchor
        self.end = end
        list = List(inPage: view.inPage)
        length = view.textStorage?.length ?? 0
        document = (view.enclosingScrollView as? PlainEditorView)?.documentURL
        // A URL made anew from its path: the one a document gives has `/..` above `/`, and looking for a
        // repository from there never ended when the file is in none.
        root = document.map { MentionScan.root(for: URL(fileURLWithPath: $0.path)) }
        list.pick = { [weak self] row in self?.pick(row) }
        guard let document, let root else {
            list.show([], note: "Nothing to mention yet: save this file first, links are made from its folder.")
            return
        }
        open = Self.openFiles(besides: view)
        if let known = Self.scans[root.path] {
            base = MentionScan.order(known.files, open: open, root: root, document: document)
            scanned = Date().timeIntervalSince(known.time) < Self.fresh
        } else {
            base = MentionScan.order([], open: open, root: root, document: document)
        }
        if !scanned { scan(root) }
    }

    /// The tabs of a window, in their order. The app sets it: its tabs are its own.
    package static var tabOrder: (NSWindow) -> [NSWindow] = { $0.tabGroup?.windows ?? [] }

    /// The Markdown files of the other views of the app, the tabs of this window first, in their order.
    private static func openFiles(besides view: EditorTextView) -> [URL] {
        var found: [(url: URL, rank: Int)] = []
        let tabs = view.window.map(tabOrder) ?? []
        TextContent.forEachLive { content in
            guard let other = content.view, other !== view,
                  let url = (other.enclosingScrollView as? PlainEditorView)?.documentURL else { return }
            let rank = other.window.flatMap { window in tabs.firstIndex { $0 === window } } ?? tabs.count
            found.append((url, rank))
        }
        return found.sorted { $0.rank < $1.rank }.map(\.url)
    }

    private func scan(_ root: URL) {
        Self.scanQueue.async {
            let result = MentionScan.scan(root)
            DispatchQueue.main.async { [weak self] in
                Self.scans[root.path] = (Date(), result.files)
                guard let self, let document = self.document, self.view?.mention === self else { return }
                self.scanned = true
                self.base = MentionScan.order(result.files, open: self.open, root: root, document: document)
                self.refresh()
            }
        }
    }

    // MARK: Showing

    /// Brings the list in line with the text: what follows the `@` up to the caret filters it.
    /// The mention ends when the caret leaves it, the `@` goes, a line break is typed, it starts
    /// with a blank, or a blank follows text that matches nothing.
    func refresh() {
        guard let view, let storage = view.textStorage else { return close() }
        let text = storage.string as NSString
        let caret = view.selectedRange()
        guard caret.length == 0, end <= text.length, anchor < text.length, text.character(at: anchor) == 0x40,
              caret.location > anchor, caret.location <= end
        else { return close() }
        let query = text.substring(with: NSRange(location: anchor + 1, length: end - anchor - 1))
        if query.contains(where: \.isNewline) || query.first?.isWhitespace == true || query.count > 80 { return close() }
        guard let root, document != nil else { return place() }
        rows = MentionScan.match(query, in: base, rootName: root.lastPathComponent)
        if rows.isEmpty, query.last?.isWhitespace == true { return close() }
        let note = rows.isEmpty ? (scanned ? "No Markdown file matches." : "Looking for files…") : nil
        list.show(rows, note: note)
        place()
    }

    private func place() {
        guard let view else { return }
        list.place(at: anchor, in: view) { [weak self] in self?.close() }
    }

    /// The text changed, at `range` in the new text: typing or deleting inside what follows the
    /// `@` makes it longer or shorter; any other edit ends the mention, at the next refresh.
    func edited(_ range: NSRange, newLength: Int) {
        let delta = newLength - length
        length = newLength
        // What the edit replaced, in the text before it: it must lie within what follows the `@`.
        let replaced = range.length - delta
        if range.location >= anchor + 1, replaced >= 0, range.location + replaced <= end {
            end += delta
        } else {
            end = Int.max // closes at the next refresh
        }
    }

    /// Closes the list. The text stays as typed.
    package func close() {
        list.hide()
        if view?.mention === self { view?.mention = nil }
    }

    // MARK: Keys

    /// The keys the list takes while it is shown. Any other goes to the text as usual.
    func handle(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard !rows.isEmpty else { close(); return false }
            list.move(by: selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            guard rows.indices.contains(list.table.selectedRow) else { close(); return false }
            pick(list.table.selectedRow)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    /// Replaces the `@` and what follows it up to the caret with a link to the file picked.
    private func pick(_ row: Int) {
        guard let view, let document, rows.indices.contains(row) else { return }
        let file = rows[row]
        let range = NSRange(location: anchor, length: end - anchor)
        close()
        let link = MentionScan.link(to: file.url, from: document)
        let length = (link as NSString).length
        view.window?.makeFirstResponder(view)
        view.apply(FormatEdit.Change(range: range, text: link,
                                     selection: NSRange(location: anchor + length, length: 0)))
    }

    // MARK: The list

    /// A small panel under the text, never key: the keyboard stays in the text. The `/` menu
    /// shows its blocks in one too.
    @MainActor package final class List: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// What a row shows: a name, then a detail, dimmed.
        package struct Row: Equatable {
            var name: String
            var detail: String
        }

        package let panel: NSPanel
        package let table = Table()
        /// What the panel holds, or the page itself in a terminal pane.
        private let back: Back
        private let scroll = NSScrollView()
        private let note = NSTextField(labelWithString: "")
        private var rows: [Row] = []
        private let width: CGFloat
        private let maxRows: Int
        private var resignObserver: Any?
        var pick: ((Int) -> Void)?
        private static let rowHeight: CGFloat = 24

        init(width: CGFloat = 420, maxRows: Int = 10, inPage: Bool = false) {
            self.width = width
            self.maxRows = maxRows
            back = Back(inPage: inPage)
            panel = Panel(contentRect: NSRect(x: 0, y: 0, width: width, height: 40),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            super.init()
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            if inPage { back.frame = NSRect(origin: .zero, size: panel.frame.size) } else { panel.contentView = back }

            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
            table.addTableColumn(column)
            table.headerView = nil
            table.rowHeight = Self.rowHeight
            table.intercellSpacing = .zero
            table.style = .plain
            table.backgroundColor = .clear
            table.dataSource = self
            table.delegate = self
            table.refusesFirstResponder = true
            table.clicked = { [weak self] row in self?.pick?(row) }
            scroll.documentView = table
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.frame = back.bounds.insetBy(dx: 4, dy: 4)
            scroll.autoresizingMask = [.width, .height]
            back.addSubview(scroll)
            back.dressed = { [note] in note.textColor = Theme.own(.secondaryLabelColor, Theme.secondary) }
            back.dress()
            note.lineBreakMode = .byTruncatingTail
            note.frame = NSRect(x: 12, y: 8, width: width - 24, height: Self.rowHeight - 6)
            note.autoresizingMask = [.width]
            back.addSubview(note)
        }

        /// Shows these files, the first one selected, or the note when there is none.
        func show(_ files: [MentionScan.File], note text: String?) {
            show(rows: files.map { Row(name: ($0.path as NSString).lastPathComponent,
                                       detail: ($0.path as NSString).deletingLastPathComponent) }, note: text)
        }

        /// Shows these rows, the first one selected, or the note when there is none.
        func show(rows new: [Row], note text: String?) {
            let keep = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
            rows = new
            table.reloadData()
            note.stringValue = text ?? ""
            note.isHidden = text == nil
            scroll.isHidden = text != nil
            let height = text != nil ? Self.rowHeight + 8 : CGFloat(min(rows.count, maxRows)) * Self.rowHeight + 8
            var frame = panel.frame
            frame.origin.y += frame.height - height
            frame.size = NSSize(width: width, height: height)
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            guard !rows.isEmpty else { return }
            // The row selected stays selected while it still matches; else the best one is.
            select(keep.flatMap { kept in rows.firstIndex { $0 == kept } } ?? 0)
        }

        /// Puts the panel under the character at `anchor`, or over it when there is no room below.
        /// `closing` runs when the window stops being key.
        func place(at anchor: Int, in view: EditorTextView, closing: @escaping () -> Void) {
            guard let window = view.window, let layout = view.layoutManager else { return }
            if view.inPage { return view.putInPage(back, size: panel.frame.size, under: view.lineRect(at: anchor)) }
            if panel.parent !== window {
                window.addChildWindow(panel, ordered: .above)
                resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                        queue: .main) { _ in
                    MainActor.assumeIsolated { closing() }
                }
            }
            let glyph = layout.glyphIndexForCharacter(at: anchor)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = layout.location(forGlyphAt: glyph).x
            let local = NSRect(x: line.minX + x, y: line.minY, width: 1, height: line.height)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let at = window.convertToScreen(view.convert(local, to: nil))
            let size = panel.frame.size
            let screen = window.screen?.visibleFrame ?? .infinite
            var origin = NSPoint(x: at.minX - 12, y: at.minY - size.height - 2)
            if origin.y < screen.minY { origin.y = at.maxY + 2 }
            origin.x = max(screen.minX, min(origin.x, screen.maxX - size.width))
            panel.setFrameOrigin(origin)
            if !panel.isVisible { panel.orderFront(nil) }
        }

        func hide() {
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            if panel.contentView !== back { return back.removeFromSuperview() }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func move(by step: Int) {
            guard !rows.isEmpty else { return }
            select(min(max(table.selectedRow + step, 0), rows.count - 1))
        }

        private func select(_ row: Int) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }

        package func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

        package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = Cell()
            cell.name.stringValue = rows[row].name
            cell.folder.stringValue = rows[row].detail
            return cell
        }
    }

    /// What the list is on: the material of a popover, or one solid colour with a theme on. In a page too: it is a
    /// picture, and nothing behind the list shows through it there. A change of theme changes it while it is open.
    private final class Back: NSView {
        private let inPage: Bool
        private let solid = Commands.Box(radius: 10, fill: Commands.Paint.back, border: Commands.Paint.border)
        private let clear = NSVisualEffectView()
        var dressed: (() -> Void)?

        init(inPage: Bool) {
            self.inPage = inPage
            super.init(frame: .zero)
            clear.material = .popover
            clear.state = .active
            clear.wantsLayer = true
            clear.layer?.cornerRadius = 10
            clear.layer?.masksToBounds = true
            for view in [solid, clear] {
                view.autoresizingMask = [.width, .height]
                addSubview(view)
            }
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            dress()
        }

        func dress() {
            solid.isHidden = !inPage && Theme.side(for: effectiveAppearance) == nil
            clear.isHidden = !solid.isHidden
            dressed?()
        }
    }

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// A click on a row picks it, even though the panel is never key.
    package final class Table: NSTableView {
        var clicked: ((Int) -> Void)?
        package override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        package override func mouseDown(with event: NSEvent) {
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0 { clicked?(row) }
        }
    }

    /// The selected row in the accent colour, as in a menu, though the panel is never key.
    final class RowView: NSTableRowView {
        override var isEmphasized: Bool {
            get { true }
            set {}
        }

        override func drawSelection(in dirtyRect: NSRect) {
            guard Theme.side(for: effectiveAppearance) != nil else { return super.drawSelection(in: dirtyRect) }
            Commands.Paint.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }

    /// The file's name, then its folder, dimmed, cut from the left when it is long.
    final class Cell: NSView {
        let name = NSTextField(labelWithString: "")
        let folder = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            name.font = .systemFont(ofSize: NSFont.systemFontSize)
            name.lineBreakMode = .byTruncatingTail
            folder.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            folder.lineBreakMode = .byTruncatingHead
            for label in [name, folder] {
                label.translatesAutoresizingMaskIntoConstraints = false
                addSubview(label)
            }
            name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                name.centerYAnchor.constraint(equalTo: centerYAnchor),
                folder.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 8),
                folder.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
                folder.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            ])
            paint(selected: false)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override var allowsVibrancy: Bool { false }

        func paint(selected: Bool) {
            let chosen = Theme.own(.alternateSelectedControlTextColor, Theme.onChoice)
            name.textColor = selected ? chosen : Theme.own(.labelColor, Theme.label)
            folder.textColor = selected ? chosen.withAlphaComponent(0.75) : Theme.own(.secondaryLabelColor, Theme.secondary)
        }

        override func viewWillDraw() {
            super.viewWillDraw()
            paint(selected: (superview as? NSTableRowView)?.isSelected == true)
        }
    }
}

extension EditorTextView {
    /// After typed text, not pasted: an `@` at the start of a word, in Markdown, outside code and
    /// front matter, opens the list. Whether it is in code is read from the styling: styled at once
    /// up to 100 KB, as after any key; above, the list waits for the styling done off the main
    /// thread, so typing never waits for it.
    func mentionAfterTyping(_ typed: String?) {
        guard typed == "@", mention == nil, isEditable, !hasMarkedText(), let content, !content.isYAML else { return }
        let caret = selectedRange()
        guard caret.length == 0, caret.location > 0 else { return }
        let at = caret.location - 1
        if content.isStyled || (string as NSString).length <= TextContent.immediateLimit {
            startMention(at: at)
        } else {
            content.whenStyled.append { [weak self] in self?.startMention(at: at) }
        }
    }

    private func startMention(at: Int) {
        let caret = selectedRange()
        guard mention == nil, caret.length == 0, caret.location > at, let content, !content.isYAML,
              let styled = content.styledTables(),
              MentionScan.canStart(at: at, in: string as NSString, style: { styled.styles[$0] }, body: styled.body, yaml: false)
        else { return }
        let started = Mention(view: self, anchor: at, end: caret.location)
        mention = started
        started.refresh()
    }
}

// MARK: In the page

extension EditorTextView {
    /// The character at `index` with the height of its line, in the view's coordinates.
    func lineRect(at index: Int) -> NSRect {
        guard let layoutManager else { return .zero }
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return NSRect(x: line.minX + layoutManager.location(forGlyphAt: glyph).x, y: line.minY, width: 1, height: line.height)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// In a terminal pane: a list or the field of a note, in the page itself. Under the line it is for, or
    /// over it when only there it fits; a list that fits on neither side is as tall as the larger one.
    func putInPage(_ box: NSView, size: NSSize, under line: NSRect, shrinks: Bool = true) {
        let shown = visibleRect.insetBy(dx: 4, dy: 4)
        let below = shown.maxY - line.maxY - 4, above = line.minY - 4 - shown.minY
        let isUnder = size.height <= below || below >= above
        let size = NSSize(width: min(size.width, shown.width), height: shrinks ? min(size.height, max(below, above)) : size.height)
        let y = isUnder ? line.maxY + 4 : line.minY - 4 - size.height
        box.frame = NSRect(x: max(shown.minX, min(line.minX - 16, shown.maxX - size.width)),
                           y: max(shown.minY, min(y, shown.maxY - size.height)), width: size.width, height: size.height)
        if box.superview !== self { addSubview(box) }
    }

    /// The pane has another size, or the page moved: what is in the page goes with its line.
    package func placeInPage() {
        slash?.refresh()
        mention?.refresh()
        pageField?.placeInPage()
    }
}

extension PlainEditorView {
    /// The list `@` opened, while it is shown.
    package var mention: Mention? { textView.mention }
}

#endif
