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

    package override func didChangeText() {
        super.didChangeText()
        noteMarks.dismiss()
        mention?.refresh()
        slash?.refresh()
        textChanged?()
        followContents()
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

    /// Counts scrolls by the user: wheel, trackpad, scroll bar, keys (Page Down, Home, End, ⌘↑, ⌘↓),
    /// and Jump to Selection. Layout changes do not count. Restoring the scroll position after layout
    /// leaves these scrolls alone (see `ChangeMarks`).
    package private(set) var userScrolls = 0

    func userScrolled() {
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
        backgroundColor = .textBackgroundColor
        insertionPointColor = .textColor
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
        if !listKey(.deleteBackward) { super.deleteBackward(sender) }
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

    package override func validateMenuItem(_ item: NSMenuItem) -> Bool {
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
        if item.action == #selector(toggleContents(_:)) {
            item.title = Contents.cardShown ? "Hide Contents" : "Show Contents"
            return true
        }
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
            didChangeText()
            breakUndoCoalescing()
            if storage.length <= TextContent.immediateLimit { content?.restyleNow() }
        }
        setSelectedRange(NSRange(location: change.caret, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// The width a line of a table can take, from the left edge of the column to the right margin
    /// of the window, or nil before the view has a size.
    var lineWidth: CGFloat? {
        guard let container = textContainer, container.size.width > 0 else { return nil }
        return container.size.width - 2 * container.lineFragmentPadding - ((container as? ColumnContainer)?.columnLeft ?? 0)
    }

    private var alignedWidth: CGFloat?

    /// Tables are lined up for the width of the window. When that changes, they are lined up again.
    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let width = lineWidth, width != alignedWidth else { return }
        alignedWidth = width
        // Not from inside the resize itself: the text system may be in the middle of laying out.
        DispatchQueue.main.async { [weak self] in self?.content?.alignTables() }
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
        Commands.closePalette(of: self)
        mention?.close()
        slash?.close()
    }

    /// Called while the storage is still processing an edit, before layout sees it:
    /// the edited line is the revealed one, all its markers, so no stale range ever hides a typed
    /// character. Once the text is styled again, only those for the caret stay.
    func contentDidEdit(_ editedRange: NSRange) {
        mention?.edited(editedRange, newLength: textStorage?.length ?? 0)
        slash?.edited(editedRange, newLength: textStorage?.length ?? 0)
        Commands.closePalette(of: self)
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
        guard isArmed, let storage = textStorage else { return }
        let text = storage.string as NSString
        let location = min(editedRange.location, text.length)
        let length = min(editedRange.length, text.length - location)
        stopCalm()
        stopSlide()
        typesetting.revealed = text.paragraphRange(for: NSRange(location: location, length: length))
        typesetting.inlineMarkers = nil
        typesetting.folded = []
        // The box is drawn again from the new styles, once the text is styled.
        typesetting.typedBox = nil
        shownInlines = nil
    }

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
        let current: [NSRange]? = typesetting.revealed == reveal.line ? shownInlines : []
        let kept = current.map { shown in wanted.filter { shown.contains($0.range) } } ?? wanted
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
        guard old != line || oldMarkers != markers || typesetting.folded != folded || typesetting.typedBox != typedBox else { return }
        stopSlide()
        typesetting.revealed = line
        typesetting.typedBox = typedBox
        typesetting.inlineMarkers = markers
        typesetting.folded = folded
        shownInlines = inlines?.map(\.range)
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
        if old != line { content?.revealChanged(from: old, to: line) }
        needsDisplay = true
        // What opens: the markers the same line did not show before, the `…` of a folded address too.
        guard slide, let line, old == line, let markers, let oldMarkers else { return }
        var opening = folded.map(\.location).filter { !oldFolded.map(\.location).contains($0) }
        for range in markers {
            for index in range.location..<NSMaxRange(range) where !oldMarkers.contains(where: { NSLocationInRange(index, $0) }) {
                opening.append(index)
            }
        }
        startSlide(opening, on: line)
    }

    package override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        changeMarks?.selectionChanged()
        conflictBoxes?.release()
        mention?.refresh()
        slash?.refresh()
        // What is revealed never changes while the mouse button is down.
        if !mouseIsDown && !stillSelecting {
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
    package override func moveUp(_ sender: Any?) { moveOntoContentsMarker(up: true) { super.moveUp(sender) } }
    package override func moveDown(_ sender: Any?) { moveOntoContentsMarker(up: false) { super.moveDown(sender) } }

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

    package override func mouseDown(with event: NSEvent) {
        if conflictBoxes?.click(at: convert(event.locationInWindow, from: nil)) == true { return }
        if let pressed = copyButton(at: convert(event.locationInWindow, from: nil)).flatMap({ copyButtonRect(for: $0) }) {
            trackCopyButton(pressed)
            return
        }
        if changeMarks?.click(at: convert(event.locationInWindow, from: nil)) == true { return }
        // A review bar the click closed goes once the click is done, wherever it lands (a note, a
        // link, the text): the text then moves, but not under the pointer.
        defer { changeMarks?.clickDone() }
        if event.modifierFlags.contains(.command) || event.clickCount == 2, let openLink,
           let shape = diagrams.shape(at: convert(event.locationInWindow, from: nil)) {
            openLink(shape.destination)
            return
        }
        if noteMarks.click(at: convert(event.locationInWindow, from: nil)) { return }
        if event.modifierFlags.contains(.command), event.clickCount == 1,
           let destination = link(at: convert(event.locationInWindow, from: nil)) {
            // `#part`: a heading of this text. Any other link is the host's to open.
            if openInPageLink(destination) { return }
            if let openLink {
                openLink(destination)
                return
            }
        }
        isArmed = true
        // A second click aims at the word as it was drawn at the first click, before its line
        // was revealed and moved under the pointer.
        if event.clickCount > 1 { setReveal(nil) }
        mouseIsDown = true
        super.mouseDown(with: event) // returns when the button is released
        mouseIsDown = false
        if event.clickCount == 2 { selectWordWithoutMarkers() }
        updateReveal()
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

    /// Where a copy button puts the code. The checks give it a pasteboard of their own.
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
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard next.type == .leftMouseUp else { continue }
            let point = convert(next.locationInWindow, from: nil)
            guard pressed.contains(point) else { return }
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
            return
        }
    }

    private func redrawCopyButton(at start: Int?) {
        guard let start, let block = content?.codeBlock(at: start), let rect = copyButtonRect(for: block) else { return }
        setNeedsDisplay(rect)
    }

    package override func mouseMoved(with event: NSEvent) {
        let block = copyButton(at: convert(event.locationInWindow, from: nil))
        let wasOnButton = hoveredCopy != nil
        if block?.range.location != hoveredCopy {
            let old = hoveredCopy
            hoveredCopy = block?.range.location
            redrawCopyButton(at: old)
            redrawCopyButton(at: hoveredCopy)
        }
        let wasOnMark = changeMarks?.isHovering == true || noteMarks.hovered != nil || pointerOnCard
        // The review bar is a view in the text: the text's own pointer would win over it.
        let card = changeMarks?.cardCursor(at: convert(event.locationInWindow, from: nil))
        pointerOnCard = card != nil
        if let card {
            _ = changeMarks?.hover(at: nil)
            _ = noteMarks.hover(at: nil)
            card.set()
        } else if block != nil || conflictBoxes?.contains(convert(event.locationInWindow, from: nil)) == true {
            _ = noteMarks.hover(at: nil)
            NSCursor.arrow.set()
        } else if changeMarks?.hover(at: convert(event.locationInWindow, from: nil)) == true {
            _ = noteMarks.hover(at: nil)
            NSCursor.pointingHand.set()
        } else if noteMarks.hover(at: convert(event.locationInWindow, from: nil)) {
            NSCursor.arrow.set()
        } else if diagrams.shape(at: convert(event.locationInWindow, from: nil)) != nil {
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
        super.mouseExited(with: event)
    }

    package override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        diagrams.draw(in: dirtyRect)
        sentMarks?.drawMargin(in: dirtyRect)
        changeMarks?.drawMargin(in: dirtyRect)
        conflictBoxes?.draw(in: dirtyRect)
        noteMarks.drawBlockNotes(in: dirtyRect)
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
            CopyButton.draw(in: rect, hovered: block.range.location == hoveredCopy, copied: block.range.location == copiedCopy)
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

    /// ⌘Return: the link at the caret opens, as a ⌘-click on it does.
    @objc func openLinkAtCaret(_ sender: Any?) {
        guard let destination = linkAtCaret() else { return NSSound.beep() }
        if openInPageLink(destination) { return }
        guard let openLink else { return NSSound.beep() }
        openLink(destination)
    }

    private func linkAtCaret() -> String? {
        guard let content else { return nil }
        let caret = selectedRange().location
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
        didChangeText()
        breakUndoCoalescing()
        if storage.length <= TextContent.immediateLimit { content?.restyleNow() }
        setSelectedRange(change.selection)
        scrollRangeToVisible(selectedRange())
    }
}

/// Lays lines out: which characters are not drawn, and one line height for all.
package final class Typesetting: NSObject, NSLayoutManagerDelegate {
    /// The source line whose markers are drawn. Everywhere else a marker takes no room.
    var revealed: NSRange?
    /// The markers of inline elements drawn on the revealed line; the others there take no room.
    /// Nil: all of them.
    var inlineMarkers: [NSRange]?
    /// The addresses of links on the revealed line drawn as `…`: their first character takes the
    /// room of the `…`, which the layout manager draws; the others take none.
    package var folded: [NSRange] = [] {
        didSet { foldStarts = Set(folded.map(\.location)) }
    }
    private var foldStarts: Set<Int> = []
    /// While markers slide open: each character's full room, and how much of it they have, 0 to 1.
    package var opening: [Int: CGFloat] = [:]
    package var openProgress: CGFloat = 1
    /// The characters of the task box the caret is inside, between its `[` and its `]`: drawn as
    /// typed, dimmed, in the room the box takes. Nil when the caret is in none.
    package var typedBox: NSRange?

    /// The task box on the revealed line whose `[` and `]` the selection is between, if any.
    static func typedBox(on line: NSRange, selection: NSRange, in storage: NSTextStorage) -> NSRange? {
        let line = NSIntersectionRange(line, NSRange(location: 0, length: storage.length))
        guard line.length > 0, NSLocationInRange(selection.location, line) || selection.location == NSMaxRange(line) else { return nil }
        var start: Int?, end = 0
        storage.enumerateAttribute(.plainStyle, in: line, options: []) { value, run, stop in
            if Style.of(value).contains(.box) {
                if start == nil { start = run.location }
                end = NSMaxRange(run)
            } else if start != nil {
                stop.pointee = true
            }
        }
        // The last three characters of the box are its `[`, what is in it and its `]`.
        guard let start, end - start >= 3 else { return nil }
        let open = end - 3, close = end - 1
        guard selection.location > open, NSMaxRange(selection) <= close else { return nil }
        return NSRange(location: start, length: end - start)
    }

    package func isFoldStart(_ character: Int) -> Bool { foldStarts.contains(character) }

    static func ellipsisWidth(_ font: NSFont) -> CGFloat { ("…" as NSString).size(withAttributes: [.font: font]).width }

    /// How far left of the column the first drawn line of the revealed line starts: by the width
    /// of a heading's `#` markers and the blanks after them, so its title stays where it is with
    /// them hidden. Zero elsewhere.
    func hang(at character: Int, in storage: NSTextStorage) -> CGFloat {
        guard let revealed, revealed.location == character else { return 0 }
        let text = storage.string as NSString
        // Up to three spaces may come before the `#`: they keep their room.
        var start = character
        while start < min(character + 3, storage.length), text.character(at: start) == 32 { start += 1 }
        guard start < storage.length, text.character(at: start) == 35 else { return 0 } // #
        var end = start
        let limit = NSMaxRange(revealed)
        while end < limit {
            let style = Style.of(storage.attribute(.plainStyle, at: end, effectiveRange: nil))
            guard style.contains(.marker), !style.contains(.inline) else { break }
            end += 1
        }
        guard end > start else { return 0 }
        return storage.attributedSubstring(from: NSRange(location: start, length: end - start)).size().width
    }

    /// Whether a hidden marker is drawn: on the revealed line, unless it is the marker of an
    /// inline element the caret is neither in nor next to.
    package func shows(_ character: Int, _ style: Style) -> Bool { Self.shows(character, style, revealed, inlineMarkers) }

    static func shows(_ character: Int, _ style: Style, _ revealed: NSRange?, _ inlineMarkers: [NSRange]?) -> Bool {
        // What a task's box hides stays hidden on the revealed line too: the box keeps its room.
        guard let revealed, NSLocationInRange(character, revealed), !style.contains(.box) else { return false }
        guard style.contains(.inline), let inlineMarkers else { return true }
        return inlineMarkers.contains { NSLocationInRange(character, $0) }
    }

    /// The open conflicts: their boxes take room under their lines.
    weak var conflicts: ConflictBoxes?
    /// While `TableTypesetter` lays out the cells of a row: their lines have no room above or below.
    var layingOutCells = false

    /// A marker outside the revealed line gets a null glyph: it is in the text, it is not drawn,
    /// it takes no room. The text itself is never touched.
    ///
    /// Not at the very start of a line: the text system hangs null glyphs there on the line
    /// before, and then lays the rest of the line out as a wrapped one, from the wrap indent. A
    /// marker there is a control glyph instead, which is not drawn and is given no width.
    package func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        let length = storage.length
        var changed: [NSLayoutManager.GlyphProperty]?
        var run = NSRange(location: 0, length: 0)
        var runStyle = Style()
        // The room of the old words of the change in focus: see ChangeReview.swift.
        let view = layoutManager.firstTextView as? EditorTextView
        let room = view?.changeMarks?.room?.character
        // The images of drawings, off the revealed line: nothing of them is drawn but the drawing.
        let images = count > 0 && view?.content?.diagrams.isEmpty == false
            ? view?.diagrams.hidden(in: NSRange(location: characterIndexes[0], length: max(0, characterIndexes[count - 1] - characterIndexes[0]) + 1), revealed: revealed) ?? []
            : []
        for index in 0..<count {
            let character = characterIndexes[index]
            guard character < length else { continue }
            if images.contains(where: { NSLocationInRange(character, $0) }) {
                if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
                changed![index] = .controlCharacter
                continue
            }
            // The room of the old words, a `…` in place of an address, a marker sliding open.
            if character == room || foldStarts.contains(character) || opening[character] != nil {
                if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
                changed![index] = .controlCharacter
                continue
            }
            if !NSLocationInRange(character, run) {
                runStyle = Style.of(storage.attribute(.plainStyle, at: character, effectiveRange: &run))
            }
            guard runStyle.isHidden, !shows(character, runStyle) else { continue }
            if changed == nil { changed = Array(UnsafeBufferPointer(start: properties, count: count)) }
            // The first character of a note is a control glyph too, given the room of its mark.
            changed![index] = runStyle.contains(.noteStart) || Self.startsLine(character, in: storage) ? .controlCharacter : .null
        }
        guard let changed else { return 0 }
        changed.withUnsafeBufferPointer { buffer in
            layoutManager.setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: characterIndexes,
                                    font: font, forGlyphRange: glyphRange)
        }
        return count
    }

    /// Whether only hidden markers come before this character on its line.
    static func startsLine(_ character: Int, in storage: NSTextStorage) -> Bool {
        let text = storage.string as NSString
        var index = character - 1
        while index >= 0 {
            let unit = text.character(at: index)
            if unit == 10 || unit == 13 { return true }
            guard Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).isHidden else { return false }
            index -= 1
        }
        return true
    }

    /// A hidden marker at the start of a line is a control glyph: it takes no room. The first
    /// character of a note takes the room of the note's mark, drawn there by the layout manager.
    package func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = layoutManager.textStorage, charIndex < storage.length else { return action }
        if (layoutManager.firstTextView as? EditorTextView)?.changeMarks?.room?.character == charIndex { return .whitespace }
        if let view = layoutManager.firstTextView as? EditorTextView, view.content?.diagrams.isEmpty == false,
           !view.diagrams.hidden(in: NSRange(location: charIndex, length: 1), revealed: revealed).isEmpty { return .zeroAdvancement }
        if foldStarts.contains(charIndex) || opening[charIndex] != nil { return .whitespace }
        let style = Style.of(storage.attribute(.plainStyle, at: charIndex, effectiveRange: nil))
        guard style.isHidden, !shows(charIndex, style) else { return action }
        // A note on a block has its mark in the margin: its line takes no room.
        return style.contains(.noteStart) && !style.contains(.blockNote) ? .whitespace : .zeroAdvancement
    }

    /// The room of a note's mark.
    package func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                               for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                               glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
        if let room = (layoutManager.firstTextView as? EditorTextView)?.changeMarks?.room, room.character == charIndex {
            return NSRect(x: glyphPosition.x, y: 0, width: room.width, height: Theme.lineHeight)
        }
        if let full = opening[charIndex] {
            return NSRect(x: glyphPosition.x, y: 0, width: full * openProgress, height: Theme.lineHeight)
        }
        if foldStarts.contains(charIndex), let storage = layoutManager.textStorage, charIndex < storage.length {
            let font = storage.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont ?? Theme.font
            return NSRect(x: glyphPosition.x, y: 0, width: Self.ellipsisWidth(font), height: Theme.lineHeight)
        }
        return NSRect(x: glyphPosition.x, y: 0, width: Notes.markRoom, height: Theme.lineHeight)
    }

    /// The text sits in a line whose base height, `Theme.lineHeight`, scales with the font size.
    /// Code fences use the same height, and larger headings add their size step above the text.
    /// Unless revealed, a table grid's `---` row is a thin line, and a table of contents marker
    /// or a note on a block takes no room.
    package func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        var height = Theme.lineHeight
        var above: CGFloat = 0, below: CGFloat = 0
        var step: CGFloat = 0
        if glyphRange.length > 0, let storage = layoutManager.textStorage {
            let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
            if character < storage.length {
                let isRevealed = revealed.map { NSLocationInRange(character, $0) } ?? false
                // A drawn line of a level 1 or 2 heading is taller by the step its text is larger.
                let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, _, stop in
                    let size = Style.of(value).sizeStep
                    if size > 0 {
                        step = size
                        stop.pointee = true
                    }
                }
                height += step
                if !isRevealed,
                   (storage.attribute(.plainGrid, at: character, effectiveRange: nil) as? NSNumber)?.intValue == TableLayout.gridRule {
                    height = Shapes.ruleHeight
                }
                // The marker of a table of contents, or a note on a block, takes no room, unless it is the revealed line.
                if !isRevealed {
                    storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, _, stop in
                        if !Style.of(value).intersection([.tocMarker, .blockNote]).isEmpty {
                            height = 0
                            step = 0
                            stop.pointee = true
                        }
                    }
                }
                // Room above the first drawn line of a paragraph and below its last, from its style:
                // a heading, a row of a grid.
                if !layingOutCells, let paragraph = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle,
                   paragraph.paragraphSpacingBefore > 0 || paragraph.paragraphSpacing > 0 {
                    let text = storage.string as NSString
                    let whole = text.paragraphRange(for: NSRange(location: character, length: 0))
                    let last = layoutManager.characterIndexForGlyph(at: NSMaxRange(glyphRange) - 1)
                    if character == whole.location { above = paragraph.paragraphSpacingBefore }
                    if last >= NSMaxRange(whole) - 1 { below = paragraph.paragraphSpacing }
                }
            }
        }
        // The drawing of an Excalidraw file, under its line.
        if !layingOutCells, let view = layoutManager.firstTextView as? EditorTextView, view.content?.diagrams.isEmpty == false {
            below += view.diagrams.room(for: layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil), in: textContainer)
        }
        // A wrapped table row gets its conflicts' room once, under the whole row: `TableTypesetter`.
        if !layingOutCells, let conflicts, !conflicts.conflicts.isEmpty {
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            below += conflicts.room(for: characters, width: ConflictBoxes.columnWidth(textContainer))
        }
        // The review bar of the change in focus, under its line.
        if !layingOutCells, let marks = (layoutManager.firstTextView as? EditorTextView)?.changeMarks, marks.cardLine != nil {
            below += marks.cardRoom(for: layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil), in: textContainer)
        }
        lineFragmentRect.pointee.size.height = above + height + below
        // Place the used text rect below any extra space above the line.
        lineFragmentUsedRect.pointee.origin.y = lineFragmentRect.pointee.origin.y + above
        lineFragmentUsedRect.pointee.size.height = height
        baselineOffset.pointee = above + min(Theme.baseline, height) + step
        return true
    }
}

/// The text container of a view: as wide as the window, less its margins. Each line is laid out in
/// a column about 80 characters of the font of the text wide, centred in it, but the lines of a
/// table, which start at the column's left edge and may take the room up to the right margin, so a
/// wide table has the room of the window. A window narrower than the column is all column.
package final class ColumnContainer: NSTextContainer {
    weak var content: TextContent?

    /// Where the column starts, from the left of the container: half of what is left of its width.
    package var columnLeft: CGFloat {
        max(0, ((size.width - 2 * lineFragmentPadding - Theme.columnWidth) / 2).rounded(.down))
    }

    package override var isSimpleRectangularTextContainer: Bool { true }

    package override func lineFragmentRect(forProposedRect proposedRect: NSRect, at characterIndex: Int,
                                           writingDirection baseWritingDirection: NSWritingDirection,
                                           remaining remainingRect: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex,
                                          writingDirection: baseWritingDirection, remaining: remainingRect)
        let left = columnLeft
        guard left > 0, !rect.isEmpty else { return rect }
        let right = content?.isInTable(characterIndex) == true ? size.width : left + Theme.columnWidth + 2 * lineFragmentPadding
        var minX = max(rect.minX, left)
        let maxX = min(rect.maxX, right)
        // The revealed heading's markers hang in the margin, when it has the room for them.
        if let storage = content?.storage, let hang = (content?.view?.typesetting.hang(at: characterIndex, in: storage)),
           hang > 0, minX - hang >= rect.minX {
            minX -= hang
        }
        rect.origin.x = minX
        rect.size.width = max(maxX - minX, 0)
        return rect
    }
}

/// Draws the faint background of code blocks across the whole line, behind the text, and what is
/// drawn as a shape instead of some characters: bullets, checkboxes, the lines of a table.
package final class EditorLayoutManager: NSLayoutManager {
    private var revealed: Typesetting? { delegate as? Typesetting }

    /// AppKit finds a point's character as if lines ran from top to bottom in the order of the text.
    /// In a wrapped table row each cell starts again at the row's top: the cell nearest the point is
    /// chosen first, then its line nearest the point, then the character on that line.
    private var findingTableHit = false

    private func tableHit(at point: NSPoint, in container: NSTextContainer) -> (character: Int, fraction: CGFloat)? {
        guard !findingTableHit, let storage = textStorage, let content = storage.delegate as? TextContent,
              content.hasWrappedRows, storage.length > 0 else { return nil }
        findingTableHit = true
        defer { findingTableHit = false }
        let approximate = super.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
        guard approximate != NSNotFound, approximate < numberOfGlyphs else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: characterIndexForGlyph(at: approximate), length: 0))
        guard let row = content.wrappedRow(at: line.location) else { return nil }
        let margin = container.lineFragmentPadding + ((container as? ColumnContainer)?.columnLeft ?? 0)
        let parts = row.cells.filter { $0.range.length > 0 }
        guard let cell = parts.min(by: { a, b in
            func distance(_ part: TableLayout.Cell) -> CGFloat {
                max(part.left + margin - point.x, point.x - part.left - margin - part.width, 0)
            }
            return distance(a) < distance(b)
        }) else { return nil }
        let glyphs = glyphRange(forCharacterRange: cell.range, actualCharacterRange: nil)
        let rowGlyphs = glyphRange(forCharacterRange: row.line, actualCharacterRange: nil)
        var rowTop = CGFloat.greatestFiniteMagnitude, rowBottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: rowGlyphs) { rect, used, _, _, _ in
            rowTop = min(rowTop, rect.minY); rowBottom = max(rowBottom, used.maxY)
        }
        let padding = row.rule ? 0 : Theme.tableRowPadding
        guard point.y >= rowTop - padding, point.y < rowBottom + padding else { return nil }
        var chosen: (rect: NSRect, range: NSRange)?
        var closest = CGFloat.greatestFiniteMagnitude
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let distance = max(rect.minY - point.y, point.y - rect.maxY, 0)
            if distance < closest { closest = distance; chosen = (rect, range) }
        }
        guard let chosen else { return nil }
        let characters = NSIntersectionRange(characterRange(forGlyphRange: chosen.range, actualGlyphRange: nil), cell.range)
        var intervals: [(start: CGFloat, end: CGFloat, before: Int, after: Int)] = []
        var at = characters.location
        while at < NSMaxRange(characters) {
            let composed = text.rangeOfComposedCharacterSequence(at: at)
            defer { at = NSMaxRange(composed) }
            func visible(_ index: Int) -> Bool {
                let style = Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil))
                return !style.isHidden || revealed?.shows(index, style) == true
            }
            guard visible(at) else { continue }
            let glyph = glyphIndexForCharacter(at: at)
            guard NSLocationInRange(glyph, chosen.range) else { continue }
            var cluster = NSRange()
            _ = glyphRange(forCharacterRange: composed, actualCharacterRange: &cluster)
            cluster = NSIntersectionRange(cluster, characters)
            // A ligature can stand for several characters: its advance is split between them. An
            // accent on its letter and an emoji stay one step of the caret.
            var members: [Int] = []
            var member = cluster.location
            while member < NSMaxRange(cluster) {
                if visible(member) { members.append(member) }
                member = NSMaxRange(text.rangeOfComposedCharacterSequence(at: member))
            }
            let ordinal = CGFloat(members.firstIndex(of: at) ?? 0)
            let count = CGFloat(max(members.count, 1))
            var level: UInt8 = 0
            _ = getGlyphs(in: NSRange(location: glyph, length: 1), glyphs: nil, properties: nil,
                          characterIndexes: nil, bidiLevels: &level)
            let rtl = level % 2 == 1
            let x = chosen.rect.minX + location(forGlyphAt: glyph).x
            let width = glyphAdvance(at: glyph)
            let start = rtl ? 1 - ordinal / count : ordinal / count
            let end = rtl ? 1 - (ordinal + 1) / count : (ordinal + 1) / count
            intervals.append((x + width * start, x + width * end, at, NSMaxRange(composed)))
        }
        var nearest: (distance: CGFloat, character: Int)?
        for interval in intervals {
            let low = min(interval.start, interval.end), high = max(interval.start, interval.end)
            if high > low, point.x >= low, point.x <= high {
                return (interval.before, (point.x - interval.start) / (interval.end - interval.start))
            }
            for (x, character) in [(interval.start, interval.before), (interval.end, interval.after)] {
                let distance = abs(point.x - x)
                if nearest == nil || distance < nearest!.distance { nearest = (distance, character) }
            }
        }
        return (nearest?.character ?? cell.range.location, 0)
    }

    /// How far a glyph advances, from its font. AppKit's bounds of a run can take in a hidden marker
    /// of a neighbouring line when a cell starts again at the row's top.
    private func glyphAdvance(at glyph: Int) -> CGFloat {
        guard let storage = textStorage else { return 0 }
        let character = characterIndexForGlyph(at: glyph)
        guard character < storage.length, !propertyForGlyph(at: glyph).contains(.null) else { return 0 }
        let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont ?? Theme.font
        return font.advancement(forGlyph: NSGlyph(self.glyph(at: glyph))).width
    }

    package override func boundingRect(forGlyphRange glyphRange: NSRange, in container: NSTextContainer) -> NSRect {
        guard glyphRange.length == 1, glyphRange.location != NSNotFound, let storage = textStorage,
              let content = storage.delegate as? TextContent, content.hasWrappedRows
        else { return super.boundingRect(forGlyphRange: glyphRange, in: container) }
        let character = characterIndexForGlyph(at: glyphRange.location)
        let line = (storage.string as NSString).lineRange(for: NSRange(location: character, length: 0))
        guard content.wrappedRow(at: line.location) != nil else { return super.boundingRect(forGlyphRange: glyphRange, in: container) }
        let used = lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let fragment = lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let point = location(forGlyphAt: glyphRange.location)
        return NSRect(x: fragment.minX + point.x, y: used.minY, width: glyphAdvance(at: glyphRange.location), height: used.height)
    }

    /// AppKit finds the glyphs in a rectangle as if lines ran from top to bottom in the order of
    /// the text, and stops at the first one under it. In a wrapped table row a later cell starts
    /// again at the row's top: a row cut by the edge of what is drawn is taken whole, so no cell of
    /// it is left out.
    private func wholeRows(_ glyphs: NSRange) -> NSRange {
        guard glyphs.location != NSNotFound, glyphs.length > 0, let storage = textStorage,
              let content = storage.delegate as? TextContent, content.hasWrappedRows else { return glyphs }
        let text = storage.string as NSString
        var characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard characters.length > 0 else { return glyphs }
        let first = text.lineRange(for: NSRange(location: characters.location, length: 0))
        let last = text.lineRange(for: NSRange(location: NSMaxRange(characters) - 1, length: 0))
        var start = characters.location, end = NSMaxRange(characters)
        if let row = content.wrappedRow(at: first.location) { start = min(start, row.line.location) }
        if let row = content.wrappedRow(at: last.location) { end = max(end, NSMaxRange(row.line)) }
        guard start != characters.location || end != NSMaxRange(characters) else { return glyphs }
        characters = NSRange(location: start, length: end - start)
        return glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
    }

    package override func glyphRange(forBoundingRect bounds: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRect: bounds, in: container))
    }

    package override func glyphRange(forBoundingRectWithoutAdditionalLayout bounds: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRectWithoutAdditionalLayout: bounds, in: container))
    }

    package override func characterIndex(for point: NSPoint, in container: NSTextContainer,
                                         fractionOfDistanceBetweenInsertionPoints fraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        if let hit = tableHit(at: point, in: container) {
            fraction?.pointee = hit.fraction
            return hit.character
        }
        return super.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: fraction)
    }

    package override func glyphIndex(for point: NSPoint, in container: NSTextContainer,
                                     fractionOfDistanceThroughGlyph fraction: UnsafeMutablePointer<CGFloat>?) -> Int {
        if let hit = tableHit(at: point, in: container) {
            fraction?.pointee = hit.fraction
            return glyphIndexForCharacter(at: min(hit.character, max((textStorage?.length ?? 1) - 1, 0)))
        }
        return super.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: fraction)
    }

    /// Where a grid's vertical lines are, and where its horizontal lines start and stop, in the
    /// coordinates of the text container.
    package func lines(of grid: TableLayout.Grid) -> (verticals: [CGFloat], left: CGFloat, right: CGFloat) {
        // A table's lines start at the left edge of the column.
        let padding = (textContainers.first?.lineFragmentPadding ?? 0) + ((textContainers.first as? ColumnContainer)?.columnLeft ?? 0)
        return (grid.verticals.map { $0 + padding }, grid.left + padding, grid.right + padding)
    }

    /// The rows of a grid that meet a range of characters, with where each is drawn: its top and
    /// bottom. Only those rows are asked for their layout, so drawing what is on screen never lays
    /// out the rest of a long table.
    func rows(of grid: TableLayout.Grid, meeting characters: NSRange) -> [(index: Int, top: CGFloat, bottom: CGFloat)] {
        guard let storage = textStorage, let last = grid.rows.last, NSMaxRange(last) <= storage.length else { return [] }
        // The first row that ends after the range starts. Rows are in order and do not overlap.
        var low = 0, high = grid.rows.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(grid.rows[middle]) <= characters.location { low = middle + 1 } else { high = middle }
        }
        var found: [(index: Int, top: CGFloat, bottom: CGFloat)] = []
        var index = low
        while index < grid.rows.count, grid.rows[index].location <= NSMaxRange(characters) {
            let glyphs = glyphRange(forCharacterRange: grid.rows[index], actualCharacterRange: nil)
            if glyphs.length > 0, let content = storage.delegate as? TextContent,
               let wrapped = content.wrappedRow(at: grid.rows[index].location) {
                // Its cells each start at the row's top, under its room above; the line of its line
                // ending reaches its bottom.
                var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    top = min(top, rect.minY)
                    bottom = max(bottom, rect.maxY)
                }
                found.append((index, top - (wrapped.rule ? 0 : Theme.tableRowPadding), bottom))
            } else if glyphs.length > 0 {
                found.append((index, lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY,
                              lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY))
            }
            index += 1
        }
        return found
    }

    /// The language of a fence line that is not revealed, its info string: drawn dimmed at the right
    /// of the code band, left of the copy button when the line has it. Where, in the coordinates
    /// of the text container. Nil for a line without one, or with no room for it.
    package func fenceLabel(at lineStart: Int) -> (text: String, rect: NSRect, font: NSFont)? {
        guard let storage = textStorage, let container = textContainers.first, lineStart < storage.length else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: lineStart, length: 0))
        guard line.location == lineStart else { return nil }
        var index = lineStart
        let end = NSMaxRange(line)
        while index < end, !Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).contains(.fenceText) { index += 1 }
        guard index < end else { return nil }
        let fence = text.character(at: index)
        while index < end, text.character(at: index) == fence { index += 1 }
        let info = text.substring(with: NSRange(location: index, length: end - index)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !info.isEmpty else { return nil }
        let glyph = glyphIndexForCharacter(at: lineStart)
        let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        var right = fragment.maxX - container.lineFragmentPadding - CopyButton.margin
        if let block = (storage.delegate as? TextContent)?.codeBlock(at: lineStart), block.range.location == lineStart, block.hasCode {
            right -= CopyButton.side + CopyButton.margin
        }
        let font = NSFont.systemFont(ofSize: Theme.scaled(11))
        let width = ceil((info as NSString).size(withAttributes: [.font: font]).width)
        // Never over the start of the line: a long info string is not drawn.
        let left = fragment.minX + container.lineFragmentPadding + Theme.codeInset
        guard right - width >= left + (right - left) / 2 else { return nil }
        let height = ceil(font.ascender - font.descender + font.leading)
        return (info, NSRect(x: right - width, y: (used.midY - height / 2).rounded(), width: width, height: height), font)
    }

    /// What the revealed line draws by hand: the `…` of a folded address, and markers sliding open,
    /// faded in and cut to the room they have so far.
    private func drawRevealed(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let typesetting = revealed, !typesetting.folded.isEmpty || !typesetting.opening.isEmpty,
              let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let progress = typesetting.opening.isEmpty ? 1 : typesetting.openProgress
        var drawn = Set(typesetting.opening.keys)
        drawn.formUnion(typesetting.folded.map(\.location))
        for character in drawn.sorted() where NSLocationInRange(character, characters) && character < storage.length {
            let glyph = glyphIndexForCharacter(at: character)
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = location(forGlyphAt: glyph)
            var attributes = storage.attributes(at: character, effectiveRange: nil)
            let isFold = typesetting.isFoldStart(character)
            let room = (typesetting.opening[character] ?? 0) * (typesetting.opening[character] == nil ? 1 : progress)
            let piece = isFold ? "…" : (storage.string as NSString).substring(with: NSRange(location: character, length: 1))
            let color = (attributes[.foregroundColor] as? NSColor) ?? .tertiaryLabelColor
            let alpha = typesetting.opening[character] == nil ? 1 : progress
            attributes[.foregroundColor] = color.withAlphaComponent(color.alphaComponent * alpha)
            let x = fragment.minX + location.x + origin.x
            NSGraphicsContext.saveGraphicsState()
            if typesetting.opening[character] != nil {
                NSRect(x: x, y: fragment.minY + origin.y, width: room, height: fragment.height).clip()
            }
            (piece as NSString).draw(with: NSRect(x: x, y: fragment.minY + location.y + origin.y, width: 1000, height: fragment.height),
                                     options: [], attributes: attributes, context: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    package override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        defer { drawRevealed(forGlyphRange: glyphsToShow, at: origin) }
        guard let storage = textStorage, let container = textContainers.first else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let shaped = Shapes.characters(in: characters, of: storage, revealed: revealed)
        guard !shaped.isEmpty else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        // The glyphs of shaped characters are not drawn; everything else is, in pieces between them.
        var skipped = IndexSet()
        for (index, _) in shaped {
            let glyphs = glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
            if glyphs.length > 0 { skipped.insert(integersIn: glyphs.location..<NSMaxRange(glyphs)) }
        }
        var start = glyphsToShow.location
        for glyph in glyphsToShow.location..<NSMaxRange(glyphsToShow) where skipped.contains(glyph) {
            if glyph > start { super.drawGlyphs(forGlyphRange: NSRange(location: start, length: glyph - start), at: origin) }
            start = glyph + 1
        }
        if start < NSMaxRange(glyphsToShow) {
            super.drawGlyphs(forGlyphRange: NSRange(location: start, length: NSMaxRange(glyphsToShow) - start), at: origin)
        }
        // Then the shapes. The three characters of a box make one box.
        var index = 0
        while index < shaped.count {
            let (character, kind) = shaped[index]
            var last = character
            if kind.isBox {
                while index + 1 < shaped.count, shaped[index + 1].index == last + 1, shaped[index + 1].kind == kind {
                    index += 1
                    last += 1
                }
            }
            index += 1
            let glyphs = glyphRange(forCharacterRange: NSRange(location: character, length: last - character + 1), actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let rect = boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            // The top of the text's own line, under any room above it (an item that follows another).
            let top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY + origin.y
            switch kind {
            case .bullet(let level): Shapes.drawBullet(level: level, in: rect, lineTop: top)
            case .box(let done): Shapes.drawBox(done: done, over: rect, lineTop: top)
            case .typedBox:
                // Its `[`, what is in it and its `]`, on the baseline of the `]`.
                let close = glyphIndexForCharacter(at: last)
                let baseline = lineFragmentRect(forGlyphAt: close, effectiveRange: nil).minY + location(forGlyphAt: close).y + origin.y
                let typed = (storage.string as NSString).substring(with: NSRange(location: last - 2, length: 3))
                Shapes.drawTypedBox(typed, font: storage.attribute(.font, at: last, effectiveRange: nil) as? NSFont ?? Theme.mono,
                                    over: rect, baseline: baseline)
            case .quoteBar:
                // From the top of the source line's first drawn line to the bottom of its last.
                let text = storage.string as NSString
                let line = glyphRange(forCharacterRange: text.lineRange(for: NSRange(location: character, length: 0)),
                                      actualCharacterRange: nil)
                guard line.length > 0 else { break }
                let first = lineFragmentRect(forGlyphAt: line.location, effectiveRange: nil)
                let last = lineFragmentRect(forGlyphAt: NSMaxRange(line) - 1, effectiveRange: nil)
                // It meets the bar of the same quote on the line above and on the line below.
                let source = text.lineRange(for: NSRange(location: character, length: 0))
                let depth = quoteBars(before: character + 1, from: source.location, in: storage)
                let above = source.location > 0 ? text.lineRange(for: NSRange(location: source.location - 1, length: 0)) : nil
                let below = NSMaxRange(source) < text.length ? text.lineRange(for: NSRange(location: NSMaxRange(source), length: 0)) : nil
                Shapes.drawQuoteBar(over: rect, top: first.minY + origin.y, bottom: last.maxY + origin.y,
                                    roundTop: above.map { !drawsQuoteBar(depth, on: $0, in: storage) } ?? true,
                                    roundBottom: below.map { !drawsQuoteBar(depth, on: $0, in: storage) } ?? true)
            case .note:
                // Anchor the note mark to the top of the text, below any extra space above the line.
                let textTop = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY + origin.y
                Notes.drawMark(over: rect, lineTop: textTop, lit: (firstTextView as? EditorTextView)?.noteMarks.hovered == character)
            case .rule:
                // Once for the line, across the column from where its first character is.
                if index > 1, shaped[index - 2].kind == .rule, shaped[index - 2].index == character - 1 { break }
                let used = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let left = (used.minX + location(forGlyphAt: glyphs.location).x + origin.x).rounded()
                let right = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).maxX - container.lineFragmentPadding + origin.x
                Shapes.lineColor.setFill()
                NSRect(x: left, y: (used.midY + origin.y - 0.5).rounded(), width: max(right - left, 0), height: 1)
                    .fill(using: .sourceOver)
            case .fence:
                // Its language, once for the line.
                guard let label = fenceLabel(at: character) else { break }
                (label.text as NSString).draw(at: NSPoint(x: label.rect.minX + origin.x, y: label.rect.minY + origin.y),
                                              withAttributes: [.font: label.font, .foregroundColor: NSColor.tertiaryLabelColor])
            case .gridPipe, .gridRule: break // drawn with the background
            }
        }
    }

    /// How many `>` of quotes there are on a line from its start up to `end`.
    private func quoteBars(before end: Int, from start: Int, in storage: NSTextStorage) -> Int {
        let text = storage.string as NSString
        var count = 0, index = start
        while index < end {
            let unit = text.character(at: index)
            if Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).contains(.quoteMark) {
                count += 1
            } else if unit != 32 && unit != 9 {
                break
            }
            index += 1
        }
        return count
    }

    /// Whether a line draws the bar of the `depth`-th quote around it: it has that many `>` and is not revealed.
    private func drawsQuoteBar(_ depth: Int, on line: NSRange, in storage: NSTextStorage) -> Bool {
        guard depth > 0, revealed?.revealed.map({ NSLocationInRange(line.location, $0) }) != true else { return false }
        return quoteBars(before: NSMaxRange(line), from: line.location, in: storage) >= depth
    }

    /// Behind inline code, a faint band the height of the line, from its first character to its
    /// last on each drawn line it covers. Its markers, shown or not, have none.
    private func drawCodeBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        Theme.codeBackground.setFill()
        storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, range, _ in
            let style = Style.of(value)
            guard style.contains(.code), !style.contains(.marker) else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            // The height of the text: a drawn line with room above or below it (a heading, a row
            // of a grid) has that room outside its used part.
            enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, fragmentGlyphs, _ in
                let part = NSIntersectionRange(glyphs, fragmentGlyphs)
                guard part.length > 0 else { return }
                let bounds = self.boundingRect(forGlyphRange: part, in: container)
                guard bounds.width > 0 else { return }
                let band = NSRect(x: bounds.minX + origin.x, y: used.minY + origin.y, width: bounds.width, height: used.height)
                NSBezierPath(roundedRect: band.insetBy(dx: 0, dy: 1), xRadius: 3, yRadius: 3).fill()
            }
        }
    }

    package override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        // The rows of each grid that are being drawn, and where their lines go.
        var grids: [(lines: (verticals: [CGFloat], left: CGFloat, right: CGFloat), count: Int,
                     rows: [(index: Int, top: CGFloat, bottom: CGFloat)])] = []
        if let storage = textStorage, let content = storage.delegate as? TextContent, !content.grids.isEmpty {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            for grid in content.grids {
                guard let first = grid.rows.first, let last = grid.rows.last, first.location <= NSMaxRange(characters),
                      NSMaxRange(last) > characters.location else { continue }
                let rows = rows(of: grid, meeting: characters)
                guard !rows.isEmpty else { continue }
                let lines = lines(of: grid)
                grids.append((lines, grid.rows.count, rows))
                // The header row on a faint band.
                if let header = rows.first(where: { $0.index == 0 }) {
                    Shapes.headerColor.setFill()
                    NSRect(x: lines.left + origin.x, y: header.top + origin.y,
                           width: lines.right - lines.left, height: header.bottom - header.top).fill(using: .sourceOver)
                }
            }
        }
        if let storage = textStorage, let container = textContainers.first {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            // One fill per line, however many style runs the line holds, and whether the block
            // starts or stops on it.
            var lines: [CGFloat: (rect: NSRect, top: Bool, bottom: Bool)] = [:]
            let codeBlock = Style.codeBlock.rawValue
            func isCode(_ index: Int) -> Bool {
                index >= 0 && index < storage.length
                    && Style.of(storage.attribute(.plainStyle, at: index, effectiveRange: nil)).rawValue & codeBlock != 0
            }
            storage.enumerateAttribute(.plainStyle, in: characters, options: []) { value, range, _ in
                guard Style.of(value).contains(.codeBlock) else { return }
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, fragment, _ in
                    let line = self.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
                    lines[rect.minY] = (rect, !isCode(line.location - 1), !isCode(NSMaxRange(line)))
                }
            }
            // From the left edge of the text to its right edge, the column's, with round corners
            // where the block starts and stops. Lines next to each other make one band.
            Theme.codeBlockBackground.setFill()
            let padding = container.lineFragmentPadding
            var bands: [(rect: NSRect, top: Bool, bottom: Bool)] = []
            for line in lines.values.sorted(by: { $0.rect.minY < $1.rect.minY }) {
                let rect = NSRect(x: line.rect.minX + origin.x + padding, y: line.rect.minY + origin.y,
                                  width: line.rect.width - 2 * padding, height: line.rect.height)
                if let last = bands.last, !last.bottom, abs(last.rect.maxY - rect.minY) < 0.5, last.rect.minX == rect.minX,
                   last.rect.width == rect.width {
                    bands[bands.count - 1] = (last.rect.union(rect), last.top, line.bottom)
                } else {
                    bands.append((rect, line.top, line.bottom))
                }
            }
            let radius = Shapes.bandRadius
            for band in bands {
                // A band cut by the edge of what is drawn goes on past it, square: the round corner is
                // drawn only where the block really starts or stops, and the band is filled once.
                NSGraphicsContext.saveGraphicsState()
                band.rect.clip()
                let whole = NSRect(x: band.rect.minX, y: band.rect.minY - (band.top ? 0 : radius), width: band.rect.width,
                                   height: band.rect.height + (band.top ? 0 : radius) + (band.bottom ? 0 : radius))
                NSBezierPath(roundedRect: whole, xRadius: radius, yRadius: radius).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        drawCodeBackground(forGlyphRange: glyphsToShow, at: origin)
        (firstTextView as? EditorTextView)?.changeMarks?.draw(glyphs: glyphsToShow, at: origin, in: self)
        (firstTextView as? EditorTextView)?.conflictBoxes?.drawUnderlines(glyphs: glyphsToShow, at: origin, in: self)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        // The lines of each grid, row by row: between its columns, around it, and above each row
        // and under the last.
        Shapes.lineColor.setFill()
        for grid in grids {
            let left = (grid.lines.left + origin.x - 0.5).rounded(), right = (grid.lines.right + origin.x - 0.5).rounded() + 1
            for row in grid.rows {
                let top = row.top + origin.y, bottom = row.bottom + origin.y
                for x in grid.lines.verticals {
                    NSRect(x: (x + origin.x - 0.5).rounded(), y: top, width: 1, height: bottom - top).fill(using: .sourceOver)
                }
                var edges = [top]
                if row.index == grid.count - 1 { edges.append(bottom) }
                for y in edges {
                    NSRect(x: left, y: (y - 0.5).rounded(), width: right - left, height: 1).fill(using: .sourceOver)
                }
            }
        }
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
    /// Code, front matter, HTML blocks, list and quote markers and table pipes stay in the mono font.
    public enum Font: Sendable {
        case systemMono, systemSans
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
        let container = ColumnContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
        container.content = content
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        content.storage.addLayoutManager(layoutManager)

        let textView = EditorTextView(frame: NSRect(origin: .zero, size: frame.size), textContainer: container)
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
        backgroundColor = .textBackgroundColor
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

    @objc private func clipScrolled() { contentsCard?.updateCurrent() }
    @objc private func contentsShownChanged() { contentsCard?.reload() }

    public override func tile() {
        super.tile()
        contentsCard?.place()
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
        get { Theme.face == .mono ? .systemMono : .systemSans }
        set {
            let face: Theme.Face = newValue == .systemMono ? .mono : .sans
            guard face != Theme.face else { return }
            Theme.use(face)
            TextContent.forEachLive { $0.faceChanged() }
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

    /// The image or drawing files changed: `onDiagram` is asked again for each of them.
    public func diagramsChanged() { textView.diagrams.reload() }

    /// Where the caret is drawn, in the text view's coordinates.
    package func caretRect() -> NSRect {
        let location = textView.selectedRange().location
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
