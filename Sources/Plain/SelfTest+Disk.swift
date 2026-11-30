import AppKit
import PlainKit

/// Files that change on disk while they are open. Agents rewrite files all day.
extension SelfTest {
    private func longText(_ version: String, lines: Int = 300) -> String {
        (1...lines).map { "Line \($0) of the \(version) version, with **bold** and a [link](https://example.com/\($0))." }
            .joined(separator: "\n") + "\n"
    }

    /// The two ways a program writes a file.
    func rewrite(_ url: URL, _ text: String, byRename: Bool) {
        if byRename {
            let incoming = url.deletingLastPathComponent().appendingPathComponent(".incoming-\(UUID().uuidString.prefix(6))")
            try? Data(text.utf8).write(to: incoming)
            rename(incoming.path, url.path)
        } else if let handle = try? FileHandle(forWritingTo: url) {
            try? handle.truncate(atOffset: 0)
            handle.write(Data(text.utf8))
            try? handle.close()
        }
    }

    /// The source line drawn at the top of the window, read from the layout.
    func lineAtTop(_ document: Document) -> String {
        let editor = editor(document)
        let view = editor.textView
        let clip = editor.contentView
        let top = view.convert(clip.bounds.origin, from: clip).y
        let point = NSPoint(x: Theme.textInset.width + 8, y: top - view.textContainerOrigin.y + Theme.lineHeight / 2)
        let glyph = editor.layoutManager.glyphIndex(for: point, in: editor.container)
        let text = view.string as NSString
        guard text.length > 0 else { return "" }
        let character = min(editor.layoutManager.characterIndexForGlyph(at: glyph), text.length - 1)
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: character, length: 0))
        return text.substring(with: NSRange(location: start, length: contentsEnd - start))
    }

    // MARK: reload

    func testReload() async {
        for byRename in [false, true] {
            let way = byRename ? "replaced by a new file renamed over it" : "overwritten in place"
            let url = write("disk/reload-\(byRename ? "rename" : "inplace").md", longText("first"))
            guard let document = await open(url), let controller = document.editorController else {
                check("reload, \(way): opens", false)
                continue
            }
            // Scroll down: line 121 at the top of the window.
            controller.restore(EditorWindowController.Place(topLine: 120, offset: 0, caretLine: 0, caretColumn: 0))
            await pause(0.3)
            let before = lineAtTop(document)
            check("reload, \(way): setup, line 121 is at the top", before.hasPrefix("Line 121 of the first"), before)

            let second = longText("second", lines: 320)
            rewrite(url, second, byRename: byRename)
            let reloaded = await until(4) { document.content.string == second }
            await pause(0.2)
            check("reload, \(way): with no unsaved edits the file reloads by itself", reloaded && !document.isDocumentEdited)
            let after = lineAtTop(document)
            check("reload, \(way): the same line stays at the top of the window", after.hasPrefix("Line 121 of the second"), after)
            check("reload, \(way): nothing is revealed after it and nothing can be undone",
                  textView(document).revealedLine == nil && document.undoManager?.canUndo == false)

            // The new version is one Plain has seen: an edit and a save go through without a question.
            NSApp.activate(ignoringOtherApps: true)
            textView(document).setSelectedRange(NSRange(location: 0, length: 0))
            await type("Z")
            await press("s", [.command])
            let asked = await sheet(on: document, timeout: 0.6)
            await until(2) { !document.isDocumentEdited }
            check("reload, \(way): a save after it asks no question and writes the edit",
                  asked == nil && text(url) == "Z" + second && !document.isDocumentEdited)
            if asked != nil { await press(.returnKey); _ = await sheetGone(on: document) }

            // A second rewrite, right after Plain's own save, still reloads.
            let third = longText("third", lines: 5)
            rewrite(url, third, byRename: !byRename)
            let again = await until(4) { document.content.string == third }
            check("reload, \(way): a later rewrite the other way reloads too", again && !document.isDocumentEdited)
            await closeAll()
        }

        // The line at the top is a paragraph that takes several rows, and the window starts on
        // its third row. After the rewrite it takes one row: it must still be the line at the top.
        func wrapped(_ version: String, long: Bool) -> String {
            (1...80).map { number -> String in
                let tail = number == 31 && long ? String(repeating: " and it goes on and on", count: 24) : ""
                return "Line \(number) of the \(version) version\(tail)."
            }.joined(separator: "\n") + "\n"
        }
        let url = write("disk/reload-wrapped.md", wrapped("first", long: true))
        guard let document = await open(url), let controller = document.editorController else {
            check("reload, a line that takes fewer rows: opens", false)
            return
        }
        controller.restore(EditorWindowController.Place(topLine: 30, offset: 2 * Theme.lineHeight, caretLine: 0, caretColumn: 0))
        await pause(0.3)
        let rows = controller.place()
        check("reload, a line that takes fewer rows: setup, the window starts on the third row of line 31",
              lineAtTop(document).hasPrefix("Line 31 of the first") && rows.topLine == 30 && rows.offset == 2 * Theme.lineHeight,
              "\(lineAtTop(document).prefix(30)) \(rows)")
        let shorter = wrapped("second", long: false)
        rewrite(url, shorter, byRename: true)
        let reloaded = await until(4) { document.content.string == shorter }
        await pause(0.2)
        check("reload, a line that takes fewer rows: it is still the line at the top of the window",
              reloaded && lineAtTop(document) == "Line 31 of the second version.", lineAtTop(document))
        await closeAll()
    }

    // MARK: a key during a reload

    func testReloadDropped() async {
        Document.settleTime = 1.0
        defer { Document.settleTime = 0.1 }
        let url = write("disk/pending.md", "one\ntwo\n")
        guard let document = await open(url) else {
            check("pending reload: opens", false)
            return
        }
        guard await keysArrive(in: document, "pending reload") else { return }
        await pause(1.3) // let the look that every tab gets when it comes to the front finish
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        rewrite(url, "from an agent\n", byRename: true)
        let pending = await until(3) { document.isReloadPending }
        check("pending reload: a change on disk starts a reload", pending && document.content.string == "one\ntwo\n")
        await type("K")
        let typedWhilePending = document.isReloadPending
        await pause(1.8)
        check("pending reload: the key was typed while the reload was pending", typedWhilePending)
        check("pending reload: the typed key is kept and that reload is dropped",
              document.content.string == "Kone\ntwo\n" && document.isDocumentEdited && !document.isReloadPending
                && text(url) == "from an agent\n", document.content.string.debugDescription)
        await press("s", [.command])
        let question = await sheet(on: document)
        // The key and the write touch: a conflict, so the save asks about it.
        check("pending reload: the save then asks about the open conflict",
              question != nil && labels(in: question!).contains("still open"), question.map { labels(in: $0) } ?? "no sheet")
        if question != nil { await press(.returnKey) }
        _ = await sheetGone(on: document)
        check("pending reload: Cancel leaves the disk and the text as they were",
              text(url) == "from an agent\n" && document.content.string == "Kone\ntwo\n" && document.isDocumentEdited)
    }

    // MARK: unsaved edits

    func testUnsavedKept() async {
        for byRename in [false, true] {
            let way = byRename ? "replaced by rename" : "overwritten in place"
            let url = write("disk/unsaved-\(byRename ? "rename" : "inplace").md", "mine\n")
            guard let document = await open(url) else {
                check("unsaved edits, \(way): opens", false)
                continue
            }
            if !byRename { await keysArrive(in: document, "unsaved edits") }
            textView(document).setSelectedRange(NSRange(location: 0, length: 0))
            await type("E")
            rewrite(url, "theirs\n", byRename: byRename)
            await until(4) { !document.conflicts.isEmpty }
            check("unsaved edits, file \(way): the text is left alone, the disk's line kept aside in a conflict",
                  document.content.string == "Emine\n" && document.isDocumentEdited && text(url) == "theirs\n"
                    && document.conflicts.map(\.theirs) == ["theirs\n"])
            // Its buttons are clicked for real in SelfTest+Conflicts.swift.
            if let conflict = document.conflicts.first { editor(document).decideConflict(conflict.id, takeTheirs: true) }
            await press("s", [.command])
            let question = await sheet(on: document, timeout: 1)
            if question != nil { await press(.escape); _ = await sheetGone(on: document) }
            await until(2) { !document.isDocumentEdited }
            check("unsaved edits, file \(way): Take theirs, then ⌘S writes the disk's text without asking",
                  question == nil && document.content.string == "theirs\n" && !document.isDocumentEdited && text(url) == "theirs\n")
            // And from there on the file is followed again.
            rewrite(url, "theirs again\n", byRename: byRename)
            let followed = await until(4) { document.content.string == "theirs again\n" }
            check("unsaved edits, file \(way): once clean again, the next rewrite reloads", followed)
            await closeAll()
        }
    }

    // MARK: deleted and moved

    func testDeleted() async {
        let url = write("disk/gone.md", "here\n")
        guard let document = await open(url) else {
            check("deleted file: opens", false)
            return
        }
        guard await keysArrive(in: document, "deleted file") else { return }
        unlink(url.path)
        await pause(1.6)
        check("deleted file: no crash, the tab keeps its text, the file is not recreated",
              documents.contains { $0 === document } && document.content.string == "here\n"
                && !FileManager.default.fileExists(atPath: url.path) && !document.isDocumentEdited)

        // Put back by someone else: followed again.
        try? Data("back\n".utf8).write(to: url)
        let back = await until(4) { document.content.string == "back\n" }
        check("deleted file: when it is put back, it reloads", back)

        unlink(url.path)
        await pause(0.4)
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("D")
        await pause(1.4)
        check("deleted file: typing does not recreate it",
              !FileManager.default.fileExists(atPath: url.path) && document.content.string == "Dback\n" && document.isDocumentEdited)
        await press("s", [.command])
        let dialog = await sheet(on: document, timeout: 0.8)
        if let dialog {
            print("NOTE  saving a deleted file showed: \(labels(in: dialog)) \(buttons(in: dialog).map { $0.title })")
        }
        await until(2) { !document.isDocumentEdited }
        check("deleted file: a save I choose writes it again, with no question",
              dialog == nil && text(url) == "Dback\n" && !document.isDocumentEdited)
        if dialog != nil { await press(.escape); _ = await sheetGone(on: document) }
    }

    // MARK: moved

    /// A move the way Finder makes one: through file coordination, which tells the open document.
    private func coordinatedMove(_ url: URL, to destination: URL) {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: destination,
                               options: .forReplacing, error: &error) { from, to in
            coordinator.item(at: from, willMoveTo: to)
            if (try? FileManager.default.moveItem(at: from, to: to)) != nil { coordinator.item(at: from, didMoveTo: to) }
        }
    }

    private func at(_ document: Document) -> String? { document.fileURL.map { FileCodec.resolve($0).path } }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A file moved while open, by `mv` in Terminal, by an agent or in Finder,
    /// is followed. A move to the Trash is a delete.
    func testMoved() async {
        // `mv` in Terminal, no unsaved edits, then an edit and ⌘S.
        let url = write("disk/move/before.md", "moved text\n")
        guard let document = await open(url) else {
            check("moved file: opens", false)
            return
        }
        guard await keysArrive(in: document, "moved file") else { return }
        let renamed = url.deletingLastPathComponent().appendingPathComponent("after.md")
        rename(url.path, renamed.path)
        let followed = await until(3) { self.at(document) == renamed.path && self.window(document)?.title == "after.md" }
        check("moved file, mv: the tab follows it, its title is the new name",
              followed && document.content.string == "moved text\n" && !document.isDocumentEdited,
              "at \(at(document) ?? "nil") title \(window(document)?.title ?? "nil")")
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("M")
        await press("s", [.command])
        var asked = await sheet(on: document, timeout: 0.6)
        await until(2) { !document.isDocumentEdited }
        check("moved file, mv then ⌘S: no question, the bytes are at the new place, nothing at the old one",
              asked == nil && bytes(renamed) == Array("Mmoved text\n".utf8) && !exists(url) && !document.isDocumentEdited,
              "asked \(asked.map { labels(in: $0) } ?? "nothing")")
        if asked != nil { await press(.escape); _ = await sheetGone(on: document) }

        // With unsaved edits, to another folder, then ⌘S.
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("U")
        let other = folder.appendingPathComponent("disk/move/elsewhere/moved.md")
        try? FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        rename(renamed.path, other.path)
        let again = await until(3) { self.at(document) == other.path && self.window(document)?.title == "moved.md" }
        check("moved file with unsaved edits: followed to another folder, the text kept and still unsaved",
              again && document.content.string == "UMmoved text\n" && document.isDocumentEdited)
        await press("s", [.command])
        asked = await sheet(on: document, timeout: 0.6)
        await until(2) { !document.isDocumentEdited }
        check("moved file with unsaved edits, ⌘S: the edit is at the new place, nothing at the old one",
              asked == nil && text(other) == "UMmoved text\n" && !exists(renamed) && !document.isDocumentEdited)
        if asked != nil { await press(.escape); _ = await sheetGone(on: document) }

        // The way Finder moves: followed, and ⌘S asks nothing.
        let byFinder = other.deletingLastPathComponent().appendingPathComponent("by-finder.md")
        coordinatedMove(other, to: byFinder)
        let finderFollowed = await until(3) { self.at(document) == byFinder.path && self.window(document)?.title == "by-finder.md" }
        check("moved in Finder: followed", finderFollowed, "at \(at(document) ?? "nil")")
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("F")
        await press("s", [.command])
        asked = await sheet(on: document, timeout: 0.6)
        await until(2) { !document.isDocumentEdited }
        check("moved in Finder, ⌘S: no question, the bytes are at the new place, nothing at the old one",
              asked == nil && text(byFinder) == "FUMmoved text\n" && !exists(other),
              "asked \(asked.map { labels(in: $0) } ?? "nothing")")
        if asked != nil { await press(.escape); _ = await sheetGone(on: document) }

        // Into the Trash, the way Finder moves: a delete. The tab stays where it was. The real Trash,
        // under a name of this run only, emptied of it right after.
        guard let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                       appropriateFor: byFinder, create: true) else {
            check("moved to the Trash in Finder: finds the Trash", false)
            return
        }
        let trashed = trash.appendingPathComponent("plain-selftest-\(UUID().uuidString).md")
        coordinatedMove(byFinder, to: trashed)
        await pause(1.2)
        defer { try? FileManager.default.removeItem(at: trashed) }
        check("moved to the Trash in Finder: not followed, the tab keeps its place and its text, nothing is written",
              at(document) == byFinder.path && window(document)?.title == "by-finder.md"
                && document.content.string == "FUMmoved text\n" && !exists(byFinder),
              "at \(at(document) ?? "nil")")
        await closeAll()
    }
}
