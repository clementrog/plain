import AppKit
import PlainKit

/// What changed, both ways. Plain marks what changed since the file was last
/// seen, and `Plain --changes` tells an agent what was changed in Plain. Through real keys.
extension SelfTest {
    /// How many changes and conflicts the title counts; "" with none.
    private func bar(_ document: Document) -> String { document.editorController?.titleView.summary ?? "no window" }

    /// `Plain --changes`, as an agent runs it, in another process, on the store of this run.
    private func changes(_ url: URL) async -> String {
        SeenStore.flush()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--changes", url.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["PLAIN_STORE": SeenStore.folder.path]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return "could not run" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        await until(5) { !process.isRunning }
        return String(decoding: data, as: UTF8.self)
    }

    func testSeen() async {
        let first = "# Plan\n\nShip on Monday.\n\nAsk the team.\n\nThe end.\n"
        let url = write("seen/plan.md", first)
        guard let document = await open(url) else { return check("seen: opens", false) }
        guard await keysArrive(in: document, "seen") else { return }
        check("seen: a file never shown opens with no marks", editor(document).changeCount == 0 && bar(document) == "")

        // An agent rewrites it while it is open: reloaded, and its changes are marked.
        let second = "# Plan\n\nShip on Tuesday.\n\nAsk the team.\n\nThe end, from the agent.\n"
        try? Data(second.utf8).write(to: url)
        await until(4) { document.content.string == second && self.editor(document).changeCount == 2 }
        check("seen: rewritten on disk, the title counts 2 changes", bar(document) == "2 changes",
              "\(bar(document)), text \(document.content.string.debugDescription)")

        // Next Change, Previous Change: ⌥⌘G and ⌥⇧⌘G.
        let view = textView(document)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        let tuesday = (second as NSString).range(of: "Tuesday").location
        check("seen: ⌥⌘G goes to the first change", view.selectedRange().location == tuesday, "\(view.selectedRange())")
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        let second2 = view.selectedRange().location
        await press(keyCode: 5, [.maskCommand, .maskAlternate, .maskShift])
        check("seen: ⌥⌘G again to the next, ⌥⇧⌘G back", second2 > tuesday && view.selectedRange().location == tuesday,
              "\(second2) \(view.selectedRange())")

        // The title: the file's name, and under it the lines added and removed.
        check("seen: the title says +2 \u{2212}2 after the file's name", document.editorController?.titleView.text == "+2 \u{2212}2"
              && document.editorController?.titleView.name == window(document)?.title, document.editorController?.titleView.text ?? "no window")

        // A note the user leaves on the agent's changed word does not count as part of the change.
        // The red mark for the replaced word stays through ⌘Z and Edit > Redo.
        var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }
        func marksStay() -> Bool {
            let marks = editor(document).changeMarks
            let tinted = marks.blocks.flatMap(\.added)
            return marks.isCurrent && bar(document) == "2 changes"
                && marks.blocks.flatMap(\.removed).contains { $0.text == "Monday" }
                && tinted.contains { (document.content.string as NSString).substring(with: $0) == "Tuesday" }
                && document.content.notes.allSatisfy { note in !tinted.contains { NSIntersectionRange($0, note.range).length > 0 } }
        }
        view.setSelectedRange((second as NSString).range(of: "Tuesday"))
        await drain()
        await press("m", [.command, .option])
        await until(2) { field != nil }
        await pause(0.3)
        await type("why not Monday")
        await press(.returnKey)
        await until(2) { field == nil }
        let noted = second.replacingOccurrences(of: "Tuesday", with: "Tuesday<!-- note: \"Tuesday\": why not Monday -->")
        await until(1) { marksStay() }
        check("seen: ⌥⌘M on a changed word: the note is no change, the red mark of Monday stays",
              document.content.string == noted && marksStay(), "\(bar(document)) \(document.content.string.debugDescription)")
        await press("z", [.command])
        await until(1) { marksStay() }
        check("seen: ⌘Z takes the note back, the count and the red mark stay", document.content.string == second && marksStay(),
              "\(bar(document)) \(document.content.string.debugDescription)")
        let edit = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
        edit?.update()
        if let edit, let redo = edit.items.firstIndex(where: { $0.title.hasPrefix("Redo") }), edit.items[redo].isEnabled { // "Redo Add Note"
            edit.performActionForItem(at: redo)
        }
        await drain()
        await until(1) { marksStay() }
        check("seen: Edit > Redo puts it back, the count and the red mark stay", document.content.string == noted && marksStay(),
              "\(bar(document)) \(document.content.string.debugDescription)")
        await press("z", [.command])
        await until(1) { document.content.string == second }

        // Typing outside a change: the count stays.
        view.setSelectedRange(NSRange(location: (second as NSString).range(of: "Ask").location, length: 0))
        await type("Please ")
        await until(1) { self.editor(document).changeMarks.isCurrent }
        check("seen: typing outside a change leaves the count as it was",
              document.content.string.contains("Please Ask") && bar(document) == "2 changes", bar(document))

        // Keep All Changes: ⌥⌘Y.
        await press(keyCode: 16, [.maskCommand, .maskAlternate])
        check("seen: ⌥⌘Y, Keep All Changes, clears the marks and the counts",
              editor(document).changeCount == 0 && editor(document).baseline == nil && bar(document) == ""
                && document.editorController?.titleView.summary == "", bar(document))

        // ⌘W, then open again: no marks.
        for _ in 0..<7 { await press("z", [.command]) }
        await until(1) { !document.isDocumentEdited }
        check("seen: setup, the typing undone", document.content.string == second && !document.isDocumentEdited)
        await press("w", [.command])
        await until(2) { self.document(at: url) == nil }
        check("seen: ⌘W closes the tab", self.document(at: url) == nil)
        guard let again = await open(url) else { return check("seen: opens again", false) }
        check("seen: closed and opened again, no marks", editor(again).changeCount == 0 && bar(again) == "")

        // An unsaved edit is noted. Once saved, `Plain --changes` shows it to an agent.
        textView(again).setSelectedRange(NSRange(location: (second as NSString).range(of: "The end").location, length: 0))
        await type("Last line from me.\n")
        let unsaved = await changes(url)
        check("seen: --changes, unsaved edits are noted and not shown",
              unsaved.hasPrefix("Nothing") && unsaved.contains("not saved yet") && !unsaved.contains("Last line"), unsaved)
        await press("s", [.command])
        await until(2) { !again.isDocumentEdited }
        let saved = await changes(url)
        check("seen: --changes after ⌘S shows his edit as a unified diff",
              saved.contains("+++ ") && saved.contains("+Last line from me.\n") && !saved.contains("not saved yet"), saved)
        check("seen: the file is what he saved", text(url) == (second as NSString).replacingOccurrences(of: "The end", with: "Last line from me.\nThe end"))
        await closeAll()

        // The list of headings closes when the file reloads: its places would be stale.
        let outline = write("seen/outline.md", Self.outlineText)
        guard let long = await open(outline) else { return check("seen: a file with headings opens", false) }
        textView(long).setSelectedRange(NSRange(location: 0, length: 0))
        await press(keyCode: 31, [.maskCommand, .maskShift])
        await until(2) { Commands.shown?.isShown == true }
        check("seen: setup, ⇧⌘O shows the list of sections", Commands.shown?.isShown == true && Commands.shown?.inSections == true)
        try? Data(("# New first heading\n\n" + Self.outlineText).utf8).write(to: outline)
        await until(4) { long.content.string.hasPrefix("# New first heading") }
        await until(1) { Commands.shown?.isShown != true }
        check("seen: a reload closes the list of sections", long.content.string.hasPrefix("# New") && Commands.shown?.isShown != true)

        // The ⌘/ list holds the three.
        let rows = Shortcuts.sections(of: NSApp.mainMenu ?? NSMenu()).flatMap(\.rows)
        check("seen: the list of shortcuts shows Next Change, Previous Change and Keep All Changes",
              rows.contains(Shortcuts.Row(keys: "⌥⌘G", name: "Next Change"))
              && rows.contains(Shortcuts.Row(keys: "⌥⇧⌘G", name: "Previous Change"))
              && rows.contains(Shortcuts.Row(keys: "⌥⌘Y", name: "Keep All Changes")), "\(rows.filter { $0.keys.contains("⌥⌘") })")
    }
}
