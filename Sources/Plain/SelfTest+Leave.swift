import AppKit
import PlainKit

/// Leaving a tab saves it, with no ⌘S and no question. What needs a decision stays unsaved.
extension SelfTest {
    /// Another app comes to the front, as a ⌘-tab or a click on a terminal brings it.
    private func leavePlain() async -> Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return false }
        NSApp.yieldActivation(to: finder)
        finder.activate()
        return await until(4) { !NSApp.isActive }
    }

    private func front(_ document: Document) async {
        window(document)?.makeKeyAndOrderFront(nil)
        await until(2) { NSApp.keyWindow === self.window(document) }
        await drain()
    }

    private func asked(_ document: Document) -> Bool { window(document)?.attachedSheet != nil || NSApp.modalWindow != nil }

    func testSaveOnLeaving() async {
        // The empty tab Plain starts with goes: ⌘1 and ⌘2 are the two files.
        await closeAll()
        let url = write("leave/plan.md", "plan\n"), otherURL = write("leave/other.md", "other\n")
        guard let document = await open(url), let other = await open(otherURL) else { return check("leave: opens", false) }
        await front(document)
        guard await keysArrive(in: document, "leave") else { return }

        // Another tab.
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("A")
        await pause(0.5)
        check("leave: nothing is written while he types", text(url) == "plan\n" && document.isDocumentEdited)
        await press("2", [.command])
        check("leave: going to another tab saves, with no question",
              frontTab(window(document)) === window(other) && text(url) == "Aplan\n" && !document.isDocumentEdited && !asked(document) && !asked(other),
              "disk \(text(url)?.debugDescription ?? "nil")")

        // Another app, twice, typing on where he was, with no click: each time what he typed since.
        await press("1", [.command])
        for (typed, expected) in [("B", "ABplan\n"), ("C", "ABCplan\n")] {
            await type(typed)
            let edited = document.isDocumentEdited
            let away = await leavePlain()
            let saved = await until(2) { self.text(url) == expected }
            check("leave: going to another app saves “\(typed)”, with no question", edited && away && saved && !document.isDocumentEdited && !asked(document),
                  "edited \(edited) away \(away) disk \(text(url)?.debugDescription ?? "nil")")
            await regainFront()
        }

        // Typed on right after ⌘S: an edit of its own.
        await type("D")
        await press("s", [.command])
        await type("E")
        check("leave: typed on after ⌘S, the tab counts as edited again", document.isDocumentEdited && text(url) == "ABCDplan\n")
        await press("2", [.command])
        check("leave: and that is saved too", text(url) == "ABCDEplan\n", text(url) ?? "nil")
        await press("1", [.command])
        await press("z", [.command])
        check("leave: ⌘Z still takes back what was saved", document.content.string != "ABCDEplan\n" && document.isDocumentEdited)
        await press("z", [.command, .shift])

        // A key typed and taken back: the file is not touched.
        await press("s", [.command])
        let before = stamp(url)
        await type("x")
        await press(.delete)
        await press("2", [.command])
        check("leave: a key typed and deleted leaves the file untouched", stamp(url) == before && !document.isDocumentEdited)

        // A letter deleted and typed back, left, then typed on where he was: that is an edit, and is saved.
        await press("1", [.command])
        let whole = document.content.snapshot(), length = (whole as NSString).length
        textView(document).setSelectedRange(NSRange(location: length - 1, length: 0))
        await press(.delete)
        await type(String((whole as NSString).substring(with: NSRange(location: length - 2, length: 1))))
        let same = document.content.string == whole
        _ = await leavePlain()
        let clean = await until(2) { !document.isDocumentEdited }
        await regainFront()
        await type("F")
        let counted = document.isDocumentEdited
        _ = await leavePlain()
        await until(2) { self.text(url)?.hasSuffix("F\n") == true }
        check("leave: a letter deleted and typed back, then typed on after leaving: edited again, and saved",
              same && clean && counted && text(url)?.hasSuffix("F\n") == true,
              "same \(same) clean \(clean) edited \(counted) disk \(text(url)?.debugDescription ?? "nil")")
        await regainFront()
        await press("2", [.command])

        // A note half typed goes in the file; one Plain cannot write stays open.
        let noteURL = write("leave/note.md", "Take the train.\n")
        if let noted = await open(noteURL) {
            textView(noted).setSelectedRange(NSRange(location: 14, length: 0))
            await press("m", [.command, .option])
            await until(2) { Notes.field?.isShown == true }
            await pause(0.3)
            await type("Which one")
            let away = await leavePlain()
            let saved = await until(2) { self.text(noteURL)?.contains("<!-- note: Which one -->") == true }
            check("leave: a note being typed is saved too", away && saved, "away \(away) disk \(text(noteURL)?.debugDescription ?? "nil")")
            await regainFront()
        }

        // What needs a decision stays unsaved, and leaving asks nothing.
        await front(document)
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("Mine ")
        try? Data("Theirs\n".utf8).write(to: url)
        await until(4) { !document.conflicts.isEmpty }
        await press("2", [.command])
        check("leave: with a conflict open, nothing is saved nor asked", text(url) == "Theirs\n" && document.isDocumentEdited
              && document.conflicts.count == 1 && !asked(document) && !asked(other), "conflicts \(document.conflicts.count)")

        await front(other)
        textView(other).setSelectedRange(NSRange(location: 0, length: 0))
        unlink(otherURL.path)
        await type("Z")
        await press("1", [.command])
        check("leave: a deleted file is not made again", !FileManager.default.fileExists(atPath: otherURL.path) && other.isDocumentEdited && !asked(other))

        let lockedURL = write("leave/locked.md", "locked\n")
        if let locked = await open(lockedURL) {
            chmod(lockedURL.path, 0o444)
            textView(locked).setSelectedRange(NSRange(location: 0, length: 0))
            await type("Z")
            await press("1", [.command])
            await pause(0.4)
            check("leave: a save that fails shows nothing, and the tab stays edited",
                  text(lockedURL) == "locked\n" && locked.isDocumentEdited && !asked(locked) && !asked(document))
            await front(locked)
            await press("w", [.command])
            let question = await sheet(on: locked)
            check("leave: ⌘W on it then asks", question != nil)
            if question != nil { await press(.escape); _ = await sheetGone(on: locked) }
            chmod(lockedURL.path, 0o644)
        }

        await press("n", [.command])
        if let untitled = documents.first(where: { $0.fileURL == nil }) {
            await type("Z")
            await press("1", [.command])
            check("leave: a tab with no file stays as it is, with no question", untitled.isDocumentEdited && untitled.fileURL == nil && !asked(untitled))
        }
        await closeAll()
    }

    /// A note in the margin Plain cannot write, because it holds `--`, is not lost by leaving.
    func testLeaveRefusedNote() async {
        let url = write("leave/margin.md", "# Trip\n\nFirst stop. <!-- note: Check it. -->\n")
        guard let document = await open(url), let window = window(document) else { return check("leave: a file with a note opens", false) }
        let view = textView(document), margin = view.noteMarks.margin, frame = window.frame
        window.setFrame(NSRect(origin: frame.origin, size: NSSize(width: 1300, height: frame.height)), display: true)
        view.arm(caret: 0)
        if !Notes.marginShown { await press("m", [.control, .command]) }
        await until(2) { margin.frames.count == 1 }
        if let row = margin.frames.first {
            await click(at: view.convert(NSPoint(x: row.midX, y: row.midY), to: nil), in: window)
        }
        let opened = await until(2) { margin.field != nil }
        // As typed: macOS may otherwise make the two hyphens a dash, which can be written.
        margin.field?.input.isAutomaticDashSubstitutionEnabled = false
        if opened { await type(" Use --wait") }
        let draft = margin.field?.input.string
        let away = await leavePlain()
        await pause(0.4)
        check("leave: a note that cannot be written stays open with its words",
              opened && away && draft == "Check it. Use --wait" && margin.field?.input.string == draft && text(url) == "# Trip\n\nFirst stop. <!-- note: Check it. -->\n",
              "opened \(opened) away \(away) draft \(draft ?? "nil") now \(margin.field?.input.string ?? "none")")
        await regainFront()
        await press(.escape)
        if Notes.marginShown { await press("m", [.control, .command]) }
        window.setFrame(frame, display: true)
        await closeAll()
    }
}
