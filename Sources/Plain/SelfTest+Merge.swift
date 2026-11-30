import AppKit
import PlainKit

/// An agent's write merges into unsaved edits. The test types without saving, then rewrites
/// another part of the file on disk, both in place and by renaming a new file over it. Both edits
/// show in the tab, with a mark only on the agent's. ⌘Z removes the agent's edit and ⌘S saves without
/// asking. Edits to separate words on one line also merge. SelfTest+Conflicts.swift covers a write
/// on the same word as the user's edit.
extension SelfTest {
    private func longPlan(_ edit: (inout [String]) -> Void = { _ in }) -> String {
        var lines = (1...120).map { "Line \($0) of the plan." }
        edit(&lines)
        return lines.joined(separator: "\n") + "\n"
    }

    func testMerge() async {
        for byRename in [false, true] {
            let way = byRename ? "by a new file renamed over it" : "in place"
            let first = longPlan()
            let url = write("merge/plan-\(byRename ? "rename" : "inplace").md", first)
            guard let document = await open(url), let controller = document.editorController else {
                check("merge \(way): opens", false)
                continue
            }
            guard await keysArrive(in: document, "merge \(way)") else { continue }
            // Line 61 at the top of the window, the caret on line 70.
            controller.restore(EditorWindowController.Place(topLine: 60, offset: 0, caretLine: 69, caretColumn: 0))
            await pause(0.3)
            await type("Mine: ")
            let mine = document.content.snapshot()
            let caret = textView(document).selectedRange()
            check("merge \(way): setup, his edit is not saved, line 61 at the top",
                  document.isDocumentEdited && mine.contains("Mine: Line 70") && lineAtTop(document).hasPrefix("Line 61 "),
                  lineAtTop(document))

            // The agent adds two lines above the window, one with a long link that takes fewer rows
            // once styled, and changes line 100.
            let added = ["An agent's first new line, see [the link](https://example.com/" + String(repeating: "a-long-path/", count: 30) + ").",
                         "An agent's second new line."]
            let theirs = longPlan { lines in
                lines[99] = "Line 100 of the plan, rewritten by the agent."
                lines.insert(contentsOf: added, at: 55)
            }
            rewrite(url, theirs, byRename: byRename)
            let expected = theirs.replacingOccurrences(of: "Line 70 ", with: "Mine: Line 70 ")
            let merged = await until(4) { document.content.string == expected && self.editor(document).changeMarks.isCurrent }
            await pause(0.3)
            check("merge \(way): both edits are in the tab, still unsaved", merged && document.isDocumentEdited && text(url) == theirs,
                  document.content.string.debugDescription)
            let shift = (added.map { $0 + "\n" }.joined() as NSString).length
            check("merge \(way): the caret stays after what he typed",
                  textView(document).selectedRange() == NSRange(location: caret.location + shift, length: 0),
                  "\(textView(document).selectedRange()) was \(caret)")
            check("merge \(way): the same line stays at the top of the window", lineAtTop(document).hasPrefix("Line 61 "),
                  lineAtTop(document))
            let tinted = editor(document).changeMarks.blocks.flatMap(\.added).map { (document.content.string as NSString).substring(with: $0) }
            check("merge \(way): the agent's part is marked, his is not",
                  editor(document).changeCount == 2 && tinted.contains { $0.contains("agent's first") }
                    && tinted.contains { $0.contains("rewritten") } && !tinted.contains { $0.contains("Mine") }
                    && document.editorController?.titleView.summary == "2 changes", "\(tinted) \(document.editorController?.titleView.summary ?? "")")
            check("merge \(way): the Edit menu says Undo Changes from Disk",
                  document.undoManager?.undoMenuItemTitle == "Undo Changes from Disk", document.undoManager?.undoMenuItemTitle ?? "")

            await press("z", [.command])
            await until(2) { self.editor(document).changeMarks.isCurrent }
            check("merge \(way): ⌘Z takes the agent's part out, his edit stays",
                  document.content.string == mine && editor(document).changeCount == 0 && document.isDocumentEdited,
                  document.content.string.debugDescription)

            // Edit > Redo: which key makes ⇧⌘Z depends on the keyboard layout.
            let edit = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
            edit?.update()
            if let edit, let redo = edit.items.firstIndex(where: { $0.title == "Redo Changes from Disk" }), edit.items[redo].isEnabled {
                edit.performActionForItem(at: redo)
            }
            await drain()
            await until(2) { document.content.string == expected }
            check("merge \(way): Edit > Redo Changes from Disk puts it back", document.content.string == expected)

            await press("s", [.command])
            let asked = await sheet(on: document, timeout: 0.8)
            await until(2) { !document.isDocumentEdited }
            check("merge \(way): ⌘S writes with no question, the bytes are the tab's text",
                  asked == nil && !document.isDocumentEdited && text(url) == expected)
            if asked != nil { await press(.returnKey); _ = await sheetGone(on: document) }
            SeenStore.flush()
            let changes = await mergeChanges(url)
            let changed = changes.components(separatedBy: "\n")
                .filter { ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
            check("merge \(way): Plain --changes shows only his edit",
                  changed == ["-Line 70 of the plan.", "+Mine: Line 70 of the plan."], changes.debugDescription)
            await closeAll()
        }

        // An edit to another word on the same line merges with the user's edit.
        let line = "# Plan\n\nShip the plan on Monday.\n\nAsk the team.\n"
        let lineURL = write("merge/same-line.md", line)
        let lineDocument = await open(lineURL)
        if lineDocument == nil { check("merge, same line, other words: opens", false) }
        if let document = lineDocument, await keysArrive(in: document, "merge, same line, other words") {
            textView(document).setSelectedRange(NSRange(location: (line as NSString).range(of: "plan on").location, length: 0))
            await type("new ")
            let mine = document.content.snapshot()
            rewrite(lineURL, line.replacingOccurrences(of: "Monday", with: "Tuesday"), byRename: true)
            let expected = "# Plan\n\nShip the new plan on Tuesday.\n\nAsk the team.\n"
            let merged = await until(4) { document.content.string == expected && self.editor(document).changeMarks.isCurrent }
            check("merge, same line, other words: both are in the line, still unsaved", merged && document.isDocumentEdited,
                  document.content.string.debugDescription)
            let tinted = editor(document).changeMarks.blocks.flatMap(\.added).map { (document.content.string as NSString).substring(with: $0) }
            check("merge, same line, other words: the agent's word is marked, his is not",
                  tinted.contains { $0.contains("Tuesday") } && !tinted.contains { $0.contains("new") } && document.editorController?.titleView.summary == "1 change",
                  "\(tinted) \(document.editorController?.titleView.summary ?? "")")
            // Keep all: the marks go, and the counts with them.
            await press(keyCode: 16, [.maskCommand, .maskAlternate])
            check("merge, same line, other words: Keep all clears the marks, the counts go",
                  editor(document).changeCount == 0 && editor(document).baseline == nil
                    && document.editorController?.titleView.summary == "", document.editorController?.titleView.summary ?? "")
            await press("z", [.command])
            await until(2) { self.editor(document).changeMarks.isCurrent }
            check("merge, same line, other words: ⌘Z takes the agent's word out, his stays",
                  document.content.string == mine && editor(document).changeCount == 0 && document.isDocumentEdited,
                  document.content.string.debugDescription)
        }
        await closeAll()
    }

    /// `Plain --changes`, as an agent runs it, on the store of this run.
    private func mergeChanges(_ url: URL) async -> String {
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
}
