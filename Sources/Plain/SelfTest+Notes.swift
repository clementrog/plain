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

        // A click on the mark shows the note's text and moves nothing.
        let last = source.range(of: "last").location
        view.setSelectedRange(NSRange(location: last, length: 0))
        await drain()
        let mark = view.noteMarks.visibleMarks().first?.mark
        if let mark {
            await click(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: window)
        }
        check("notes: a click on the mark shows the note, the caret stays", mark != nil && view.noteMarks.isShowingCard
              && caret(document) == last, "mark \(String(describing: mark)) card \(view.noteMarks.isShowingCard) caret \(caret(document))")
        await press(.right)
        check("notes: a key hides it", !view.noteMarks.isShowingCard)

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
        let labels = view.subviews.flatMap { $0.subviews.flatMap { ($0 as? NSStackView)?.views ?? [] } }.compactMap { ($0 as? NSTextField)?.stringValue }
        check("block notes: a click on the mark shows Lines 2–3 and the note", view.noteMarks.isShowingCard && labels == ["Lines 2–3", "one call"],
              "card \(view.noteMarks.isShowingCard) \(labels)")
        await press(.right)

        await press("z", [.command])
        check("block notes: one ⌘Z takes the note line back", now() == text, now().debugDescription)
        await press("s", [.command])
    }
}
