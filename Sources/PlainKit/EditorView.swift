#if os(macOS)
import AppKit

/// The text view. Plain text in, plain text out: nothing here rewrites what is typed.
///
/// It also decides which line shows its hidden markers: at most one, the line of the caret, and
/// on it only the markers of the inline element the caret is in or next to.
package final class EditorTextView: NSTextView {
    package weak var content: TextContent?
    /// The delegate of the layout manager. `EditorView` installs the one it made before any glyph exists.
    package var typesetting = Typesetting()

    /// False from the opening of a file until the first click or key press in the text:
    /// until then nothing is revealed.
    private(set) var isArmed = false
    private var mouseIsDown = false

    /// Told after each change of the text made in the view. See `PlainEditorView.onTextChange`.
    var textChanged: (() -> Void)?
    /// Opens a link's destination. See `PlainEditorView.onLinkClick`.
    var openLink: ((String) -> Void)?
    /// What changed since a baseline, once a host gave one. See ChangeMarks.swift.
    package var changeMarks: ChangeMarks?
    /// The bars beside what was sent to an agent, while it is on it. See SentMarks.swift.
    package var sentMarks: SentMarks?
    /// The open conflicts and their boxes, once a host gave some. See Conflicts.swift.
    package var conflictBoxes: ConflictBoxes?
    /// The marks of the notes in the text, and the card that shows one. See Notes.swift.
    package lazy var noteMarks = NoteMarks(view: self)
    /// The pictures and drawings under their lines. See Diagrams.swift.
    package lazy var diagrams = Diagrams(view: self)
    /// The list of files to mention that `@` opened, while it is shown. See Mention.swift.
    package var mention: Mention?
    /// The blocks to insert that `/` opened, while it is shown. See Commands.swift.
    package var slash: Slash?
    /// The ⌘K palette's Agent row, from the host, which owns sending to an agent. See Commands.swift.
    var agentCommand: (() -> AgentCommand?)?
    var hostCommands: (() -> [HostCommand])?
    /// The host's handler for pictures, movies and drawings, and the places waiting on it. See Media.swift.
    var addMedia: ((MediaRequest, MediaPlace) -> Void)?
    var mediaPlaces: [MediaPlace] = []
    /// The drag types the text view registers by itself, before the files Plain adds. See Media.swift.
    package var ownDragTypes: [NSPasteboard.PasteboardType] = []
    /// Where ⌘V reads. The checks give it a pasteboard of their own.
    package var pasteBoard = NSPasteboard.general
    /// A user edit may have left the tables of contents out of date. See Contents.swift.
    var contentsPending = false
    /// True while Plain writes a table of contents, so the update is not treated as a user edit.
    var contentsRefreshing = false
    var contentsFollowScheduled = false
    /// Whether the last edit was made by the user, excluding disk writes, Put Back, undo and redo.
    var contentsLastEditOwn = false
    /// Whether the user's edits since the last load or disk update were checked once.
    var contentsChecked = false
    /// The headings' levels and titles at the last styling: what a table of contents is made of.
    var contentsSignature: [String] = []

    /// True in a terminal pane, which cannot show a panel nor a popover: the lists of `@` and `/`, and the
    /// field of a note, are then put in the page itself. See `putInPage` in Mention.swift.
    package var inPage = false {
        didSet {
            // A pane is narrow: its left margin holds the `#`s of a heading of level 1 to 4, so a click on
            // one moves nothing. Most of that room comes from the sides.
            let signs = (1...4).map { level in
                (String(repeating: "#", count: level) + " " as NSString)
                    .size(withAttributes: [.font: Theme.font(bold: true, italic: false, mono: false, step: Theme.headingStep(level: level))]).width
            }
            (textContainer as? ColumnContainer)?.hangRoom = inPage ? signs.max()!.rounded(.up) : 0
            textContainerInset = inPage ? NSSize(width: 4, height: Theme.textInset.height) : Theme.textInset
        }
    }
    /// The field of the note being written, in a page. See Notes.swift.
    package var pageField: Notes.Field?

    package override func didChangeText() {
        // Before the text view lays out and scrolls to what was typed, and before it is drawn.
        content?.editMade()
        super.didChangeText()
        noteMarks.dismiss()
        mention?.refresh()
        slash?.refresh()
        textChanged?()
        followContents()
        if !applying { countPendingLists() }
    }

    // MARK: Numbered lists

    /// His edit about to be made, when it adds or removes a line end or a number marker: once made,
    /// the numbered lists at its ends count by one, see `ListEdit.counted`.
    private var listPending: ListEdit.Pending?
    /// True while a change that counted its lists itself is made: Return, Tab, ⇧Tab, ⌫ on an item,
    /// and the count after his edit.
    private var listsCounted = false

    /// Every change of the text asks here first, typing included: for typing inside a line this
    /// reads nothing but the typed text and the range it replaces.
    package override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings) else { return false }
        listPending = nil
        // His own edits only: not an agent's, a merge or Put Back (no undo step of their own here),
        // not undo or redo (they put bytes back), not a table of contents.
        guard !listsCounted, isEditable, !hasMarkedText(), let content, !content.isYAML, !contentsRefreshing,
              affectedRanges.count == 1, let replacement = replacementStrings?.first,
              let undo = undoManager, undo.isUndoRegistrationEnabled, !undo.isUndoing, !undo.isRedoing,
              changeMarks?.isPuttingBack != true else { return true }
        listPending = ListEdit.pending(range: affectedRanges[0].rangeValue, replacement: replacement,
                                       in: content.storage.string as NSString)
        return true
    }

    /// True while a command's own change is made: its lists count once it has put the selection
    /// where it says.
    private var applying = false

    private func countPendingLists() {
        guard let pending = listPending else { return }
        listPending = nil
        countLists(pending)
    }

    /// The numbers of the lists his edit touched, made right after it in the same undo step: one
    /// ⌘Z takes back both. The text is styled now only when a line at an end of it is a numbered item.
    private func countLists(_ pending: ListEdit.Pending) {
        guard let content, ListEdit.mayCount(pending, text: content.storage.string as NSString) else { return }
        content.restyleNow()
        guard content.isStyled, content.styles.count == content.storage.length,
              let change = ListEdit.counted(pending, selection: selectedRange(), text: content.storage.string as NSString,
                                            codeBlocks: content.codeBlocks, tables: content.tables, body: content.body)
        else { return }
        listsCounted = true
        defer { listsCounted = false }
        apply(change)
    }

    package override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        mentionAfterTyping(typed)
        slashAfterTyping(typed)
    }

    package override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            mention?.close()
            slash?.close()
        }
        return resigned
    }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, noteMarks.hasMargin { noteMarks.margin.closeEditor(relayout: false) }
        if newWindow == nil { diagrams.stopPlayback() }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Counts scrolls by the user: wheel, trackpad, scroll bar, keys (Page Down, Home, End, ⌘↑, ⌘↓),
    /// and Jump to Selection. Layout changes do not count. Restoring the scroll position after layout
    /// leaves these scrolls alone (see `ChangeMarks`).
    package private(set) var userScrolls = 0

    package func userScrolled() {
        userScrolls += 1
        mention?.close()
        slash?.close()
    }

    package override func doCommand(by selector: Selector) {
        if let mention, mention.handle(selector) { return }
        if let slash, slash.handle(selector) { return }
        if NSStringFromSelector(selector).hasPrefix("scroll") { userScrolled() }
        super.doCommand(by: selector)
    }

    // These scroll even when the caret stays: already at the start or the end, or already selected.
    package override func moveToBeginningOfDocument(_ sender: Any?) {
        userScrolled()
        super.moveToBeginningOfDocument(sender)
    }

    package override func moveToEndOfDocument(_ sender: Any?) {
        userScrolled()
        super.moveToEndOfDocument(sender)
    }

    /// Find > Jump to Selection.
    package override func centerSelectionInVisibleArea(_ sender: Any?) {
        userScrolled()
        super.centerSelectionInVisibleArea(sender)
    }

    /// The undo steps of a view a host app made: its own, so that setting its text forgets them and
    /// nothing else. Nil in Plain, whose documents keep the undo steps that tell a tab is edited.
    var ownUndo: UndoManager?

    package override var undoManager: UndoManager? { ownUndo ?? super.undoManager }

    /// A whole new text was put in: the undo steps of the old one would edit it at the wrong places.
    /// The text system registers them on a target of its own, so the whole manager is cleared.
    func forgetUndo() {
        ownUndo?.removeAllActions()
    }

    /// Edit > Undo and Redo go to the window's undo manager, unless the view with the keyboard
    /// answers them: a view with its own manager does.
    package override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) || selector == #selector(redo(_:)) { return ownUndo != nil }
        return super.responds(to: selector)
    }

    @objc func undo(_ sender: Any?) { ownUndo?.undo() }
    @objc func redo(_ sender: Any?) { ownUndo?.redo() }

    /// The page and the caret. The text finds its own colours as it is drawn.
    func setColors() {
        backgroundColor = Theme.page
        insertionPointColor = Theme.own(.textColor, Theme.text)
        needsDisplay = true
    }

    func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFontPanel = false
        usesRuler = false
        usesFindBar = true
        // Not incremental: Return in the find bar then selects the match in the text itself,
        // and the line of a match shows its markers, so a match in a hidden URL can be seen.
        isIncrementalSearchingEnabled = false
        // No smart typing, whatever the system-wide settings say.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        drawsBackground = true
        setColors()
        textContainerInset = Theme.textInset
        typingAttributes = Theme.base
        // The pointer over a copy button: an arrow, and the button lit.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// The stock menu offers spelling, substitutions and fonts. Plain has none of those. In a
    /// table it starts with the commands on rows and columns, and the click first puts the caret
    /// where it is, unless it is inside the selection.
    package override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let context = tableContext(),
           TableEdit.locate(NSRange(location: index, length: 0), in: context.tables, text: context.text) != nil {
            if !NSLocationInRange(index, selectedRange()) {
                isArmed = true
                setSelectedRange(NSRange(location: index, length: 0))
            }
            for entry in Self.tableCommands {
                let item = menu.addItem(withTitle: entry.title, action: #selector(editTable(_:)), keyEquivalent: entry.key)
                item.keyEquivalentModifierMask = entry.modifiers
                item.tag = entry.command.rawValue
                item.target = self
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Cut", action: #selector(cut(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    // MARK: Tables

    /// `/table` alone on the line, then Return: the line becomes an empty table. In a quote, a list
    /// item, a task or a code block, the new line goes on with their markers, see `ReturnEdit`.
    package override func insertNewline(_ sender: Any?) {
        if lineHolds("/table"), let context = tableContext(),
           let change = TableEdit.slashTable(selection: selectedRange(), text: context.text, styles: context.styles,
                                             tables: context.tables, body: context.body) {
            apply(change)
            return
        }
        if let change = returnChange() {
            listsCounted = true
            defer { listsCounted = false }
            apply(change)
            return
        }
        super.insertNewline(sender)
    }

    /// ⇧Return and ⌃Return: a plain line ending, never U+2028, and no markers after it.
    package override func insertLineBreak(_ sender: Any?) {
        super.insertNewline(sender)
    }

    /// Return in a quote, a list item, a task or a code block, see `ReturnEdit`. Nil for a plain
    /// line ending: with ⇧ held, in YAML, while an input method composes. In a large text whose
    /// styling is behind, the text is styled now only when the caret's line starts with what a
    /// quote, a list or code may start with: typing never waits for the whole text otherwise.
    private func returnChange() -> FormatEdit.Change? {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML else { return nil }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.shift) { return nil }
        if !content.isStyled, content.storage.length > TextContent.immediateLimit {
            let text = string as NSString
            let start = text.lineRange(for: NSRange(location: min(selectedRange().location, text.length), length: 0)).location
            guard start < text.length, " \t>-*+0123456789`~".utf16.contains(text.character(at: start)) else { return nil }
        }
        content.restyleNow()
        guard content.isStyled, content.styles.count == content.storage.length else { return nil }
        return ReturnEdit.change(selection: selectedRange(), text: content.storage.string as NSString, styles: content.styles,
                                 codeBlocks: content.codeBlocks, tables: content.tables, body: content.body)
    }

    /// In a table, Tab goes to the next cell, and adds a row from the last one. On a list item or a
    /// task, the item goes one level in, see `ListEdit`. In YAML, where a tab is not allowed as
    /// indent, it types two spaces.
    package override func insertTab(_ sender: Any?) {
        if content?.isYAML == true {
            insertText("  ", replacementRange: selectedRange())
        } else if !moveInTable(forward: true), !listKey(.tab) {
            super.insertTab(sender)
        }
    }

    /// In a table, ⇧Tab goes to the cell before. On a list item or a task, one level out.
    package override func insertBacktab(_ sender: Any?) {
        if !moveInTable(forward: false), !listKey(.backtab) { super.insertBacktab(sender) }
    }

    /// At the start of a list item's text, ⌫ takes it one level out, or takes its marker at the top.
    package override func deleteBackward(_ sender: Any?) {
        if !deleteFoldedNote(to: selectedRange().location - 1), !listKey(.deleteBackward) { super.deleteBackward(sender) }
    }
    package override func deleteForward(_ sender: Any?) {
        if !deleteFoldedNote(to: selectedRange().location + 1) { super.deleteForward(sender) }
    }
    package override func deleteWordBackward(_ sender: Any?) {
        let caret = selectedRange().location
        if !deleteFoldedNote(to: caret > 0 ? textStorage?.nextWord(from: caret, forward: false) ?? 0 : 0) { super.deleteWordBackward(sender) }
    }
    package override func deleteWordForward(_ sender: Any?) {
        let caret = selectedRange().location, length = textStorage?.length ?? 0
        if !deleteFoldedNote(to: caret < length ? textStorage?.nextWord(from: caret, forward: true) ?? length : length) { super.deleteWordForward(sender) }
    }

    /// ⌘⌫ at the end of a list item or a task takes the whole row, see `ListEdit.rowDeletion`. The
    /// numbered list it was in counts by one again, as after any other deletion.
    package override func deleteToBeginningOfLine(_ sender: Any?) {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML,
              ListEdit.mayDeleteRow(selection: selectedRange(), text: content.storage.string as NSString) else {
            return super.deleteToBeginningOfLine(sender)
        }
        content.restyleNow()
        guard content.isStyled, let change = ListEdit.rowDeletion(selection: selectedRange(), text: content.storage.string as NSString,
                                                                  codeBlocks: content.codeBlocks, tables: content.tables, body: content.body)
        else { return super.deleteToBeginningOfLine(sender) }
        apply(change)
    }

    /// From the caret to here, when a note drawn as its mark is on the way: it goes whole. Its comment
    /// is not drawn, so a part of it must never go unseen.
    private func deleteFoldedNote(to end: Int) -> Bool {
        let caret = selectedRange()
        guard isEditable, caret.length == 0, !hasMarkedText(), end >= 0, end <= textStorage?.length ?? 0 else { return false }
        var range = NSRange(location: min(caret.location, end), length: abs(end - caret.location))
        guard let first = (range.location..<NSMaxRange(range)).lazy.compactMap({ self.foldedNote(at: $0) }).first else { return false }
        range.formUnion(first)
        if let last = foldedNote(at: NSMaxRange(range) - 1) { range.formUnion(last) }
        insertText("", replacementRange: range)
        return true
    }

    /// The note drawn as its mark one of whose characters is here, from its style: it goes with the
    /// text when the styles are behind.
    private func foldedNote(at index: Int) -> NSRange? {
        guard let storage = textStorage, index >= 0, index < storage.length else { return nil }
        func style(_ index: Int) -> Style { Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)) }
        guard style(index).contains(.foldedNote) else { return nil }
        var start = index, end = index + 1
        while start > 0, !style(start).contains(.noteStart), style(start - 1).contains(.foldedNote) { start -= 1 }
        while end < storage.length, style(end).contains(.foldedNote), !style(end).contains(.noteStart) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// The caret and the ends of a selection stay out of the comment of a note, which is not drawn:
    /// its mark is stepped over, or selected, as one character.
    private func outsideFoldedNotes(_ range: NSRange) -> NSRange {
        func around(_ index: Int) -> NSRange? { foldedNote(at: index).flatMap { $0.location < index ? $0 : nil } }
        let old = selectedRange()
        if range.length == 0 {
            guard let note = around(range.location) else { return range }
            // To the far side of where it came from; a click lands after the mark.
            return NSRange(location: mouseIsDown || old.location <= note.location ? NSMaxRange(note) : note.location, length: 0)
        }
        var start = range.location, end = NSMaxRange(range)
        let first = around(start), last = around(end)
        // One end moved back over the mark, the other still where it was: the mark is let go.
        if let first { start = first != last && !mouseIsDown && NSMaxRange(old) == end && old.location <= first.location ? NSMaxRange(first) : first.location }
        if let last { end = first != last && !mouseIsDown && old.location == range.location && NSMaxRange(old) >= NSMaxRange(last) ? last.location : NSMaxRange(last) }
        return NSRange(location: start, length: end - start)
    }

    /// Tab, ⇧Tab and ⌫ on a list item or a task, see `ListEdit`. False: the key does what it did
    /// before. The text is styled now only when the caret's line is an item the key may move.
    private func listKey(_ key: ListEdit.Key) -> Bool {
        guard isEditable, !hasMarkedText(), let content, !content.isYAML,
              ListEdit.mayTake(key, selection: selectedRange(), text: content.storage.string as NSString) else { return false }
        content.restyleNow()
        guard content.isStyled, content.styles.count == content.storage.length else { return false }
        switch ListEdit.outcome(key, selection: selectedRange(), text: content.storage.string as NSString, styles: content.styles,
                                codeBlocks: content.codeBlocks, tables: content.tables, body: content.body) {
        case .plain: return false
        case .still: return true
        case .change(let change):
            listsCounted = true
            defer { listsCounted = false }
            apply(change)
            return true
        }
    }

    private func moveInTable(forward: Bool) -> Bool {
        guard let context = tableContext(onlyIf: { blockHadTable() }),
              let change = TableEdit.nextCell(forward: forward, selection: selectedRange(), text: context.text,
                                              tables: context.tables) else { return false }
        apply(change)
        return true
    }

    /// Table > Insert Table.
    @objc package func insertTable(_ sender: Any?) {
        guard let change = insertTableChange() else { return }
        apply(change)
    }

    /// The commands of the Table menu on rows and columns, in the menu bar and on a right click.
    package static let tableCommands: [(title: String, command: TableEdit.Command, key: String, modifiers: NSEvent.ModifierFlags)] = {
        func key(_ code: Int) -> String { String(UnicodeScalar(UInt16(code)).map(Character.init) ?? " ") }
        let both: NSEvent.ModifierFlags = [.command, .option]
        return [("Add Row Above", .rowAbove, key(NSUpArrowFunctionKey), both),
                ("Add Row Below", .rowBelow, key(NSDownArrowFunctionKey), both),
                ("Add Column Left", .columnLeft, key(NSLeftArrowFunctionKey), both),
                ("Add Column Right", .columnRight, key(NSRightArrowFunctionKey), both),
                ("Delete Row", .deleteRow, key(NSBackspaceCharacter), both),
                ("Delete Column", .deleteColumn, key(NSBackspaceCharacter), both.union(.shift))]
    }()

    /// A command of the Table menu on rows and columns: the item's tag says which.
    @objc package func editTable(_ sender: NSMenuItem) {
        guard let change = tableChange(sender.tag) else { return }
        apply(change)
    }

    private func tableChange(_ tag: Int) -> TableEdit.Change? {
        guard let command = TableEdit.Command(rawValue: tag), let context = tableContext() else { return nil }
        return TableEdit.edit(command, selection: selectedRange(), text: context.text, tables: context.tables)
    }

    private func insertTableChange() -> TableEdit.Change? {
        guard let context = tableContext() else { return nil }
        return TableEdit.insertTable(selection: selectedRange(), text: context.text, styles: context.styles,
                                     tables: context.tables, body: context.body)
    }

    /// Show Contents and Show Notes in Margin say what shows now. True when `item` is one of them: always on.
    package static func showsState(in item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleNotesMargin(_:)): item.state = Notes.marginShown ? .on : .off
        case #selector(toggleContents(_:)): item.title = Contents.cardShown ? "Hide Contents" : "Show Contents"
        default: return false
        }
        return true
    }

    package override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copyWithoutNotes(_:)) { return !string.isEmpty }
        if let ownUndo, item.action == #selector(undo(_:)) {
            item.title = ownUndo.undoMenuItemTitle
            return ownUndo.canUndo
        }
        if let ownUndo, item.action == #selector(redo(_:)) {
            item.title = ownUndo.redoMenuItemTitle
            return ownUndo.canRedo
        }
        if item.action == #selector(insertTable(_:)) { return isEditable && insertTableChange() != nil }
        if item.action == #selector(editTable(_:)) { return isEditable && tableChange(item.tag) != nil }
        if item.action == #selector(format(_:)) { return isEditable && content?.isYAML != true }
        if item.action == #selector(lineUpTable(_:)) { return lineUpChange() != nil }
        if item.action == #selector(openLinkAtCaret(_:)) {
            guard let link = linkAtCaret() else { return false }
            return openLink != nil || (link.hasPrefix("#") && content?.isYAML != true)
        }
        if item.action == #selector(insertContents(_:)) { return isEditable && content?.isYAML != true }
        if item.action == #selector(insertMedia(_:)) { return takesMedia }
        if item.action == #selector(paste(_:)), let enabled = validatePaste() { return enabled }
        if Self.showsState(in: item) { return true }
        if item.action == #selector(PlainEditorView.nextChange(_:)) || item.action == #selector(PlainEditorView.previousChange(_:)) {
            return (enclosingScrollView as? PlainEditorView)?.validateMenuItem(item) ?? false
        }
        if item.action == #selector(showHeadings(_:)) { return content?.isYAML != true }
        if item.action == #selector(showCommands(_:)) { return isEditable && content?.isYAML != true }
        if let enabled = validateNoteItem(item) { return enabled }
        return super.validateMenuItem(item)
    }

    /// Whether the caret's line holds some text: a cheap look before the text is styled anew.
    private func lineHolds(_ needle: String) -> Bool {
        let text = string as NSString
        let line = text.lineRange(for: NSRange(location: min(selectedRange().location, text.length), length: 0))
        return text.range(of: needle, options: .literal, range: line).location != NSNotFound
    }

    /// Whether the caret's line, or a line above it before the first blank one, held a pipe of a
    /// table when the text was last styled. Table pipes are dimmed in the mono font, a style that
    /// stays with them while the text is edited; a pipe in prose or code has another. Every row
    /// of a table holds a pipe or sits under its `---` row, which does. A cheap look, before the
    /// text is styled anew; it misses only a table finished in the instant since the last styling.
    private func blockHadTable() -> Bool {
        guard let storage = textStorage else { return false }
        let text = storage.string as NSString
        let pipe = Style([.dim, .mono]).rawValue
        var line = text.lineRange(for: NSRange(location: min(selectedRange().location, text.length), length: 0))
        while true {
            var rest = line
            while rest.length > 0 {
                let found = text.range(of: "|", options: .literal, range: rest)
                guard found.location != NSNotFound else { break }
                if Style.of(storage.attribute(.plainStyle, at: found.location, effectiveRange: nil)).rawValue & pipe == pipe { return true }
                rest = NSRange(NSMaxRange(found)..<NSMaxRange(rest))
            }
            guard line.location > 0 else { return false }
            line = text.lineRange(for: NSRange(location: line.location - 1, length: 0))
            if text.substring(with: line).trimmingCharacters(in: CharacterSet(charactersIn: " \t>\r\n")).isEmpty { return false }
        }
    }

    /// The current tables and styles, needed by every table command, including `/table` and
    /// Insert Table. None in YAML. In a large document with styling still pending, `onlyIf`
    /// lets a keystroke skip synchronous styling when the caret is outside a possible table.
    func tableContext(onlyIf mayNeed: () -> Bool = { true }) -> (text: NSString, styles: [UInt64], tables: [TableShape], body: Int)? {
        guard !hasMarkedText(), let content, !content.isYAML else { return nil }
        if !content.isStyled, content.storage.length > TextContent.immediateLimit, !mayNeed() { return nil }
        guard let styled = content.styledTables() else { return nil }
        return (content.storage.string as NSString, styled.styles, styled.tables, styled.body)
    }

    /// Makes a table command's change the way typing does: one undo step of its own, the tab
    /// marked as edited, the text styled at once. Then the caret goes where the command says.
    func apply(_ change: TableEdit.Change) {
        isArmed = true
        if let range = change.range, let storage = textStorage {
            breakUndoCoalescing()
            guard shouldChangeText(in: range, replacementString: change.text) else { return }
            storage.replaceCharacters(in: range, with: change.text)
            applying = true
            didChangeText()
            applying = false
            breakUndoCoalescing()
            if storage.length <= TextContent.immediateLimit { content?.restyleNow() }
        }
        setSelectedRange(NSRange(location: change.caret, length: 0))
        scrollRangeToVisible(selectedRange())
        countPendingLists()
    }

    /// The width a line of a table can take, from the left edge of the column to the right margin
    /// of the window, or nil before the view has a size.
    var lineWidth: CGFloat? {
        guard let container = textContainer, container.size.width > 0 else { return nil }
        let column = container as? ColumnContainer
        return (column?.tableRight ?? container.size.width) - 2 * container.lineFragmentPadding - (column?.columnLeft ?? 0)
    }

    private var alignedWidth: CGFloat?

    /// Tables are lined up for the width of the window. When that changes, they are lined up again:
    /// not from inside the resize itself, where the text system may be in the middle of laying out,
    /// but before anything is drawn at the new width.
    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if lineWidth != alignedWidth { needsLayout = true }
    }

    package override func layout() {
        if let width = lineWidth, width != alignedWidth {
            alignedWidth = width
            // Not again on opening a file: they were, for this width, as it was put in the view.
            if let content, content.holdWidth != width {
                // Tables are lined up from the styles: those of a key just typed in a large text too.
                if !content.isStyled, !hasMarkedText() { content.restyleNow() }
                content.alignTables()
            }
        }
        super.layout()
    }

    // MARK: Reveal

    /// The source line whose markers are shown, if any.
    package var revealedLine: NSRange? { typesetting.revealed }

    /// A whole new text is coming: as on open, nothing is revealed until the next click or key press.
    func contentWillLoad() {
        isArmed = false
        contentsLastEditOwn = false
        contentsChecked = false
        contentsPending = false
        stopCalm()
        stopSlide()
        typesetting.revealed = nil
        typesetting.inlineMarkers = nil
        typesetting.folded = []
        typesetting.typedBox = nil
        shownInlines = nil
        justEdited = false
        Commands.closePalette(of: self, giveBack: false)
        mention?.close()
        slash?.close()
    }

    /// Called while the storage is still processing an edit, before layout sees it: the edited line
    /// is the revealed one, and the markers it shows go with the text. What was typed has no style
    /// yet, so nothing hides it.
    func contentDidEdit(_ editedRange: NSRange, _ delta: Int) {
        mention?.edited(editedRange, newLength: textStorage?.length ?? 0)
        slash?.edited(editedRange, newLength: textStorage?.length ?? 0)
        for place in mediaPlaces { place.edited(editedRange, newLength: textStorage?.length ?? 0) }
        Commands.closePalette(of: self, giveBack: changeMarks?.isPuttingBack != true)
        // The lists may follow a user edit. The first since the text came in checks them once.
        // After that, a heading change checks them again.
        if !contentsRefreshing {
            let own = changeMarks?.isPuttingBack != true && undoManager?.isUndoing != true && undoManager?.isRedoing != true
            contentsLastEditOwn = own
            if own, !contentsChecked {
                contentsChecked = true
                contentsPending = true
            } else if !own {
                // Undo, redo and a write from disk clear the pending table-of-contents update.
                contentsChecked = false
                contentsPending = false
            }
        }
        guard isArmed, !isTicking, let storage = textStorage else { return }
        let text = storage.string as NSString
        let location = min(editedRange.location, text.length)
        let length = min(editedRange.length, text.length - location)
        stopCalm()
        stopSlide()
        typesetting.revealed = text.paragraphRange(for: NSRange(location: location, length: length))
        let old = NSRange(location: editedRange.location, length: editedRange.length - delta)
        typesetting.inlineMarkers = (typesetting.inlineMarkers ?? []).compactMap { $0.moved(past: old, editedRange.length) }
        typesetting.folded = typesetting.folded.compactMap { $0.moved(past: old, editedRange.length) }
        // The box is drawn again from the new styles, once the text is styled.
        typesetting.typedBox = nil
        shownInlines = nil
        guard !justEdited else { return }
        justEdited = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let content = self.content else { return }
            if content.isStyled { self.justEdited = false } else { content.whenStyled.append { [weak self] in self?.justEdited = false } }
        }
    }

    /// From an edit until the selection it leaves is known and the text is styled again: what the
    /// caret then touches shows at once.
    private var justEdited = false

    /// For the checks: put the caret somewhere as if the user had clicked there and waited.
    package func arm(caret: Int) {
        isArmed = true
        setSelectedRange(NSRange(location: min(max(caret, 0), textStorage?.length ?? 0), length: 0))
        revealNow()
    }

    /// The line of the caret, or of a selection that stays inside one line, with the inline
    /// elements shown on it. Nothing for a selection that spans lines, and nothing before the
    /// first click or key press.
    private func lineToReveal() -> (line: NSRange, inlines: [TextContent.RevealedInline]?)? {
        guard isArmed, let storage = textStorage else { return nil }
        let text = storage.string as NSString
        let selection = selectedRange()
        guard selection.location <= text.length else { return nil }
        var start = 0, end = 0, contentsEnd = 0
        text.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd,
                               for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(selection) <= contentsEnd else { return nil }
        let line = NSRange(location: start, length: end - start)
        return (line, content?.revealedInlines(on: line, for: selection))
    }

    // MARK: Calm

    /// How long the caret rests on an element before its markers show, and how long they take to open.
    package static let calmDelay: TimeInterval = 0.45
    static let slideSeconds: CFTimeInterval = 0.16

    /// The ranges of the inline elements whose markers the revealed line shows. Nil: all of them.
    private var shownInlines: [NSRange]?
    /// The same elements, as they were given.
    private var revealedInlines: [TextContent.RevealedInline]?
    /// Where the selection was when the rest began, and what ends it.
    private var calmSelection: NSRange?
    private var calmWork: DispatchWorkItem?
    /// Whether markers wait for the caret to rest: the checks may show them at once.
    package var isCalmPending: Bool { calmWork != nil }

    /// The caret's line is revealed at once, with the markers it already shows of the elements the
    /// caret is in or next to; those it leaves hide at once. Markers of an element it was not
    /// showing wait until the caret has rested `calmDelay` on it, so moving through a line moves
    /// nothing. After a key press that changed the text, all of them show at once.
    package func updateReveal() {
        guard let reveal = lineToReveal() else {
            stopCalm()
            return setReveal(nil)
        }
        guard let wanted = reveal.inlines else {
            stopCalm()
            return setReveal(reveal.line, inlines: nil)
        }
        let current: [NSRange]? = justEdited ? nil : typesetting.revealed == reveal.line ? shownInlines : []
        // The source of a drawn image shows at once and whole: its rows change once, not again at rest.
        let kept = current.map { shown in wanted.filter { shown.contains($0.range) || content?.isEmbed($0.range) == true } } ?? wanted
        guard kept.count < wanted.count else {
            stopCalm()
            return setReveal(reveal.line, inlines: wanted)
        }
        setReveal(reveal.line, inlines: kept)
        let selection = selectedRange()
        guard calmSelection != selection || calmWork == nil else { return } // the same rest goes on
        calmWork?.cancel()
        calmSelection = selection
        let work = DispatchWorkItem { [weak self] in self?.calmEnded() }
        calmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.calmDelay, execute: work)
    }

    private func calmEnded() {
        calmWork = nil
        calmSelection = nil
        revealNow(slide: true)
    }

    /// Everything the caret's line is to show, at once. With `slide`, the markers that were not
    /// shown open from no room to theirs.
    package func revealNow(slide: Bool = false) {
        stopCalm()
        let reveal = lineToReveal()
        setReveal(reveal?.line, inlines: reveal?.inlines, slide: slide)
    }

    private func stopCalm() {
        calmWork?.cancel()
        calmWork = nil
        calmSelection = nil
    }

    private var slideTimer: Timer?
    private var slideStart: CFTimeInterval = 0
    private var slideLine: NSRange?

    /// The markers just shown open over `slideSeconds`: each takes a growing part of its room, and
    /// is drawn fading in. No slide with Reduce Motion, nor for a marker that is not plain ASCII.
    private func startSlide(_ characters: [Int], on line: NSRange) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !characters.isEmpty,
              let storage = textStorage, let layoutManager else { return }
        let text = storage.string as NSString
        let folds = Set(typesetting.folded.map(\.location))
        var widths: [Int: CGFloat] = [:]
        for index in characters {
            guard index < storage.length, text.character(at: index) < 0x80 else { return }
            let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont ?? Theme.font
            widths[index] = folds.contains(index) ? Typesetting.ellipsisWidth(font)
                : storage.attributedSubstring(from: NSRange(location: index, length: 1)).size().width
        }
        typesetting.opening = widths
        typesetting.openProgress = 0
        slideLine = line
        layoutManager.invalidateGlyphs(forCharacterRange: line, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        slideStart = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.slideStep() }
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    private func slideStep() {
        let elapsed = (CACurrentMediaTime() - slideStart) / Self.slideSeconds
        guard elapsed < 1, let line = slideLine, let layoutManager else { return stopSlide() }
        // Fast at first, gentle at the end.
        typesetting.openProgress = 1 - pow(1 - elapsed, 3)
        layoutManager.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        needsDisplay = true
    }

    /// The slide is over, or cut short: the markers it opened are drawn as glyphs, in their full room.
    package func stopSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        guard !typesetting.opening.isEmpty else { return }
        typesetting.opening = [:]
        typesetting.openProgress = 1
        if let line = slideLine, let layoutManager, let storage = textStorage, NSMaxRange(line) <= storage.length {
            layoutManager.invalidateGlyphs(forCharacterRange: line, changeInLength: 0, actualCharacterRange: nil)
            layoutManager.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        }
        slideLine = nil
        needsDisplay = true
    }

    private func setReveal(_ line: NSRange?, inlines: [TextContent.RevealedInline]? = nil, slide: Bool = false) {
        let old = typesetting.revealed
        let oldMarkers = typesetting.inlineMarkers, oldFolded = typesetting.folded
        let markers = inlines.map { $0.flatMap(\.markers) }
        let folded = inlines?.compactMap(\.folded) ?? []
        let typedBox = line.flatMap { line in textStorage.flatMap { Typesetting.typedBox(on: line, selection: selectedRange(), in: $0) } }
        shownInlines = inlines?.map(\.range)
        revealedInlines = inlines
        guard old != line || oldMarkers != markers || typesetting.folded != folded || typesetting.typedBox != typedBox else { return }
        stopSlide()
        typesetting.revealed = line
        typesetting.typedBox = typedBox
        typesetting.inlineMarkers = markers
        typesetting.folded = folded
        guard let layoutManager, let storage = textStorage else { return }
        for range in old == line ? [line] : [old, line] {
            guard let range, range.location < storage.length else { continue }
            let clamped = NSRange(location: range.location, length: min(range.length, storage.length - range.location))
            // A line without markers looks the same revealed or not, but for what is drawn as a
            // shape, which needs only drawing again. The `---` row of a grid changes height.
            var hasMarkers = false
            storage.enumerateAttribute(.plainStyle, in: clamped, options: []) { value, _, stop in
                if !Style.of(value).intersection([.marker, .fence]).isEmpty {
                    hasMarkers = true
                    stop.pointee = true
                }
            }
            storage.enumerateAttribute(.plainGrid, in: clamped, options: []) { value, _, stop in
                if (value as? NSNumber)?.intValue == TableLayout.gridRule {
                    hasMarkers = true
                    stop.pointee = true
                }
            }
            if content?.diagrams.contains(where: { NSIntersectionRange($0.range, clamped).length > 0 }) == true { hasMarkers = true }
            guard hasMarkers else { continue }
            layoutManager.invalidateGlyphs(forCharacterRange: clamped, changeInLength: 0, actualCharacterRange: nil)
            layoutManager.invalidateLayout(forCharacterRange: clamped, actualCharacterRange: nil)
        }
        // A row of a table is measured as drawn: what it shows changes where its pipes go.
        if old != line || oldMarkers != markers || oldFolded != folded { content?.revealChanged(from: old, to: line) }
        needsDisplay = true
        // The source of a drawing may wrap onto rows below the window: scroll only enough to show the
        // caret. Not under a pressed pointer.
        if old != line, !mouseIsDown, holdsEmbed(line), let line {
            let at = min(selectedRange().location, storage.length - 1)
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: at), effectiveRange: nil)
            scrollToVisible(used.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y))
        }
        // What opens: the markers the same line did not show before, the `…` of a folded address too.
        // Not in a table: its columns are lined up for the markers' full room, at once.
        guard slide, let line, old == line, let markers, let oldMarkers, content?.isInTable(line.location) != true else { return }
        var opening = folded.map(\.location).filter { !oldFolded.map(\.location).contains($0) }
        for range in markers {
            for index in range.location..<NSMaxRange(range) where !oldMarkers.contains(where: { NSLocationInRange(index, $0) }) {
                opening.append(index)
            }
        }
        startSlide(opening, on: line)
    }

    package override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges.map { NSValue(range: outsideFoldedNotes($0.rangeValue)) }, affinity: affinity, stillSelecting: stillSelecting)
        changeMarks?.selectionChanged()
        conflictBoxes?.release()
        mention?.refresh()
        slash?.refresh()
        // What is revealed never changes while the mouse button is down, nor on a row ↑ or ↓ steps over.
        if !mouseIsDown && !stillSelecting && !isStepping {
            updateReveal()
            followContents()
        }
    }

    package override func keyDown(with event: NSEvent) {
        // ↩ ⌫ ↑ ↓ on the card of a change, while it has the keys: see ChangeReview.swift.
        if changeMarks?.cardKey(event) == true { return }
        isArmed = true
        noteMarks.dismiss()
        // A conflict's box gone to or clicked takes ↩ and ⌥↩; any other key gives them back.
        if conflictBoxes?.key(event) == true { return }
        super.keyDown(with: event)
        updateReveal()
    }

    /// What a terminal pane does in place of `keyDown`: its keys come as bytes, not as events. See
    /// PaneSession.swift in Plain.
    package func driven(_ action: () -> Void) {
        isArmed = true
        noteMarks.dismiss()
        action()
        updateReveal()
    }

    /// → and ← move one source character per press. The text system skips what it does not
    /// draw, and next to hidden markers it may land anywhere, so a move onto, over or past hidden
    /// markers goes one source character from where the caret was, and the markers may then show.
    package override func moveRight(_ sender: Any?) { stepOneCharacter(forward: true) { super.moveRight(sender) } }
    package override func moveLeft(_ sender: Any?) { stepOneCharacter(forward: false) { super.moveLeft(sender) } }

    private func stepOneCharacter(forward: Bool, _ move: () -> Void) {
        let before = selectedRange()
        guard before.length == 0, let storage = textStorage, before.location <= storage.length else { return move() }
        let text = storage.string as NSString
        // What is drawn before the move: the move itself changes what is revealed.
        let revealed = typesetting.revealed, inlineMarkers = typesetting.inlineMarkers
        func hidden(_ index: Int) -> Bool {
            guard index >= 0, index < storage.length else { return false }
            let style = Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil))
            return style.isHidden && !Typesetting.shows(index, style, revealed, inlineMarkers)
        }
        let step: Int
        if forward {
            guard before.location < storage.length else { return move() }
            step = NSMaxRange(text.rangeOfComposedCharacterSequence(at: before.location))
        } else {
            guard before.location > 0 else { return move() }
            step = text.rangeOfComposedCharacterSequence(at: before.location - 1).location
        }
        // Next to hidden characters, before the move or after it: one character, without the text system.
        let beyond = forward ? step : step - 1
        guard hidden(before.location - 1) || hidden(before.location) || hidden(beyond) else {
            move()
            // Past hidden characters the text system did not draw: back to one character from where it was.
            let after = selectedRange()
            guard after.length == 0, forward ? after.location > step : after.location < step else { return }
            let skipped = forward ? step..<after.location : after.location..<step
            if skipped.allSatisfy(hidden) { setSelectedRange(NSRange(location: step, length: 0)) }
            return
        }
        setSelectedRange(NSRange(location: step, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// ↑ and ↓ stop on the marker of a table of contents, or a note on a block, next to the caret's
    /// line. Off the caret's line it takes no room, so the text system's move steps over it.
    package override func moveUp(_ sender: Any?) {
        stepOverRule { moveOntoContentsMarker(up: true) { super.moveUp(sender) } }
    }
    package override func moveDown(_ sender: Any?) {
        stepOverRule { moveOntoContentsMarker(up: false) { super.moveDown(sender) } }
    }

    /// ↑ and ↓ step over the `---` row of a grid, a thin line there: shown as its source, it would
    /// push the text under it down and back (22 Dec 2026). A click on it still shows it.
    private func stepOverRule(_ move: () -> Void) {
        let before = selectedRange()
        isStepping = true
        move()
        if before.length == 0, isOnRule { move() }
        isStepping = false
        updateReveal()
        followContents()
    }

    private var isStepping = false

    private var isOnRule: Bool {
        let caret = selectedRange()
        guard caret.length == 0, let storage = textStorage, caret.location < storage.length else { return false }
        return (storage.attribute(.plainGrid, at: caret.location, effectiveRange: nil) as? NSNumber)?.intValue == TableLayout.gridRule
    }

    private func moveOntoContentsMarker(up: Bool, _ move: () -> Void) {
        let before = selectedRange()
        move()
        let after = selectedRange()
        guard before.length == 0, after.length == 0, let storage = textStorage else { return }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: min(before.location, text.length), length: 0))
        let neighbour = up ? line.location - 1 : NSMaxRange(line)
        guard neighbour >= 0, neighbour < text.length else { return }
        let next = text.lineRange(for: NSRange(location: neighbour, length: 0))
        // Only when the move went past it.
        guard up ? after.location < next.location : after.location >= NSMaxRange(next) else { return }
        var isMarker = false
        storage.enumerateAttribute(.plainStyle, in: next, options: []) { value, _, stop in
            if !Style.of(value).intersection([.tocMarker, .blockNote]).isEmpty {
                isMarker = true
                stop.pointee = true
            }
        }
        guard isMarker else { return }
        var contentsEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: next)
        setSelectedRange(NSRange(location: min(next.location + before.location - line.location, contentsEnd), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// The drawing under the last single click, if any, and what was revealed then: see `mouseDown`.
    private var firstPressDiagram: DiagramShape?
    private var revealAtPress: (line: NSRange?, inlines: [TextContent.RevealedInline]?)?

    /// The caret goes into the source of an embed, at the end of one part of it (its title, its
    /// path) or at its end, and its line shows.
    private func editSource(of shape: DiagramShape, at part: KeyPath<DiagramShape, NSRange?>) {
        // Where it is now: in a large text, styling may not have caught up with the last key.
        content?.restyleNow()
        let now = content?.diagrams.first { $0.range.location == shape.range.location } ?? shape
        let caret = now[keyPath: part].map { now.range.location + NSMaxRange($0) } ?? NSMaxRange(now.range)
        isArmed = true
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: min(caret, textStorage?.length ?? 0), length: 0))
        updateReveal()
    }

    private func holdsEmbed(_ line: NSRange?) -> Bool {
        guard let line else { return false }
        return content?.diagrams.contains { NSIntersectionRange($0.range, line).length > 0 } == true
    }

    package override func mouseDown(with event: NSEvent) {
        // The first click of a double click on a drawing reveals its source, which may wrap and move
        // the drawing down: the second click opens the drawing the first one was on, if any.
        let onDrawing = diagrams.shape(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 1 {
            firstPressDiagram = onDrawing
            revealAtPress = (typesetting.revealed, revealedInlines)
        }
        if conflictBoxes?.click(at: convert(event.locationInWindow, from: nil)) == true { return }
        if let pressed = copyButton(at: convert(event.locationInWindow, from: nil)).flatMap({ copyButtonRect(for: $0) }) {
            trackCopyButton(pressed)
            return
        }
        if clickTaskBox(event) { return }
        if changeMarks?.click(at: convert(event.locationInWindow, from: nil)) == true { return }
        // A review bar the click closed goes once the click is done, wherever it lands (a note, a
        // link, the text): the text then moves, but not under the pointer.
        defer { changeMarks?.clickDone() }
        // The Open pill of a picture or the button of a block opens the file. A caption takes the
        // caret to its title in the source, a block to the path, to be fixed.
        if event.clickCount == 1, let hit = diagrams.hit(at: convert(event.locationInWindow, from: nil)) {
            let plain = event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
            switch hit {
            case .open(let shape):
                diagrams.hover(at: nil)
                if let openLink { openLink(shape.destination) } else { NSSound.beep() }
                return
            case .play(let shape):
                // The movie plays where its poster is. The caret and what is revealed stay.
                return diagrams.play(shape)
            case .caption(let shape) where plain:
                return editSource(of: shape, at: \.title)
            case .block(let shape) where plain:
                return editSource(of: shape, at: \.path)
            default: break
            }
        }
        if event.modifierFlags.contains(.command) || event.clickCount == 2, let openLink,
           let shape = event.clickCount == 2 ? firstPressDiagram : onDrawing {
            openLink(shape.destination)
            return
        }
        if noteMarks.click(at: convert(event.locationInWindow, from: nil)) { return }
        // A note shown as its comment, the caret next to it: one click opens it too, not its source.
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let hit = revealedNote(at: convert(event.locationInWindow, from: nil)) {
            editNote(hit.note, at: hit.rect)
            return
        }
        if event.modifierFlags.contains(.command), event.clickCount == 1,
           let destination = link(at: convert(event.locationInWindow, from: nil)) {
            // `#part`: a heading of this text. Any other link is the host's to open.
            if openInPageLink(destination) { return }
            if let openLink {
                openLink(destination)
                return
            }
        }
        select(with: event)
    }

    /// A click in a terminal pane: a row of a list, a choice of a conflict, a copy button, a task's box, a
    /// note, or the text. What else a click opens in the app (a movie, the card of a change, a link) stays shut there.
    /// `onBox`: it is on a task's box, and ticks it. The event does not say every key held there.
    package func paneMouseDown(with event: NSEvent, onBox: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        if let table = [slash?.list.table, mention?.list.table].compactMap({ $0 }).first(where: { $0.visibleRect.contains($0.convert(event.locationInWindow, from: nil)) }) {
            return table.mouseDown(with: event)
        }
        if event.clickCount == 1 { revealAtPress = (typesetting.revealed, revealedInlines) }
        if conflictBoxes?.click(at: point) == true { return }
        if let pressed = copyButton(at: point).flatMap({ copyButtonRect(for: $0) }) { return trackCopyButton(pressed) }
        if onBox, clickTaskBox(event) { return }
        if event.clickCount == 1, !event.modifierFlags.contains(.shift) {
            if noteMarks.click(at: point) { return }
            if let hit = revealedNote(at: point) { return editNote(hit.note, at: hit.rect) }
        }
        select(with: event)
    }

    /// The caret goes where the click is, or a drag, a double or a triple click selects.
    private func select(with event: NSEvent) {
        isArmed = true
        mouseIsDown = true
        // A second click aims at the word as it was drawn at the first click, before its line
        // was revealed and moved under the pointer. The wrapped source of a drawing that was
        // revealed then is revealed again: hidden, its rows would go from under the pointer, and
        // so would the text under its drawing. One the first click revealed stays: hidden, it is empty.
        if event.clickCount > 1 {
            if let before = revealAtPress, holdsEmbed(before.line) {
                setReveal(before.line, inlines: before.inlines)
            } else if !holdsEmbed(typesetting.revealed) {
                setReveal(nil)
            }
        }
        super.mouseDown(with: event) // returns when the button is released
        mouseIsDown = false
        if event.clickCount == 2 { selectWordWithoutMarkers() }
        updateReveal()
    }

    /// A triple click in a cell of a table selects the text of that cell, not its whole row.
    /// A selection across cells or rows, and any other paragraph, are the text system's.
    package override func selectionRange(forProposedRange proposedCharRange: NSRange,
                                         granularity: NSSelectionGranularity) -> NSRange {
        if granularity == .selectByParagraph, let cell = content?.tableCell(around: proposedCharRange) { return cell }
        return super.selectionRange(forProposedRange: proposedCharRange, granularity: granularity)
    }

    /// A double click selects a word. The text system counts hidden markers next to the word
    /// as part of its last letter, so `**word**` would come out as `word**`. The markers at
    /// both ends are taken off the selection.
    private func selectWordWithoutMarkers() {
        guard let storage = textStorage else { return }
        var range = selectedRange()
        func isMarker(_ index: Int) -> Bool {
            index < storage.length && Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).contains(.marker)
        }
        while range.length > 0, isMarker(NSMaxRange(range) - 1) { range.length -= 1 }
        while range.length > 0, isMarker(range.location) {
            range.location += 1
            range.length -= 1
        }
        if range.length > 0, range != selectedRange() { setSelectedRange(range) }
    }

    package override func performFindPanelAction(_ sender: Any?) {
        isArmed = true
        super.performFindPanelAction(sender)
    }

    package override func performTextFinderAction(_ sender: Any?) {
        isArmed = true
        super.performTextFinderAction(sender)
    }

    // MARK: Links

    /// The link drawn under a point of the view, if the point is on one of its characters.
    func link(at point: NSPoint) -> String? {
        guard let layoutManager, let textContainer, let content else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        // The form a wrapped table row answers: see `EditorLayoutManager.tableHit`.
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
                .contains(inContainer) else { return nil }
        return content.link(at: layoutManager.characterIndexForGlyph(at: glyph))
    }

    // MARK: Copy buttons

    package func textWithoutNotes() -> String {
        let selection = selectedRange()
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: (string as NSString).length)
        let clean = content?.isYAML == false ? NoteEdit.withoutNotes(in: string, selection: range) : nil
        return clean ?? (string as NSString).substring(with: range)
    }

    @objc package func copyWithoutNotes(_ sender: Any?) {
        let text = textWithoutNotes()
        copyBoard.clearContents()
        copyBoard.setString(text, forType: .string)
    }

    /// Where the copy commands put text. The checks give them a pasteboard of their own.
    package var copyBoard = NSPasteboard.general
    /// The block whose button the pointer is over, and the one just copied, by where each starts.
    private var hoveredCopy: Int?
    /// The pointer is over the review bar of a change: an arrow there, never the I-beam.
    private var pointerOnCard = false
    package private(set) var copiedCopy: Int?
    private var copiedReset: DispatchWorkItem?

    /// Where a code block's copy button is, in the view's coordinates: at the right end of the
    /// block's band, level with its first line of code. Nil for a block with nothing to copy.
    package func copyButtonRect(for block: CodeShape) -> NSRect? {
        guard block.hasCode, let layoutManager, let textContainer, let storage = textStorage,
              block.range.location < storage.length else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: block.range.location)
        let first = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        // On the first line of the block: its fence line, which shows the language left of it, or its first line of code.
        let top = first.minY
        let right = textContainerOrigin.x + first.maxX - textContainer.lineFragmentPadding - CopyButton.margin
        return NSRect(x: right - CopyButton.side, y: textContainerOrigin.y + top + (Theme.lineHeight - CopyButton.side) / 2,
                      width: CopyButton.side, height: CopyButton.side)
    }

    /// The code block whose copy button is under a point of the view, if any.
    package func copyButton(at point: NSPoint) -> CodeShape? {
        guard let content, !content.codeBlocks.isEmpty, let layoutManager, let textContainer else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
              let block = content.codeBlock(at: layoutManager.characterIndexForGlyph(at: glyph)),
              let rect = copyButtonRect(for: block), rect.contains(point) else { return nil }
        return block
    }

    /// Like a button: the code is copied when the mouse button is released over the button it was
    /// pressed on, not over another one.
    private func trackCopyButton(_ pressed: NSRect) {
        guard let point = release(over: pressed) else { return }
        // The code as it is now: in a large text, styling may not have caught up with the last key.
        content?.restyleNow()
        guard let block = copyButton(at: point) else { return }
        copyBoard.clearContents()
        copyBoard.setString(block.copied, forType: .string)
        copiedReset?.cancel()
        let old = copiedCopy
        copiedCopy = block.range.location
        redrawCopyButton(at: old)
        redrawCopyButton(at: copiedCopy)
        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let old = self.copiedCopy
            self.copiedCopy = nil
            self.redrawCopyButton(at: old)
        }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + CopyButton.tickSeconds, execute: reset)
    }

    /// Waits for the mouse button to be released. Where, when it is over what was pressed.
    private func release(over pressed: NSRect) -> NSPoint? {
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            let point = convert(next.locationInWindow, from: nil)
            return pressed.contains(point) ? point : nil
        }
        return nil
    }

    private func redrawCopyButton(at start: Int?) {
        guard let start, let block = content?.codeBlock(at: start), let rect = copyButtonRect(for: block) else { return }
        setNeedsDisplay(rect)
    }

    // MARK: Task boxes

    /// The task whose drawn box is under a point of the view, if any: where the character between its
    /// `[` and its `]` is, and where a click ticks it, a little around the box but inside its line. A box
    /// shown as typed is text, and so is every box where the text cannot be edited.
    package func taskBox(at point: NSPoint) -> (mark: Int, rect: NSRect)? {
        guard isEditable, !hasMarkedText(), let layoutManager, let textContainer, let storage = textStorage else { return nil }
        let origin = textContainerOrigin
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        // A line has one box at most, on the first of the rows it wraps on.
        var row = NSRange()
        let top = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &row).minY + origin.y
        guard let box = Typesetting.taskBox(in: layoutManager.characterRange(forGlyphRange: row, actualGlyphRange: nil), of: storage),
              box != typesetting.typedBox else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: box, actualCharacterRange: nil)
        let drawn = Shapes.boxRect(over: layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: origin.x, dy: origin.y),
                                   lineTop: top)
        let room = Theme.scaled(4)
        let rect = drawn.insetBy(dx: -room, dy: -room)
            .intersection(NSRect(x: drawn.minX - room, y: top, width: drawn.width + 2 * room, height: Theme.lineHeight))
        return rect.contains(point) ? (NSMaxRange(box) - 2, rect) : nil
    }

    /// A click on a task's box ticks the task, or unticks it, when the mouse button is released over the
    /// box it was pressed on. True when it was pressed on one. With a key held, the click is the text's.
    private func clickTaskBox(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let pressed = taskBox(at: convert(event.locationInWindow, from: nil)) else { return false }
        guard let point = release(over: pressed.rect) else { return true }
        // The boxes as they are now, as for a copy button.
        content?.restyleNow()
        guard let mark = taskBox(at: point)?.mark, mark == pressed.mark, let text = textStorage?.string else { return true }
        // A review bar goes, as with any click in the text, and not from under the pointer.
        changeMarks?.clickedText(at: point)
        tick(mark, FormatEdit.tick((text as NSString).character(at: mark) == 32))
        changeMarks?.clickDone(on: mark)
        return true
    }

    /// True while a box is ticked: what is revealed stays as it is.
    private var isTicking = false

    /// Writes what a task's box holds. The caret, the selection, what is revealed and the scroll stay. An
    /// undo or a redo comes here too, or the text system would put the caret on the box.
    private func tick(_ mark: Int, _ text: String) {
        let range = NSRange(location: mark, length: 1)
        guard let storage = textStorage, mark < storage.length else { return }
        let previous = (storage.string as NSString).substring(with: range), selection = selectedRanges, undo = undoManager
        let top = changeMarks?.topOfWindow()
        breakUndoCoalescing()
        undo?.disableUndoRegistration()
        isTicking = true
        let allowed = shouldChangeText(in: range, replacementString: text)
        if allowed {
            storage.replaceCharacters(in: range, with: text)
            didChangeText()
            // In a large text, styles come later, and the next click must find the whole box.
            content?.restyleNow()
        }
        isTicking = false
        undo?.enableUndoRegistration()
        guard allowed else { return }
        if selectedRanges != selection { selectedRanges = selection }
        // Far down a large text, the text system works out again how high what is above is.
        if let top { changeMarks?.scroll(top: top) }
        undo?.registerUndo(withTarget: self) {
            $0.tick(mark, previous)
            $0.scrollRangeToVisible(range)
        }
        undo?.setActionName("Tick Task")
    }

    /// The pointer is over a task's box: an arrow there, as over a copy button.
    private var pointerOnBox = false

    package override func mouseMoved(with event: NSEvent) {
        let block = copyButton(at: convert(event.locationInWindow, from: nil))
        let wasOnButton = hoveredCopy != nil
        if block?.range.location != hoveredCopy {
            let old = hoveredCopy
            hoveredCopy = block?.range.location
            redrawCopyButton(at: old)
            redrawCopyButton(at: hoveredCopy)
        }
        let wasOnMark = changeMarks?.isHovering == true || noteMarks.hovered != nil || pointerOnCard || pointerOnBox
        pointerOnBox = taskBox(at: convert(event.locationInWindow, from: nil)) != nil
        // The review bar is a view in the text: the text's own pointer would win over it.
        let card = changeMarks?.cardCursor(at: convert(event.locationInWindow, from: nil))
        pointerOnCard = card != nil
        if let card {
            _ = changeMarks?.hover(at: nil)
            _ = noteMarks.hover(at: nil)
            diagrams.hover(at: nil)
            card.set()
        } else if block != nil || pointerOnBox || conflictBoxes?.contains(convert(event.locationInWindow, from: nil)) == true {
            _ = noteMarks.hover(at: nil)
            diagrams.hover(at: nil)
            NSCursor.arrow.set()
        } else if changeMarks?.hover(at: convert(event.locationInWindow, from: nil)) == true {
            _ = noteMarks.hover(at: nil)
            diagrams.hover(at: nil)
            NSCursor.pointingHand.set()
        } else if noteMarks.hover(at: convert(event.locationInWindow, from: nil)) {
            diagrams.hover(at: nil)
            NSCursor.arrow.set()
        } else if diagrams.hover(at: convert(event.locationInWindow, from: nil)) {
            NSCursor.arrow.set()
        } else {
            if wasOnButton || wasOnMark { NSCursor.iBeam.set() }
            super.mouseMoved(with: event)
        }
    }

    private var pointerCheckQueued = false

    /// What lies under a resting pointer changed: the review bar moved, opened or closed after Keep
    /// or Put back. The pointer takes the shape of what is there now, without waiting for the mouse
    /// to move.
    func pointerMayHaveChanged() {
        guard !pointerCheckQueued else { return }
        pointerCheckQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pointerCheckQueued = false
            guard NSApp.isActive, let window = self.window, window.isKeyWindow, let content = window.contentView else { return }
            let location = window.mouseLocationOutsideOfEventStream
            guard let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location),
                  hit === self || hit.isDescendant(of: self),
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            self.mouseMoved(with: event)
        }
    }

    package override func cursorUpdate(with event: NSEvent) {
        if let card = changeMarks?.cardCursor(at: convert(event.locationInWindow, from: nil)) { return card.set() }
        super.cursorUpdate(with: event)
    }

    package override func mouseExited(with event: NSEvent) {
        if let old = hoveredCopy {
            hoveredCopy = nil
            redrawCopyButton(at: old)
        }
        _ = changeMarks?.hover(at: nil)
        _ = noteMarks.hover(at: nil)
        diagrams.hover(at: nil)
        super.mouseExited(with: event)
    }

    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        diagrams.draw(in: dirtyRect)
        sentMarks?.drawMargin(in: dirtyRect)
        changeMarks?.drawMargin(in: dirtyRect)
        conflictBoxes?.draw(in: dirtyRect)
        noteMarks.drawBlockNotes(in: dirtyRect)
        if noteMarks.hasMargin { noteMarks.margin.scheduleLayout() }
        guard let content, !content.codeBlocks.isEmpty, let layoutManager, let textContainer else { return }
        // The blocks that start on a line being drawn, or on one just above: a button is near the
        // top of its block. Whole lines, without laying out more than is drawn.
        let lines = NSRect(x: 0, y: dirtyRect.minY - textContainerOrigin.y - 2 * Theme.lineHeight,
                           width: textContainer.size.width, height: dirtyRect.height + 2 * Theme.lineHeight)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: lines, in: textContainer)
        guard glyphs.length > 0 else { return }
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for block in content.codeBlocks(startingIn: characters) {
            guard let rect = copyButtonRect(for: block), rect.intersects(dirtyRect) else { continue }
            CopyButton.draw(in: rect, hovered: block.range.location == hoveredCopy, copied: block.range.location == copiedCopy,
                            clear: !drawsBackground)
        }
    }
}

// MARK: Format

extension EditorTextView {
    /// Where Link (⇧⌘K) reads an address. The checks give it a pasteboard of their own.
    package static var linkBoard = NSPasteboard.general

    /// A command of the Format menu: the item's tag says which.
    @objc func format(_ sender: NSMenuItem) {
        guard let command = FormatEdit.Command(rawValue: sender.tag) else { return }
        run(command)
    }

    /// A Format command, from the menu or from a key read before the menus: ⌥⌘1 to ⌥⌘6, ⌥⌘0,
    /// ⇧⌘7 and ⇧⌘8 go by the key's place, like ⌘1, so they are the same on every keyboard layout.
    /// Where it does not apply (Tick Task with no task, any command in YAML), it beeps.
    package func run(_ command: FormatEdit.Command) {
        guard isEditable, !hasMarkedText() else { return }
        guard content?.isYAML != true else { return NSSound.beep() }
        let clipboard = command == .link ? Self.linkBoard.string(forType: .string) : nil
        if command == .codeBlock { content?.restyleNow() }
        let blocks = command == .codeBlock ? content?.codeBlocks ?? [] : []
        guard let change = FormatEdit.edit(command, selection: selectedRange(), text: string as NSString, clipboard: clipboard,
                                           codeBlocks: blocks)
        else { return NSSound.beep() }
        apply(change)
    }

    /// Table > Line Up Columns.
    @objc func lineUpTable(_ sender: Any?) {
        guard let change = lineUpChange() else { return NSSound.beep() }
        apply(change)
    }

    private func lineUpChange() -> FormatEdit.Change? {
        guard isEditable, let context = tableContext() else { return nil }
        return FormatEdit.lineUp(selection: selectedRange(), text: context.text, tables: context.tables)
    }

    /// ⌘Return: the link at the caret opens, as a ⌘-click on it does. Anywhere on the line of a
    /// picture or drawing, its file opens, as its Open pill does.
    @objc func openLinkAtCaret(_ sender: Any?) {
        guard let destination = linkAtCaret() else { return NSSound.beep() }
        if openInPageLink(destination) { return }
        guard let openLink else { return NSSound.beep() }
        openLink(destination)
    }

    private func linkAtCaret() -> String? {
        guard let content else { return nil }
        let caret = selectedRange().location
        if let embed = content.embed(onLineAt: caret) { return embed.destination }
        return content.link(at: caret) ?? (caret > 0 ? content.link(at: caret - 1) : nil)
    }

    /// Makes a Format command's change the way typing does: one undo step of its own, the tab
    /// marked as edited, the text styled at once. Then the selection goes where the command says.
    func apply(_ change: FormatEdit.Change) {
        isArmed = true
        guard let storage = textStorage else { return }
        breakUndoCoalescing()
        guard shouldChangeText(in: change.range, replacementString: change.text) else { return }
        storage.replaceCharacters(in: change.range, with: change.text)
        applying = true
        didChangeText()
        applying = false
        breakUndoCoalescing()
        if storage.length <= TextContent.immediateLimit { content?.restyleNow() }
        setSelectedRange(change.selection)
        scrollRangeToVisible(selectedRange())
        countPendingLists()
    }
}

/// The view a Mac app drops in to show and edit Markdown the way Plain does: a scroll view, a
/// text view and the layout between them, on top of a text. Plain's own windows are this view,
/// and so is what it draws to a PNG with no window.
///
/// The text in the view is always the text it was given, as typed since: display changes only
/// attributes, never characters.
public final class PlainEditorView: NSScrollView {
    /// The font of the text, for every PlainKit view of the app at once, as View > Font in Plain.
    /// Code, front matter, HTML blocks, list and quote markers and table pipes stay in System Mono, but
    /// with a monospaced family, which they are in too.
    public enum Font: Hashable, Sendable {
        case systemMono, systemSans, systemSerif, systemRounded
        /// A font family of this Mac, by its name: "Georgia". System Mono where it is not installed.
        case family(String)

        package init(_ face: Theme.Face) {
            self = switch face {
            case .mono: .systemMono
            case .sans: .systemSans
            case .serif: .systemSerif
            case .rounded: .systemRounded
            case .family(let name): .family(name)
            }
        }

        package var face: Theme.Face {
            switch self {
            case .systemMono: .mono
            case .systemSans: .sans
            case .systemSerif: .serif
            case .systemRounded: .rounded
            case .family(let name): .family(name)
            }
        }
    }

    /// How the text is read. YAML is shown as typed, in the mono font, and Tab types two spaces;
    /// the Format and Table commands are off in it.
    public enum Mode: Sendable {
        case markdown, yaml
    }

    package let content: TextContent
    package let textView: EditorTextView
    package let layoutManager: EditorLayoutManager
    package let container: NSTextContainer
    /// The contents card, over the text at the top right. See Contents.swift.
    package private(set) var contentsCard: ContentsCard?

    /// An empty view, editable, in Markdown mode.
    public convenience init() {
        self.init(frame: .zero)
    }

    public override convenience init(frame frameRect: NSRect) {
        self.init(content: TextContent(), frame: frameRect)
        textView.ownUndo = UndoManager()
    }

    package init(content: TextContent, frame: NSRect) {
        self.content = content
        (layoutManager, container, textView) = Self.makeText(content: content, frame: frame)
        super.init(frame: frame)
        setUp()
    }

    public required init?(coder: NSCoder) {
        content = TextContent()
        (layoutManager, container, textView) = Self.makeText(content: content, frame: .zero)
        super.init(coder: coder)
        setUp()
        textView.ownUndo = UndoManager()
    }

    private static func makeText(content: TextContent, frame: NSRect) -> (EditorLayoutManager, NSTextContainer, EditorTextView) {
        let layoutManager = EditorLayoutManager()
        // In pieces until the view is in its scroll view, see `setUp`.
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.typesetter = TableTypesetter()
        // The delegate goes in first: glyphs made before it is set would never be hidden.
        let typesetting = Typesetting()
        layoutManager.delegate = typesetting
        // Less the room of the scroll bar, when it takes some: the width the text keeps in the scroll view.
        let size = NSScrollView.contentSize(forFrameSize: frame.size, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
                                            borderType: .noBorder, controlSize: .regular, scrollerStyle: NSScroller.preferredScrollerStyle)
        let container = ColumnContainer(size: NSSize(width: size.width, height: .greatestFiniteMagnitude))
        container.content = content
        container.showsNotesMargin = Notes.marginShown
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        content.storage.addLayoutManager(layoutManager)

        let textView = EditorTextView(frame: NSRect(origin: .zero, size: size), textContainer: container)
        textView.typesetting = typesetting
        textView.content = content
        content.view = textView
        textView.minSize = NSSize(width: 0, height: frame.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.configure()
        // After the margins are set: how far a table is lined up depends on the width a line can take.
        content.alignTables()
        return (layoutManager, container, textView)
    }

    private func setUp() {
        hasVerticalScroller = true
        hasHorizontalScroller = false
        borderType = .noBorder
        drawsBackground = true
        backgroundColor = Theme.page
        documentView = textView
        // A document is read before its view is made: laid out whole or in pieces by its length,
        // once the text view is where it scrolls.
        content.fitLayout()
        // Dragging the scroll bar, or a trackpad: the user scrolls.
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollBegan),
                                               name: NSScrollView.willStartLiveScrollNotification, object: self)
        let card = ContentsCard(editor: self)
        card.isHidden = true
        addSubview(card)
        contentsCard = card
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(contentsShownChanged),
                                               name: Contents.cardChanged, object: nil)
    }

    @objc private func clipScrolled() {
        contentsCard?.updateCurrent()
        layoutNoteSurfaces()
    }

    private func layoutNoteSurfaces() {
        if Notes.marginShown { textView.noteMarks.margin.scheduleLayout() }
        subviews.compactMap { $0 as? NoteDim }.forEach { $0.place() }
    }
    @objc private func contentsShownChanged() { contentsCard?.reload() }

    public override func tile() {
        super.tile()
        contentsCard?.place()
        layoutNoteSurfaces()
    }

    @objc private func liveScrollBegan() { textView.userScrolled() }

    /// A mouse wheel or a trackpad: the user scrolls.
    public override func scrollWheel(with event: NSEvent) {
        textView.userScrolled()
        super.scrollWheel(with: event)
    }

    // MARK: What a host app sets and reads

    /// The text, exactly as typed. Setting it shows a whole new text: nothing is revealed until the
    /// next click or key press, and the view's undo steps are forgotten, since they would edit the
    /// new text at the wrong places. Each view has undo steps of its own: Edit > Undo (`undo:`)
    /// undoes the typing of the view that has the keyboard, and setting the text of one view leaves
    /// the others and the window alone.
    public var text: String {
        get { content.snapshot() }
        set {
            content.load(newValue)
            textView.forgetUndo()
        }
    }

    /// Whether the text can be typed into, and the Format and Table commands work. True at first.
    /// Read only, the view still reveals markers on the caret's line, copies code and opens links.
    public var isEditable: Bool {
        get { textView.isEditable }
        set { textView.isEditable = newValue }
    }

    /// Markdown at first. Changing it draws the same text again in the new mode.
    public var mode: Mode {
        get { content.isYAML ? .yaml : .markdown }
        set {
            guard newValue != mode else { return }
            content.isYAML = newValue == .yaml
            content.load(content.snapshot(), hasBOM: content.hasBOM)
        }
    }

    /// System Mono at first. It applies to every PlainKit view of the app, open now or made later.
    /// Only attributes change: no text, no undo step.
    public static var font: Font {
        get { Font(Theme.face) }
        set {
            let before = Theme.face
            Theme.use(newValue.face)
            guard Theme.face != before else { return }
            TextContent.forEachLive { $0.faceChanged() }
        }
    }

    /// The colours of every PlainKit view of the app at once. Nil is Plain's own look. Only what is drawn
    /// changes: nothing is styled or laid out again, so the text, the selection and the place stay as they are.
    package static var theme: ThemeFile? {
        get { Theme.theme }
        set {
            guard newValue != Theme.theme else { return }
            Theme.use(newValue)
            TextContent.forEachLive { content in
                guard let view = content.view else { return }
                view.setColors()
                view.enclosingScrollView?.backgroundColor = Theme.page
            }
        }
    }

    /// The size of the text in points, 13 at first, for every PlainKit view of the app at once, as
    /// View > Bigger and Smaller in Plain. The line height, the room around headings, code and table
    /// rows, and the column (80 characters) follow it. Only attributes change: no text, no undo step.
    public static var fontSize: CGFloat {
        get { Theme.fontSize }
        set {
            guard newValue != Theme.fontSize, newValue >= 6, newValue <= 72 else { return }
            Theme.use(size: newValue)
            TextContent.forEachLive { $0.faceChanged() }
        }
    }

    /// Called after each change of the text made in the view: typing, pasting, a Format or Table
    /// command, undo and redo. Not when the host sets `text`. Read `text` for the new text.
    public var onTextChange: (() -> Void)? {
        get { textView.textChanged }
        set { textView.textChanged = newValue }
    }

    /// Called with the destination of a link, as written in the text, on a ⌘-click on it or on
    /// Format > Open Link (⌘Return). The host decides what opens. Without it, links do not open.
    public var onLinkClick: ((String) -> Void)? {
        get { textView.openLink }
        set { textView.openLink = newValue }
    }

    /// The file the view shows, if the host has one. Typing `@` lists the Markdown files near it
    /// (its folder and below, or its whole git repository) and the link a pick writes is relative
    /// to its folder. Nil, as for a file never saved: `@` says there is nothing to mention yet.
    /// Plain sets it for each tab, and again when the file moves.
    public var documentURL: URL? {
        didSet { if documentURL != oldValue { diagramsChanged() } }
    }

    /// Gives the bytes of a local image or Excalidraw file named in the text. PlainKit draws it
    /// under its line. The host reads the file; nil says it was not found.
    public var onDiagram: ((String) -> Data?)? {
        get { textView.diagrams.source }
        set {
            textView.diagrams.source = newValue
            diagramsChanged()
        }
    }

    /// The same as `onDiagram`, with the reason when there are no bytes: missing, no access,
    /// unreadable, or too large to read. PlainKit says it in the file's place. When both are set,
    /// this one is asked. A movie (`.mov`, `.mp4`, `.m4v`) is given as its file, `.movie(url)`, not
    /// as bytes: PlainKit makes its poster and plays it from there.
    public var onEmbed: ((String) -> EmbedFile)? {
        get { textView.diagrams.lookup }
        set {
            textView.diagrams.lookup = newValue
            diagramsChanged()
        }
    }

    /// What opening the file of a picture or drawing is called, for its Open pill and button:
    /// "Open in Preview", "Show in Finder". Nil when nothing opens it. Without this, "Open" when
    /// `onLinkClick` is set. The click itself goes to `onLinkClick`.
    public var onEmbedOpenTitle: ((String) -> String?)? {
        get { textView.diagrams.openTitle }
        set {
            textView.diagrams.openTitle = newValue
            diagramsChanged()
        }
    }

    /// The image or drawing files changed: `onEmbed` or `onDiagram` is asked again for each of them.
    public func diagramsChanged() { textView.diagrams.reload() }

    /// Where the caret is drawn, in the text view's coordinates, or would be at another place.
    package func caretRect(at index: Int? = nil) -> NSRect {
        let location = index ?? textView.selectedRange().location
        let length = layoutManager.textStorage?.length ?? 0
        var rect: NSRect
        if length == 0 || (location >= length && layoutManager.extraLineFragmentTextContainer != nil) {
            rect = layoutManager.extraLineFragmentRect
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(location, length - 1))
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            var point = layoutManager.location(forGlyphAt: glyph)
            if location >= length {
                point.x += layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).width
            }
            rect = NSRect(x: line.minX + point.x, y: line.minY, width: 1, height: line.height)
            // In a wrapped table row, the text's own height: the line of its line ending reaches
            // the row's bottom.
            let text = content.storage.string as NSString
            // So does the line above a drawing.
            let overDrawing = content.diagrams.contains { $0.range.location <= location && location <= NSMaxRange($0.range) }
            if overDrawing || content.hasWrappedRows,
               overDrawing || content.wrappedRow(at: text.lineRange(for: NSRange(location: min(location, length - 1), length: 0)).location) != nil {
                let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                rect = NSRect(x: line.minX + point.x, y: used.minY, width: 1, height: used.height)
            }
        }
        return rect.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }
}

#endif
