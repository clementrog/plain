import AppKit
import PlainKit

/// Notes the agent can read. ⌥⌘M adds one after the selection, ⌘S writes
/// exactly the comment, ⌘Z takes it back, Escape adds nothing, ⌥⌘N and ⇧⌥⌘N go from note to note,
/// a click on a mark shows its text, Delete Note takes one out. Through real keys and clicks.
extension SelfTest {
    func testNotes() async {
        let text = "Intro word here.\n\nSecond <!-- note: an agent's note --> line.\n\nlast\n"
        let url = write("notes/plan.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("notes: opens", false)
            return
        }
        guard await keysArrive(in: document, "notes") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        let source = text as NSString
        var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }

        // ⌥⌘M on a selected word: the field opens; typed text and Return put the note after the word.
        view.setSelectedRange(source.range(of: "word"))
        await drain()
        await press("m", [.command, .option])
        await until(2) { field != nil }
        check("notes: ⌥⌘M opens the field", field != nil)
        await pause(0.3)
        await type("tighten this")
        await press(.returnKey)
        await until(2) { field == nil }
        let added = text.replacingOccurrences(of: "word", with: "word<!-- note: tighten this -->")
        check("notes: Return puts the note after the selection", now() == added && field == nil, now().debugDescription)
        check("notes: the file changes only on save", bytes(url) == Array(text.utf8) && document.isDocumentEdited)

        // ⌘S writes exactly the text with the comment inserted.
        await press("s", [.command])
        await until(3) { self.bytes(url) == Array(added.utf8) }
        check("notes: ⌘S writes the comment, and nothing else", bytes(url) == Array(added.utf8),
              String(decoding: bytes(url) ?? [], as: UTF8.self).debugDescription)

        // One ⌘Z takes the note back.
        await press("z", [.command])
        check("notes: one ⌘Z takes the note back", now() == text, now().debugDescription)

        // Escape closes the field and adds nothing.
        view.setSelectedRange(NSRange(location: source.range(of: "here").location, length: 0))
        await drain()
        await press("m", [.command, .option])
        await until(2) { field != nil }
        await pause(0.3)
        await type("never")
        await press(.escape)
        await until(2) { field == nil }
        check("notes: Escape closes the field and changes nothing", field == nil && now() == text, now().debugDescription)

        // ⌥⌘N goes to the note, and round; ⇧⌥⌘N back.
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await drain()
        let note = source.range(of: "<!-- note: an agent's note -->")
        await press("n", [.command, .option])
        check("notes: ⌥⌘N puts the caret at the next note", caret(document) == note.location, "caret \(caret(document))")
        view.setSelectedRange(NSRange(location: source.range(of: "last").location, length: 0))
        await drain()
        await press("n", [.command, .option])
        check("notes: ⌥⌘N after the last note goes round to the first", caret(document) == note.location, "caret \(caret(document))")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await drain()
        await press("n", [.command, .option, .shift])
        check("notes: ⇧⌥⌘N goes to the note before, round from the top", caret(document) == note.location, "caret \(caret(document))")

        // A click on the mark opens the note in the field and moves nothing; Escape closes it. See testNoteEdit.
        let last = source.range(of: "last").location
        view.setSelectedRange(NSRange(location: last, length: 0))
        await drain()
        let mark = view.noteMarks.visibleMarks().first?.mark
        if let mark {
            await click(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: window)
        }
        await until(2) { field != nil }
        check("notes: a click on the mark opens the note, the caret stays", mark != nil && field?.input.string == "an agent's note"
              && caret(document) == last, "mark \(String(describing: mark)) field \(field?.input.string ?? "none") caret \(caret(document))")
        await press(.escape)
        await until(2) { field == nil }
        check("notes: Escape closes it", field == nil && now() == text)

        // Notes > Delete Note at the caret takes the note out, one undo step.
        view.setSelectedRange(NSRange(location: note.location + 5, length: 0))
        await drain()
        if let menu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Notes" })?.submenu,
           let index = menu.items.firstIndex(where: { $0.title == "Delete Note" }) {
            menu.update()
            menu.performActionForItem(at: index)
        }
        await drain()
        let deleted = text.replacingOccurrences(of: "<!-- note: an agent's note -->", with: "")
        check("notes: Delete Note takes the note at the caret out", now() == deleted, now().debugDescription)
        await press("z", [.command])
        check("notes: and ⌘Z puts it back", now() == text, now().debugDescription)
        check("notes: the file holds the last save", bytes(url) == Array(added.utf8))
        await press("s", [.command])
        await until(3) { self.bytes(url) == Array(text.utf8) }
        check("notes: ⌘S writes the text back as it was", bytes(url) == Array(text.utf8) && !document.isDocumentEdited)
    }

    /// One click on a note opens it with the caret in the field. Return or a click away writes
    /// the edit (one ⌘Z), Escape changes nothing, the trash icon deletes it (one ⌘Z).
    /// With the caret anywhere, on the note's line and right after the note too, where its source
    /// shows; and on the margin mark of a note on a code block.
    func testNoteEdit() async {
        let words = "Please check whether the next train stops at the smaller station. If it does, leave enough time to pick up coffee and find the right platform before we board."
        let text = "Intro word here.\n\nSecond <!-- note: \(words) --> line.\n\nlast\n"
        let url = write("notes/edit.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("note edit: opens", false)
            return
        }
        guard await keysArrive(in: document, "note edit") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        let source = text as NSString
        let note = source.range(of: "<!-- note: \(words) -->")
        var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }
        /// The field's text, and whether the caret is in it, at its end.
        func editing() -> (text: String, caretAtEnd: Bool)? {
            guard let input = field?.input, input.window?.firstResponder === input else { return nil }
            let length = (input.string as NSString).length
            return (input.string, input.selectedRange() == NSRange(location: length, length: 0))
        }
        func clickMark() async {
            guard let mark = view.noteMarks.visibleMarks().first?.mark else { return }
            await click(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: window)
            await until(2) { field != nil }
        }
        /// The trash icon: what a click at its centre hits is the button, which is then pressed as the
        /// other checks press buttons (`clickButton`); NSButton's tracking ignores posted mouse events.
        var trashHit = false
        func clickTrash() async {
            guard let button = field.flatMap({ Self.descendants(of: $0.view).compactMap { $0 as? NSButton }.first }),
                  let popover = button.window else { return }
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            trashHit = popover.contentView?.superview?.hitTest(point) === button
            DispatchQueue.main.async { button.performClick(nil) }
            await drain()
            await until(2) { field == nil }
        }

        // Caret elsewhere: one click on the mark opens the note, its text in the field, the caret at its end.
        let last = source.range(of: "last").location
        view.arm(caret: last)
        await drain()
        var shownPopover: NSPopover?
        let showObserver = NotificationCenter.default.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: .main) { notification in
            MainActor.assumeIsolated { shownPopover = notification.object as? NSPopover }
        }
        await clickMark()
        let opened = editing()
        check("note edit: one click on the mark opens the field with the note's text, the caret in it",
              opened?.text == words && opened?.caretAtEnd == true && caret(document) == last,
              "field \(String(describing: opened)) caret \(caret(document))")
        check("note edit: the read-only card is not shown over it", !view.noteMarks.isShowingCard)
        let page = editor(document)
        func dim() -> NoteDim? { page.subviews.compactMap { $0 as? NoteDim }.last }
        check("note edit: the dim covers the editor viewport while open",
              dim()?.frame == page.contentView.frame && dim()?.alphaValue == 1)

        // AppKit still transforms posted mouse coordinates during the opening animation.
        let finishedOpening = await until { shownPopover != nil && shownPopover === Notes.field }
        NotificationCenter.default.removeObserver(showObserver)
        var trashLayout = "no trash button"
        let trashFits = field.map { field in
            guard let trash = field.trashButton,
                  let scroll = field.input.enclosingScrollView else { return false }
            let box = field.view.safeAreaRect
            let button = trash.convert(trash.bounds, to: field.view)
            let text = scroll.convert(scroll.bounds, to: field.view)
            trashLayout = "box \(box), trash \(button), text \(text)"
            return box.width == 340 && box.insetBy(dx: 12, dy: 12).contains(button)
                && button.size == NSSize(width: 20, height: 20) && button.minY == box.minY + 12
                && box.maxX - button.maxX == 12 && button.minX - text.maxX == 10
                && text.minX == box.minX + 14 && text.minY == box.minY + 12 && box.maxY - text.maxY == 12
        } ?? false
        check("note edit: the trash sits inside the 340 pt box with 12 pt clearance", trashFits, trashLayout)

        let insertion = (words as NSString).range(of: "leave enough").location
        var showsWholeComment = false
        var layoutDetail = "no note text view"
        var clickedCaret: NSRange?
        if let input = field?.input, input.string == words, let popoverWindow = input.window,
           let layout = input.layoutManager, let container = input.textContainer {
            layout.ensureLayout(for: container)
            let origin = input.textContainerOrigin
            let used = layout.usedRect(for: container).offsetBy(dx: origin.x, dy: origin.y)
            let glyphs = layout.glyphRange(for: container)
            let firstLine = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let lastLine = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            showsWholeComment = lastLine.minY > firstLine.minY && input.visibleRect.contains(used)
            layoutDetail = "text \(used), visible \(input.visibleRect)"

            if finishedOpening {
                // Click just inside the leading edge of a letter on a wrapped line.
                let glyph = layout.glyphIndexForCharacter(at: insertion)
                let letter = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let point = NSPoint(x: origin.x + letter.minX + letter.width / 4, y: origin.y + letter.midY)
                await click(at: input.convert(point, to: nil), in: popoverWindow)
                clickedCaret = input.selectedRange()
            }
        }
        check("note edit: the full comment wraps and fits in the box", showsWholeComment, layoutDetail)
        check("note edit: a click inside the text puts the caret there",
              clickedCaret == NSRange(location: insertion, length: 0),
              "expected \(insertion), caret \(String(describing: clickedCaret)), finished opening \(finishedOpening)")

        // Typing at the clicked spot and pressing Return save the note on one line, one undo step.
        await type("first ")
        await press(.returnKey)
        await until(2) { field == nil }
        let edited = text.replacingOccurrences(of: "leave enough", with: "first leave enough")
        check("note edit: Return writes the edited comment on one line", now() == edited && field == nil, now().debugDescription)
        let dimGone = await until(2) { dim() == nil }
        check("note edit: the dim is removed when the field closes", dimGone)
        check("note edit: its undo step is Edit Note", view.undoManager?.undoActionName == "Edit Note",
              view.undoManager?.undoActionName ?? "none")
        await press("z", [.command])
        check("note edit: one ⌘Z restores the note", now() == text, now().debugDescription)

        // Escape changes nothing.
        view.arm(caret: last)
        await drain()
        await clickMark()
        await type(" never")
        await press(.escape)
        await until(2) { field == nil }
        check("note edit: Escape closes it and changes nothing", field == nil && now() == text, now().debugDescription)

        let pagePoint = page.contentView.convert(NSPoint(x: 8, y: page.contentView.bounds.midY), to: nil)
        func clickAway() async -> Bool {
            await click(at: pagePoint, in: window)
            return await until(2) { field == nil && dim() == nil }
        }
        await clickMark()
        await type(" Please check.")
        let kept = await clickAway()
        let clickedAway = text.replacingOccurrences(of: words, with: words + " Please check.")
        check("note edit: clicking the dimmed page writes the edit", kept && now() == clickedAway, now().debugDescription)
        check("note edit: clicking away adds one Edit Note step", view.undoManager?.undoActionName == "Edit Note")
        await press("z", [.command])
        check("note edit: one ⌘Z restores the note after clicking away", now() == text, now().debugDescription)

        view.arm(caret: last)
        await drain()
        let canUndo = view.undoManager?.canUndo
        let undoName = view.undoManager?.undoActionName
        await clickMark()
        await press("a", [.command])
        await press(.delete)
        let emptied = field?.input.string == ""
        let emptyClosed = await clickAway()
        check("note edit: emptying the field and clicking away keeps the note", emptied && emptyClosed && now() == text
              && !document.isDocumentEdited)

        await clickMark()
        let untouched = field?.input.string == words
        let unchangedClosed = await clickAway()
        check("note edit: clicking away from unchanged text adds no edit or undo step",
              untouched && unchangedClosed && now() == text && !document.isDocumentEdited
              && view.undoManager?.canUndo == canUndo && view.undoManager?.undoActionName == undoName)

        // Caret on the note's line, away from it: its mark is there, one click opens it.
        view.arm(caret: source.range(of: "Second").location + 2)
        await drain()
        await clickMark()
        check("note edit: one click opens it with the caret on its line", editing()?.text == words,
              "field \(String(describing: editing()))")
        await press(.escape)
        await until(2) { field == nil }

        // Caret right after the note, as Add Note leaves it: its source shows; one click on it opens the field.
        view.arm(caret: NSMaxRange(note))
        await drain()
        let shown = view.noteMarks.visibleMarks().isEmpty
        await click(on: note.location + 12, in: document)
        await until(2) { field != nil }
        check("note edit: with the caret next to it, one click on its source opens the field, not the Markdown",
              shown && editing()?.text == words && caret(document) == NSMaxRange(note),
              "source shown \(shown) field \(String(describing: editing())) caret \(caret(document))")
        await press(.escape)
        await until(2) { field == nil }
        check("note edit: and Escape leaves the text as it was", now() == text, now().debugDescription)

        // The trash icon deletes it, as Delete Note does, one undo step.
        view.arm(caret: last)
        await drain()
        await clickMark()
        await clickTrash()
        let deleted = text.replacingOccurrences(of: "<!-- note: \(words) -->", with: "")
        check("note edit: the trash icon deletes the note", trashHit && now() == deleted && field == nil, "hit \(trashHit) " + now().debugDescription)
        check("note edit: its undo step is Delete Note", view.undoManager?.undoActionName == "Delete Note",
              view.undoManager?.undoActionName ?? "none")
        await press("z", [.command])
        check("note edit: one ⌘Z puts it back", now() == text, now().debugDescription)
        view.arm(caret: last)
        await drain()
        await clickMark()
        let openedForSave = await until(2) { editing()?.text == words && editing()?.caretAtEnd == true }
        let draft = words + " Ask Jo."
        if openedForSave { await type(" Ask Jo.") }
        let beforeSave = now()
        let fieldBeforeSave = field?.input.string
        let focusedBeforeSave = editing() != nil
        let editedBeforeSave = document.isDocumentEdited
        let saveTarget = NSApp.target(forAction: #selector(NSDocument.save(_:))) as? NSDocument
        let draftReady = openedForSave && fieldBeforeSave == draft && beforeSave == text
        let savedNote = text.replacingOccurrences(of: words, with: draft)
        if openedForSave { await press("s", [.command]) }
        let wroteDraft = await until(3) { self.bytes(url) == Array(savedNote.utf8) }
        check("note edit: ⌘S writes the open note box draft to disk", draftReady && wroteDraft,
              "opened \(openedForSave), draft ready \(draftReady), field matches \(fieldBeforeSave == draft), "
              + "field \(fieldBeforeSave?.debugDescription ?? "nil"), expected field \(draft.debugDescription), "
              + "focused \(focusedBeforeSave), source matches \(beforeSave == text), source \(beforeSave.debugDescription), "
              + "edited before \(editedBeforeSave), Save targets document \(saveTarget === document), wrote draft \(wroteDraft), "
              + "disk \(self.text(url)?.debugDescription ?? "nil"), expected disk \(savedNote.debugDescription), "
              + "edited after \(document.isDocumentEdited), field after \(field?.input.string.debugDescription ?? "nil"), "
              + "sheet seen \(window.attachedSheet != nil || NSApp.modalWindow != nil)")
        if field != nil {
            await press(.escape)
            await until(2) { field == nil }
        }

        // A note on lines of a code block: its margin mark opens the field with only its words; the
        // edit keeps `lines 2-3:`; the trash icon takes its whole line out.
        let code = "Code:\n\n<!-- note: lines 2-3: one call -->\n```sh\necho one\necho two\necho three\n```\n\nlast\n"
        let codeURL = write("notes/edit-code.md", code)
        guard let codeDocument = await open(codeURL), let codeWindow = self.window(codeDocument) else {
            check("note edit: the code file opens", false)
            return
        }
        guard await keysArrive(in: codeDocument, "note edit code") else { return }
        let codeView = textView(codeDocument)
        func codeNow() -> String { codeDocument.content.snapshot() }
        codeView.arm(caret: (code as NSString).range(of: "last").location)
        await drain()
        if let mark = codeView.noteMarks.visibleMarks().first?.mark {
            await click(at: codeView.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: codeWindow)
        }
        await until(2) { field != nil }
        let labels = field.map { Self.descendants(of: $0.view).compactMap { ($0 as? NSTextField)?.stringValue } } ?? []
        check("note edit: a click on a code block's margin mark opens its words, under Lines 2–3",
              editing()?.text == "one call" && labels.contains("Lines 2–3"), "field \(String(describing: editing())) \(labels)")
        await type(" please")
        await press(.returnKey)
        await until(2) { field == nil }
        let codeEdited = code.replacingOccurrences(of: "one call", with: "one call please")
        check("note edit: the edit keeps the lines it names", codeNow() == codeEdited, codeNow().debugDescription)
        await press("z", [.command])
        // ⌘Z selects the comment it put back, which shows it: the caret goes elsewhere first.
        codeView.arm(caret: (code as NSString).range(of: "last").location)
        await drain()
        if let mark = codeView.noteMarks.visibleMarks().first?.mark {
            await click(at: codeView.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: codeWindow)
        }
        await until(2) { field != nil }
        await clickTrash()
        let codeDeleted = code.replacingOccurrences(of: "<!-- note: lines 2-3: one call -->\n", with: "")
        check("note edit: the trash icon takes a block note's line out", trashHit && codeNow() == codeDeleted, "hit \(trashHit) " + codeNow().debugDescription)
        await press("z", [.command])
        check("note edit: one ⌘Z puts the line back", codeNow() == code, codeNow().debugDescription)
        await press("s", [.command])

        // A note on a table: its margin mark opens it too.
        let table = "Table:\n\n<!-- note: check the totals -->\n| a | b |\n|---|---|\n| 1 | 2 |\n\nlast\n"
        let tableURL = write("notes/edit-table.md", table)
        guard let tableDocument = await open(tableURL), let tableWindow = self.window(tableDocument) else {
            check("note edit: the table file opens", false)
            return
        }
        guard await keysArrive(in: tableDocument, "note edit table") else { return }
        let tableView = textView(tableDocument)
        tableView.arm(caret: (table as NSString).range(of: "last").location)
        await drain()
        if let mark = tableView.noteMarks.visibleMarks().first?.mark {
            await click(at: tableView.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: tableWindow)
        }
        await until(2) { field != nil }
        check("note edit: a click on a table's margin mark opens the note", editing()?.text == "check the totals",
              "field \(String(describing: editing()))")
        await press(.escape)
        await until(2) { field == nil }
        check("note edit: and Escape leaves the table as it was", tableDocument.content.snapshot() == table)
    }

    /// Outside writes while typing a note, then while working in another tab and window.
    /// Real focus and keys are exercised only by the test Mac runner.
    func testNoteReloadFocus() async {
        guard let defaults = UserDefaults(suiteName: "PlainNoteReloadCheck.\(UUID().uuidString)") else { return }
        let wasShown = Notes.marginShown
        defer {
            defaults.set(wasShown, forKey: "PlainShowNotesInMargin")
            Notes.restoreMargin(from: defaults)
        }
        for inMargin in [false, true] {
            let kind = inMargin ? "margin" : "popover"
            defaults.set(inMargin, forKey: "PlainShowNotesInMargin")
            Notes.restoreMargin(from: defaults)
            let source = "First <!-- note: same words -->\n\nSecond <!-- note: same words -->\n\nEnd\n"
            let url = write("notes/reload-\(kind).md", source)
            let otherURL = write("notes/reload-other-\(kind).md", "Working in the other document\n")
            guard let document = await open(url), let notedWindow = window(document),
                  let other = await open(otherURL), let otherWindow = window(other) else {
                check("note reload \(kind): two files open", false)
                continue
            }
            notedWindow.makeKeyAndOrderFront(nil)
            notedWindow.setFrame(NSRect(origin: notedWindow.frame.origin, size: NSSize(width: 1200, height: 700)),
                                 display: true)
            guard await keysArrive(in: document, "note reload \(kind)") else { return }
            let view = textView(document), page = editor(document)
            view.setSelectedRange(NSRange(location: 2, length: 3))
            await drain()
            if inMargin {
                let shown = await until(2) { view.noteMarks.hasMargin && view.noteMarks.margin.frames.count == 2 }
                check("note reload margin: the margin is shown", shown,
                      "window width \(notedWindow.frame.width), has margin \(view.noteMarks.hasMargin), rows \(view.noteMarks.margin.frames.count)")
                guard shown else { continue }
            }
            guard let note = document.content.styledNotes().first else { return }
            view.editNote(note, at: view.noteMarks.visibleMarks().first?.mark ?? .zero)
            await pause(0.35)
            let field = inMargin ? view.noteMarks.margin.field : Notes.field?.contentViewController as? Notes.Field
            guard let field else {
                check("note reload \(kind): note opens", false)
                continue
            }
            await type(" unfinished")
            let draft = field.input.string
            let key = NSApp.keyWindow, responder = key?.firstResponder
            let selected = view.selectedRanges, draftSelection = field.input.selectedRanges
            let top = page.contentView.bounds.origin
            let front = frontTab(notedWindow)
            func unchanged() -> Bool {
                NSApp.keyWindow === key && key?.firstResponder === responder && frontTab(notedWindow) === front
                    && view.selectedRanges == selected && field.input.selectedRanges == draftSelection
                    && page.contentView.bounds.origin == top && field.input.string == draft
            }
            // Another tab, a same-byte rewrite, then removal of the note being edited.
            try? Data("Other document changed on disk\n".utf8).write(to: otherURL, options: .atomic)
            await until(3) { other.content.string == "Other document changed on disk\n" && !other.isReloadPending }
            check("note reload \(kind): another tab's write leaves typing untouched", unchanged())
            try? Data(source.utf8).write(to: url, options: .atomic)
            document.fileMayHaveChanged()
            await pause(0.4)
            check("note reload \(kind): identical bytes leave typing untouched", unchanged())
            let rewritten = "Second <!-- note: same words -->\n\nEnd changed on disk\n"
            try? Data(rewritten.utf8).write(to: url, options: .atomic)
            await until(3) { document.content.string == rewritten && !document.isReloadPending }
            await pause(0.3)
            let openField = inMargin ? view.noteMarks.margin.field : Notes.field?.contentViewController as? Notes.Field
            check("note reload \(kind): the noted file reloads with the same draft, focus and selection",
                  document.content.string == rewritten && openField === field && unchanged())
            await type(" continues")
            check("note reload \(kind): the next keys still reach the draft", field.input.string == draft + " continues")
            await press(.returnKey)
            await drain()
            check("note reload \(kind): Return never writes the draft into the surviving twin",
                  document.content.string == rewritten && field.input.window != nil)
            await press(.escape)
            await drain()

            // Work in the other tab, then give the noted file a separate background window.
            otherWindow.makeKeyAndOrderFront(nil)
            otherWindow.makeFirstResponder(textView(other))
            textView(other).setSelectedRange(NSRange(location: 3, length: 5))
            await drain()
            let otherSelection = textView(other).selectedRanges
            let otherTop = editor(other).contentView.bounds.origin
            func otherUnchanged() -> Bool {
                NSApp.keyWindow === otherWindow && frontTab(otherWindow) === otherWindow
                    && otherWindow.firstResponder === textView(other) && textView(other).selectedRanges == otherSelection
                    && editor(other).contentView.bounds.origin == otherTop
            }
            let next = rewritten + "Agent added a line\n"
            try? Data(next.utf8).write(to: url, options: .atomic)
            await until(3) { document.content.string == next && !document.isReloadPending }
            check("note reload \(kind): background tab reload leaves the front tab alone", otherUnchanged())
            Tabs.group(of: notedWindow)?.takeOut(notedWindow as! TabWindow, frame: notedWindow.frame)
            otherWindow.makeKeyAndOrderFront(nil)
            otherWindow.makeFirstResponder(textView(other))
            view.insertText("My unsaved line\n", replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
            let merged = "Agent changed the start\n" + next
            try? Data(merged.utf8).write(to: url, options: .atomic)
            await until(3) { document.content.string.contains("Agent changed the start") && !document.isReloadPending }
            check("note reload \(kind): background window merges unsaved text without taking focus",
                  otherUnchanged() && document.content.string == merged + "My unsaved line\n" && document.isDocumentEdited)
        }
    }

    func testNoteMargin() async {
        let words = "Check the next train from the smaller station. If it stops there on Sundays, leave enough time to collect the tickets, pick up coffee, and find the right platform before we board."
        let second = "Confirm which platform we need."
        let source = "# Trip plan\n\nFirst stop. <!-- note: \(words) -->\n\nSecond stop. <!-- note: \(second) -->\n\nLast stop.\n"
        let url = write("notes/margin.md", source)
        guard let document = await open(url), let window = window(document),
              let defaults = UserDefaults(suiteName: "PlainNoteMarginCheck.\(UUID().uuidString)") else {
            check("note margin: opens", false)
            return
        }
        let savedFrame = window.frame
        let suiteKey = "PlainShowNotesInMargin"
        Notes.restoreMargin(from: defaults)
        defer {
            Notes.restoreMargin(from: nil)
            defaults.removeObject(forKey: suiteKey)
            window.setFrame(savedFrame, display: true)
        }
        guard await keysArrive(in: document, "note margin") else { return }
        let page = editor(document), view = textView(document)
        let margin = view.noteMarks.margin
        func now() -> String { document.content.snapshot() }
        func resize(_ width: CGFloat, in target: NSWindow? = nil) async {
            (target ?? window).setFrame(NSRect(origin: savedFrame.origin, size: NSSize(width: width, height: savedFrame.height)),
                                        display: true)
            await drain()
        }
        func midpoint(_ rect: NSRect) -> NSPoint { view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil) }
        func hover(over rect: NSRect) {
            // Posting a move does not move the VM pointer into AppKit's tracking area.
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: midpoint(rect), modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            view.mouseMoved(with: event)
        }
        let item = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu?.items.first { $0.title == "Show Notes in Margin" }
        func checked() -> Bool {
            guard let item else { return false }
            item.menu?.update()
            return item.state == .on
        }
        await resize(1200)
        view.arm(caret: 0)
        await drain()
        let column = page.container as? ColumnContainer
        let centered = column?.columnLeft ?? 0
        check("note margin: off by default", !Notes.marginShown && !checked() && margin.frames.isEmpty)

        await press("m", [.control, .command])
        let opened = await until(2) { margin.frames.count == 2 }
        check("note margin: ⌃⌘M opens the margin and checks the menu item",
              opened && checked() && (column?.columnLeft ?? centered) < centered)
        check("note margin: the choice is stored in UserDefaults", defaults.bool(forKey: suiteKey))
        Notes.restoreMargin(from: nil)
        Notes.restoreMargin(from: defaults)
        let restored = await until(2) { margin.frames.count == 2 }
        check("note margin: the stored choice is restored", restored && Notes.marginShown && checked())

        await resize(850)
        let narrow = await until(2) { !view.noteMarks.hasMargin && margin.frames.isEmpty }
        check("note margin: a narrow window falls back to marks", narrow && Notes.marginShown && checked()
              && view.noteMarks.visibleMarks().count == 2)
        await resize(1200)
        let wideAgain = await until(2) { margin.frames.count == 2 }
        check("note margin: widening brings the column back", wideAgain && view.noteMarks.hasMargin)

        let marks = view.noteMarks.visibleMarks()
        guard marks.count == 2, margin.frames.count == 2 else {
            check("note margin: two rows and their marks are visible", false)
            return
        }
        let first = marks[0].note
        let rest = margin.frames
        check("note margin: the first card is level with its line", abs(rest[0].minY - marks[0].line.minY) < 1)
        check("note margin: overlapping notes are placed eight points apart",
              marks[1].line.minY < rest[0].maxY + 8 && abs(rest[1].minY - rest[0].maxY - 8) < 1)
        check("note margin: resting text truncates at two lines", rest[0].height == 52 && margin.isTruncated(first))

        func expanded() -> Bool {
            margin.isActive(first.range.location) && !margin.isTruncated(first) && (margin.frames.first?.height ?? 0) > 52
        }
        func hoverState() -> String {
            "active \(margin.isActive(first.range.location)), truncated \(margin.isTruncated(first)), first row \(margin.frames.first ?? .zero)"
        }
        hover(over: marks[0].mark)
        let markHovered = await until(2, expanded)
        check("note margin: hovering the mark reveals the full note", markHovered && !view.noteMarks.isShowingCard, hoverState())
        hover(over: NSRect(x: 5, y: 30, width: 1, height: 1))
        let collapses = await until(2) {
            margin.isTruncated(first) && !margin.isActive(first.range.location) && margin.frames.first?.height == 52
        }
        check("note margin: leaving restores the two-line cut", collapses)
        hover(over: rest[0])
        let cardHovered = await until(2, expanded)
        check("note margin: hovering the card lights its mark and reveals the full note", cardHovered, hoverState())

        await click(at: midpoint(rest[0]), in: window)
        let edits = await until(2) { margin.field?.input.string == words }
        let input = margin.field?.input
        check("note margin: clicking opens the editor in place with its caret at the end",
              edits && input === window.firstResponder && input?.selectedRange().location == (words as NSString).length
                  && input?.undoManager !== view.undoManager && margin.field?.view.frame.origin == rest[0].origin && Notes.field == nil
                  && !page.subviews.contains { $0 is NoteDim })
        check("note margin: notes below move down while editing", (margin.frames.last?.minY ?? 0) > rest[1].minY)
        await type(" Ask Jo.")
        await press(.returnKey)
        let saved = await until(2) { margin.field == nil && now() == source.replacingOccurrences(of: words, with: words + " Ask Jo.") }
        check("note margin: Return saves one Edit Note step", saved && view.undoManager?.undoActionName == "Edit Note")
        await press("z", [.command])
        check("note margin: one ⌘Z restores the edit", now() == source)

        view.arm(caret: 0)
        await drain()
        if let row = margin.frames.first { await click(at: midpoint(row), in: window) }
        await until(2) { margin.field?.input.string == words }
        await type(" Ask Sam.")
        await click(on: (source as NSString).range(of: "Last stop.").location, in: document)
        let clickedAway = await until(2) { margin.field == nil && now() == source.replacingOccurrences(of: words, with: words + " Ask Sam.") }
        check("note margin: clicking in the text writes one Edit Note step", clickedAway && view.undoManager?.undoActionName == "Edit Note")
        await press("z", [.command])

        view.arm(caret: 0)
        await drain()
        if let row = margin.frames.first { await click(at: midpoint(row), in: window) }
        await until(2) { margin.field?.input.string == words }
        await type(" Ask Lee.")
        await resize(850)
        let keptOnResize = await until(2) {
            margin.field == nil && !view.noteMarks.hasMargin && now() == source.replacingOccurrences(of: words, with: words + " Ask Lee.")
        }
        check("note margin: making the window too narrow writes the edit", keptOnResize)
        await press("z", [.command])
        await resize(1200)

        view.arm(caret: 0)
        await drain()
        let rowsReady = await until(2) { margin.frames.count == 2 }
        if rowsReady, let row = margin.frames.last { await click(at: midpoint(row), in: window) }
        await until(2) { margin.field?.input.string == second }
        var trashHit = false
        if let button = margin.field?.trashButton {
            let at = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            trashHit = window.contentView?.superview?.hitTest(at) === button
            if trashHit { button.performClick(nil) }
        }
        let deleted = await until(2) { margin.field == nil && now() == source.replacingOccurrences(of: "<!-- note: \(second) -->", with: "") }
        check("note margin: trash deletes one note as one Delete Note step",
              trashHit && deleted && view.undoManager?.undoActionName == "Delete Note")
        await press("z", [.command])
        check("note margin: one ⌘Z restores the deleted note", now() == source)

        if let row = margin.frames.first { await click(at: midpoint(row), in: window) }
        let openedForSave = await until(2) { margin.field?.input.string == words && margin.field?.input === window.firstResponder }
        let draft = words + " Ask Jo."
        if openedForSave { await type(" Ask Jo.") }
        let beforeSave = now()
        let fieldBeforeSave = margin.field?.input.string
        let focusedBeforeSave = margin.field?.input === window.firstResponder
        let editedBeforeSave = document.isDocumentEdited
        let saveTarget = NSApp.target(forAction: #selector(NSDocument.save(_:))) as? NSDocument
        let draftReady = openedForSave && fieldBeforeSave == draft && beforeSave == source
        let savedNote = source.replacingOccurrences(of: words, with: draft)
        if openedForSave { await press("s", [.command]) }
        let wroteDraft = await until(3) { self.bytes(url) == Array(savedNote.utf8) && !document.isDocumentEdited }
        check("note margin: ⌘S writes the open margin draft to disk", draftReady && wroteDraft,
              "opened \(openedForSave), draft ready \(draftReady), field matches \(fieldBeforeSave == draft), "
              + "field \(fieldBeforeSave?.debugDescription ?? "nil"), expected field \(draft.debugDescription), "
              + "focused \(focusedBeforeSave), source matches \(beforeSave == source), source \(beforeSave.debugDescription), "
              + "edited before \(editedBeforeSave), Save targets document \(saveTarget === document), wrote draft \(wroteDraft), "
              + "disk matches \(self.bytes(url) == Array(savedNote.utf8)), disk \(self.text(url)?.debugDescription ?? "nil"), "
              + "expected disk \(savedNote.debugDescription), edited after \(document.isDocumentEdited), "
              + "field after \(margin.field?.input.string.debugDescription ?? "nil"), "
              + "sheet seen \(window.attachedSheet != nil || NSApp.modalWindow != nil)")
        if margin.field != nil { await press(.escape) }

        await press("m", [.control, .command])
        let closed = await until(2) { margin.frames.isEmpty && !view.noteMarks.hasMargin }
        check("note margin: ⌃⌘M turns it off and clears the stored choice",
              closed && !checked() && !defaults.bool(forKey: suiteKey) && column?.columnLeft == centered)

        // Use a fresh file so Close starts clean even when the Save check fails.
        let closeSource = "# Trip plan\n\nSecond stop. <!-- note: \(second) -->\n\nLast stop.\n"
        let closeURL = write("notes/margin-close.md", closeSource)
        let closeCheck = "note margin: ⌘W on an unedited tab with a draft asks, and Cancel keeps the edit"
        guard let closingDocument = await open(closeURL), let closingWindow = self.window(closingDocument) else {
            check(closeCheck, false, "could not open the saved fixture")
            return
        }
        let closingView = textView(closingDocument)
        let closingMargin = closingView.noteMarks.margin
        closingWindow.makeKeyAndOrderFront(nil)
        await resize(1200, in: closingWindow)
        closingView.arm(caret: 0)
        closingView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        defaults.set(true, forKey: suiteKey)
        Notes.restoreMargin(from: defaults)
        let rowReady = await until(2) {
            NSApp.keyWindow === closingWindow && Notes.marginShown && closingView.noteMarks.hasMargin
                && closingMargin.frames.count == 1
        }
        let marginSetup = "key window \(NSApp.keyWindow === closingWindow), window width \(closingWindow.frame.width), "
            + "margin shown \(Notes.marginShown), has margin \(closingView.noteMarks.hasMargin), rows \(closingMargin.frames.count)"
        if rowReady, let row = closingMargin.frames.first {
            let at = closingView.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
            await click(at: at, in: closingWindow)
        }
        let openedForClose = await until(2) {
            closingMargin.field?.input.string == second && closingMargin.field?.input === closingWindow.firstResponder
        }
        if openedForClose { await type(" Ask Sam.") }
        let closingDraft = second + " Ask Sam."
        let fieldBeforeClose = closingMargin.field?.input.string
        let focusedBeforeClose = NSApp.keyWindow === closingWindow && closingMargin.field?.input === closingWindow.firstResponder
        let beforeClose = closingDocument.content.snapshot()
        let editedBeforeClose = closingDocument.isDocumentEdited
        let cleanWithDraft = rowReady && openedForClose && focusedBeforeClose && !editedBeforeClose
            && beforeClose == closeSource && fieldBeforeClose == closingDraft
        let closeTarget = NSApp.target(forAction: #selector(NSWindow.performClose(_:))) as? NSWindow
        if cleanWithDraft { await press("w", [.command]) }
        let question = cleanWithDraft ? await sheet(on: closingDocument) : nil
        let modalSeen = NSApp.modalWindow != nil
        if question != nil || modalSeen { await press(.escape) }
        let dismissed = await sheetGone(on: closingDocument)
        let keptNote = closeSource.replacingOccurrences(of: second, with: closingDraft)
        let diskMatches = self.bytes(closeURL) == Array(closeSource.utf8)
        let keptText = closingDocument.content.snapshot()
        let stayedOpen = documents.contains { $0 === closingDocument } && closingWindow.isVisible
        check(closeCheck, cleanWithDraft && question != nil && dismissed && stayedOpen && closingDocument.isDocumentEdited
              && keptText == keptNote && diskMatches,
              marginSetup + ", row ready \(rowReady), opened \(openedForClose), focused \(focusedBeforeClose), "
              + "draft ready \(cleanWithDraft), field matches \(fieldBeforeClose == closingDraft), "
              + "field \(fieldBeforeClose?.debugDescription ?? "nil"), expected field \(closingDraft.debugDescription), "
              + "source matches \(beforeClose == closeSource), source \(beforeClose.debugDescription), edited before \(editedBeforeClose), "
              + "Close targets window \(closeTarget === closingWindow), sheet seen \(question != nil), modal seen \(modalSeen), "
              + "dismissed \(dismissed), window stayed open \(stayedOpen), edited after \(closingDocument.isDocumentEdited), "
              + "kept text matches \(keptText == keptNote), text \(keptText.debugDescription), expected text \(keptNote.debugDescription), "
              + "disk matches \(diskMatches), disk \(self.text(closeURL)?.debugDescription ?? "nil"), expected disk \(closeSource.debugDescription), "
              + "field after \(closingMargin.field?.input.string.debugDescription ?? "nil")")
    }

    /// A note on lines of a code block. ⌥⌘M on two selected lines of code puts
    /// `<!-- note: lines 2-3: … -->` on its own line above the fence, the code untouched; its line
    /// takes no room, its mark is in the right margin beside line 2, a click shows "Lines 2–3", one ⌘Z.
    func testBlockNotes() async {
        let text = "Code:\n\n```sh\necho one\necho two\necho three\n```\n\nlast\n"
        let url = write("notes/code.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("block notes: opens", false)
            return
        }
        guard await keysArrive(in: document, "block notes") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        let source = text as NSString
        var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }

        let two = source.range(of: "echo two"), three = source.range(of: "echo three")
        view.setSelectedRange(NSRange(two.location..<NSMaxRange(three)))
        await drain()
        await press("m", [.command, .option])
        await until(2) { field != nil }
        check("block notes: ⌥⌘M in a code block opens the field", field != nil)
        await pause(0.3)
        await type("one call")
        await press(.returnKey)
        await until(2) { field == nil }
        let added = text.replacingOccurrences(of: "```sh", with: "<!-- note: lines 2-3: one call -->\n```sh")
        check("block notes: Return puts the note on its own line above the fence, the code untouched", now() == added, now().debugDescription)

        // Its line takes no room; its mark is beside line 2 of the code, right of the column.
        view.setSelectedRange(NSRange(location: (added as NSString).range(of: "last").location, length: 0))
        await drain()
        let layout = view.layoutManager!
        layout.ensureLayout(for: view.textContainer!)
        let noteLine = (added as NSString).range(of: "<!-- note").location
        let height = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: noteLine), effectiveRange: nil).height
        let lineTwo = (added as NSString).range(of: "echo two").location
        let top = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: lineTwo), effectiveRange: nil).minY + view.textContainerOrigin.y
        let mark = view.noteMarks.visibleMarks().first?.mark
        check("block notes: its line takes no room, its mark is beside line 2", height == 0 && mark?.minY == top,
              "height \(height), mark \(String(describing: mark)), line 2 at \(top)")
        if let mark {
            await click(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: window)
        }
        await until(2) { field != nil }
        let labels = field.map { Self.descendants(of: $0.view).compactMap { ($0 as? NSTextField)?.stringValue } } ?? []
        check("block notes: a click on the mark opens Lines 2–3 and the note", labels.contains("Lines 2–3") && field?.input.string == "one call", "\(labels) \(field?.input.string ?? "no field")")
        await press(.escape)
        await until(2) { field == nil }

        await press("z", [.command])
        check("block notes: one ⌘Z takes the note line back", now() == text, now().debugDescription)
        await press("s", [.command])
    }

    /// The note is made where the selection is: in a table and in a code block both taller than the
    /// window, ⌥⌘M opens the field at the selection, and nothing scrolls, before or after Return.
    func testNotesInPlace() async {
        let rows = (1...80).map { "| step \($0) | done \($0) |" }.joined(separator: "\n")
        let wrapped = (1...30).map { "| step \($0) | done \($0) " + String(repeating: "and a long text that wraps in its cell ", count: 8) + "| again \($0) "
            + String(repeating: "and another long text that wraps ", count: 8) + "|" }.joined(separator: "\n")
        let code = (1...80).map { "echo \($0)" }.joined(separator: "\n")
        let cases = [("a table", "| a | b |\n|---|---|\n\(rows)\n\nlast\n", "done 60", false),
                     ("a wrapped table", "| a | b | c |\n|---|---|---|\n\(wrapped)\n\nlast\n", "done 20", false),
                     ("a code block", "Code:\n\n```sh\n\(code)\n```\n\nlast\n", "echo 60", true)]
        for (index, (name, text, word, isCode)) in cases.enumerated() {
            let url = write("notes/place-\(index).md", text)
            guard let document = await open(url) else {
                check("notes in place: \(name) opens", false)
                continue
            }
            guard await keysArrive(in: document, "notes in place") else { return }
            let view = textView(document), page = editor(document)
            func now() -> String { document.content.snapshot() }
            func top() -> CGFloat { page.contentView.bounds.minY }
            var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }
            let place = (text as NSString).range(of: word)
            // The caret in a cell; the code selected, as its line is named.
            view.arm(caret: NSMaxRange(place))
            if isCode { view.setSelectedRange(place) }
            view.scrollRangeToVisible(place)
            let caretAt = page.caretRect(at: NSMaxRange(place))
            page.contentView.scroll(to: NSPoint(x: page.contentView.bounds.minX, y: (caretAt.maxY + 60 - page.contentView.bounds.height).rounded()))
            page.reflectScrolledClipView(page.contentView)
            await drain()
            let before = top()
            let nearBottom = abs(page.contentView.bounds.maxY - caretAt.maxY - 60) < 2
            var shown: NSPopover?
            let observer = NotificationCenter.default.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: .main) { notification in
                MainActor.assumeIsolated { shown = notification.object as? NSPopover }
            }
            await press("m", [.command, .option])
            await until(3) { shown != nil && shown === Notes.field }
            NotificationCenter.default.removeObserver(observer)
            let box = field?.view.window?.frame ?? .zero
            let caretOnScreen = view.window!.convertToScreen(view.convert(caretAt, to: nil))
            check("notes in place: ⌥⌘M in \(name) opens the field at the selection, nothing scrolls",
                  nearBottom && before > 0 && top() == before && box.insetBy(dx: -8, dy: -8).intersects(caretOnScreen),
                  "near the bottom \(nearBottom), scroll \(before) → \(top()), field \(box), caret \(caretOnScreen)")
            await type("check it")
            await press(.returnKey)
            await until(2) { field == nil }
            await drain()
            let added = isCode ? text.replacingOccurrences(of: "```sh", with: "<!-- note: line 60: check it -->\n```sh")
                : (text as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(place), length: 0), with: "<!-- note: check it -->")
            check("notes in place: Return puts the note of \(name) in its place, nothing scrolls", now() == added && abs(top() - before) < 0.5,
                  "scroll \(before) → \(top()), text \(now() == added ? "as expected" : now().debugDescription)")
            // The caret still where Return left it: the mark is drawn where the note was made.
            let mark = view.noteMarks.visibleMarks().first?.mark
            check("notes in place: the mark of \(name) is beside the text it is on", mark.map { caretAt.contains(NSPoint(x: caretAt.midX, y: $0.midY)) } == true,
                  "mark \(String(describing: mark)), text at \(caretAt)")
            await press("z", [.command])
            check("notes in place: one ⌘Z takes the note of \(name) back", now() == text)
            document.updateChangeCount(.changeCleared)
            document.close()
            await drain()
        }
    }

    /// A view and every view in it, depth first.
    static func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants(of: $0) } }
}
