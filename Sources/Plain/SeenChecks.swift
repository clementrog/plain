import AppKit
import PlainKit

/// `Plain --check-seen`: what Plain remembers of each file, with no window on screen, in a temp
/// folder with a store of its own. The store, the marks of what changed since the file was last
/// seen, and `Plain --changes`, run as an agent runs it, in another process.
enum SeenChecks {
    private static var passed = 0
    private static var failures: [String] = []
    private static var folder = URL(fileURLWithPath: "/")

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments.count == 2, arguments[0] == "beside" { return beside(arguments[1]) }
        folder = FileCodec.resolve(FileManager.default.temporaryDirectory.appendingPathComponent("plain-seen-\(UUID().uuidString.prefix(8))"))
        SeenStore.folder = folder.appendingPathComponent("store")
        Document.settleTime = 0.02
        store()
        baselines()
        changesCommand()
        renames()
        twoPlains()
        try? FileManager.default.removeItem(at: folder)
        print("SEEN: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    // MARK: Helpers

    private static func write(_ name: String, _ text: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    private static func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// Opened in a tab, as the app opens a file, with no window on screen.
    private static func open(_ url: URL) -> Document? {
        guard let document = try? Document(contentsOf: url, ofType: DocumentController.type(of: url)) else { return nil }
        document.makeWindowControllers()
        SeenStore.flush()
        spin(0.05)
        return document
    }

    private static func editor(_ document: Document) -> PlainEditorView { document.editorController!.editor }

    private static func save(_ document: Document) -> Bool {
        guard let url = document.fileURL else { return false }
        var outcome: Error??
        document.save(to: url, ofType: document.fileType ?? DocumentController.markdownType, for: .saveOperation) { outcome = .some($0) }
        spin(3) { outcome != nil }
        return outcome.map { $0 == nil } ?? false
    }

    private static func type(_ text: String, in document: Document, at location: Int) {
        let view = editor(document).textView
        view.setSelectedRange(NSRange(location: location, length: 0))
        view.insertText(text, replacementRange: view.selectedRange())
        spin(0.05)
    }

    private static func entry(_ url: URL) -> SeenEntry? {
        SeenStore.flush()
        return SeenStore.read(SeenStore.path(of: url))
    }

    private static func stored() -> [String] {
        SeenStore.flush()
        return ((try? FileManager.default.contentsOfDirectory(atPath: SeenStore.folder.path)) ?? []).filter { $0.hasSuffix(".json") }
    }

    // MARK: The store

    private static func store() {
        let path = folder.appendingPathComponent("a.md").path
        SeenStore.write(SeenEntry(path: path, seen: "seen\n", saved: "saved\n", other: "other\n"))
        check("store: an entry written is read back the same",
              SeenStore.read(path) == SeenEntry(path: path, seen: "seen\n", saved: "saved\n", other: "other\n"))
        var st = stat()
        check("store: its folder is the user's alone", stat(SeenStore.folder.path, &st) == 0 && st.st_mode & 0o777 == 0o700,
              String(st.st_mode & 0o777, radix: 8))
        check("store: no entry for a file never shown", SeenStore.read(folder.appendingPathComponent("b.md").path) == nil)

        // At most 500 files: the one written longest ago goes first.
        for index in 1..<SeenStore.limit { SeenStore.write(SeenEntry(path: "/evict/\(index).md", seen: "\(index)")) }
        let files = stored()
        for (index, name) in files.enumerated() {
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index - 10_000))],
                                                   ofItemAtPath: SeenStore.folder.appendingPathComponent(name).path)
        }
        // The oldest is the first in the listing now, but for `a.md`: written again, it is the newest.
        SeenStore.update(path) { $0.seen = "seen again\n" }
        let oldest = files.first { name in
            let data = try? Data(contentsOf: SeenStore.folder.appendingPathComponent(name))
            return data.flatMap { try? JSONDecoder().decode(SeenEntry.self, from: $0) }?.path != path
        }
        check("store: setup, 500 files", stored().count == SeenStore.limit, "\(stored().count)")
        SeenStore.write(SeenEntry(path: "/evict/last.md", seen: "last"))
        let left = stored()
        check("store: the 501st drops the one written longest ago, and keeps 500", left.count == SeenStore.limit
              && !left.contains(oldest ?? "") && SeenStore.read(path) != nil && SeenStore.read("/evict/last.md") != nil,
              "\(left.count) files, oldest \(oldest ?? "none") kept \(left.contains(oldest ?? ""))")
        try? FileManager.default.removeItem(at: SeenStore.folder)

        // Over 1 MB: not remembered, and opened with no marks.
        let big = write("store/big.md", String(repeating: "A line of a very large file.\n", count: 40_000))
        if let document = open(big) {
            check("store: a file over 1 MB is not remembered", entry(big) == nil && stored().isEmpty)
            document.close()
            check("store: nor when its tab closes", entry(big) == nil)
        } else {
            check("store: a file over 1 MB opens", false)
        }

        // A file followed to a new place keeps its entry.
        let url = write("store/move/notes.md", "one\n")
        guard let document = open(url) else { return check("store: a file to move opens", false) }
        let moved = folder.appendingPathComponent("store/move/renamed.md")
        rename(url.path, moved.path)
        spin(2) { document.fileURL?.lastPathComponent == "renamed.md" }
        check("store: a followed move carries the entry to the new path",
              entry(moved)?.seen == "one\n" && entry(moved)?.path == SeenStore.path(of: moved) && entry(url) == nil
              && stored().count == 1, "moved \(String(describing: entry(moved))) old \(String(describing: entry(url)))")
        document.close()
    }

    // MARK: Marks since last seen

    private static func baselines() {
        let first = "# Plan\n\nShip on Monday.\n\nAsk Léa.\n"
        let url = write("marks/plan.md", first)
        guard let document = open(url) else { return check("marks: opens", false) }
        check("marks: a file never shown opens with no marks", editor(document).baseline == nil && editor(document).changeCount == 0)
        check("marks: and is remembered from then on, as seen", entry(url)?.seen == first, String(describing: entry(url)))
        document.close()

        // An agent rewrites it while it is closed.
        let second = "# Plan\n\nShip on Tuesday.\n\nAsk Léa.\n"
        try? Data(second.utf8).write(to: url)
        guard let reopened = open(url) else { return check("marks: opens again", false) }
        let view = editor(reopened)
        // The marks come a moment after the text, from the store's queue: on a busy Mac, past `open`'s wait.
        spin(2) { view.baseline != nil }
        check("marks: opened again, the changes since it was last seen are marked",
              view.baseline == first && view.changeCount == 1 && reopened.content.string == second,
              "baseline \(String(describing: view.baseline)) \(view.changeCount) changes")
        check("marks: the window says how many", reopened.editorController?.titleView.summary == "1 change",
              reopened.editorController?.titleView.summary ?? "no window")

        // Rewritten again while open: reloaded, the marks are still since what was last seen, and add the new change.
        let third = second + "\nA new section from the agent.\n"
        try? Data(third.utf8).write(to: url)
        spin(3) { reopened.content.string == third && view.changeCount == 2 }
        check("marks: a reload keeps the marks since last seen and adds the new changes",
              reopened.content.string == third && view.baseline == first && view.changeCount == 2,
              "\(view.changeCount) changes, text \(reopened.content.string.debugDescription)")
        check("marks: two changes in the window", reopened.editorController?.titleView.summary == "2 changes")

        // The user's typing is unmarked outside a change and joins the mark inside one.
        let ask = (reopened.content.string as NSString).range(of: "Ask").location
        type("Please ", in: reopened, at: ask)
        check("marks: typing outside a change leaves the count as it was", view.changeCount == 2
              && !view.changeMarks.blocks.flatMap(\.added).contains { (reopened.content.string as NSString).substring(with: $0).contains("Please") })
        let tuesday = (reopened.content.string as NSString).range(of: "Tuesday")
        type("next ", in: reopened, at: tuesday.location)
        check("marks: typing inside a change is marked with it", view.changeCount == 2
              && view.changeMarks.blocks.flatMap(\.added).contains { (reopened.content.string as NSString).substring(with: $0).contains("next") })

        // Mark as Seen: no marks, and what is in the tab is the text last seen.
        reopened.markAsSeen(nil)
        check("marks: Mark as Seen clears the marks and the count", view.baseline == nil && view.changeCount == 0
              && reopened.editorController?.titleView.summary == "")
        check("marks: and remembers the text as seen", entry(url)?.seen == reopened.content.string)
        reopened.updateChangeCount(.changeCleared)
        reopened.close()
        check("marks: closing counts as seen, the text on disk then", entry(url)?.seen == third, String(describing: entry(url)?.seen))

        // A tab with no marks that reloads: the marks show what the rewrite changed.
        guard let calm = open(url) else { return check("marks: opens a third time", false) }
        check("marks: as last seen, no marks", editor(calm).baseline == nil)
        let fourth = third.replacingOccurrences(of: "Monday", with: "Friday").replacingOccurrences(of: "Tuesday", with: "Friday")
        try? Data(fourth.utf8).write(to: url)
        spin(3) { calm.content.string == fourth && editor(calm).changeCount > 0 }
        check("marks: rewritten while open with no marks, the reload is marked since what was shown",
              editor(calm).baseline == third && editor(calm).changeCount == 1, "\(editor(calm).changeCount)")
        calm.close()

        // Quitting counts as seen, as closing does.
        guard let last = open(url) else { return check("marks: opens a fourth time", false) }
        try? Data("Written just before quitting.\n".utf8).write(to: url)
        NSDocumentController.shared.addDocument(last)
        (NSApp.delegate as? AppDelegate ?? AppDelegate()).applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        check("marks: quitting counts as seen, the text on disk then", entry(url)?.seen == "Written just before quitting.\n")
        last.close()
    }

    // MARK: Plain --changes

    /// Runs `Plain --changes`, as an agent does: another process, with the store of these checks.
    private static func changes(_ url: URL) -> (status: Int32, out: String) {
        SeenStore.flush()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--changes", url.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["PLAIN_STORE": SeenStore.folder.path]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func changesCommand() {
        let unknown = write("cli/never.md", "never shown\n")
        let none = changes(unknown)
        check("--changes: a file Plain never showed has no record", none.status == 1 && none.out.contains("no record"), none.out)

        let agent = "# Notes\n\nOne.\nTwo.\nThree.\n"
        let url = write("cli/notes.md", agent)
        guard let document = open(url) else { return check("--changes: opens", false) }
        let nothing = changes(url)
        check("--changes: opened, nothing saved yet: nothing", nothing.status == 0 && nothing.out.hasPrefix("Nothing"), nothing.out)

        // Type and check what is reported before and after the user's save.
        type("Zero.\n", in: document, at: (agent as NSString).range(of: "One").location)
        let unsavedYet = changes(url)
        check("--changes: unsaved edits are not in it", unsavedYet.out.hasPrefix("Nothing") && !unsavedYet.out.contains("Zero"), unsavedYet.out)
        check("--changes: a tab with unsaved edits is noted in the store", entry(url)?.unsaved == true,
              String(describing: entry(url)?.unsaved))
        check("--changes: setup, his save", save(document) && document.content.string.contains("Zero."))
        let stamp = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let bytes = try? Data(contentsOf: url)
        let after = changes(url)
        let expected = """
        --- \(SeenStore.path(of: url))\tlast version written by someone else
        +++ \(SeenStore.path(of: url))\tsaved in Plain
        @@ -1,5 +1,6 @@
         # Notes
         \("")
        +Zero.
         One.
         Two.
         Three.

        """
        check("--changes: after his save, what he changed, as a unified diff", after.status == 0 && after.out == expected,
              after.out.debugDescription)
        check("--changes: it never writes to the file",
              (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) == stamp
              && (try? Data(contentsOf: url)) == bytes)
        check("--changes: the store says no unsaved edits after the save", entry(url)?.unsaved == nil)

        // An agent's write, seen by the open tab.
        let rewritten = "# Notes\n\nZero.\nOne.\nTwo.\nThree.\nFour, from the agent.\n"
        try? Data(rewritten.utf8).write(to: url)
        spin(3) { document.content.string == rewritten }
        let afterAgent = changes(url)
        check("--changes: after an agent's write, nothing", afterAgent.status == 0 && afterAgent.out.hasPrefix("Nothing")
              && document.content.string == rewritten, afterAgent.out)

        // After another save and closing Plain, the diff still starts from the agent's version.
        type("Five.\n", in: document, at: (rewritten as NSString).length)
        _ = save(document)
        document.close()
        let closed = changes(url)
        check("--changes: with Plain closed, his changes since the agent's version",
              closed.status == 0 && closed.out.contains("+Five.\n") && !closed.out.contains("+Zero.")
              && closed.out.contains(" Four, from the agent.\n"), closed.out)

        // An agent writes while Plain is closed: Plain has saved nothing since.
        try? Data((rewritten + "Six.\n").utf8).write(to: url)
        let later = changes(url)
        check("--changes: an agent's write while Plain is closed: nothing", later.status == 0 && later.out.hasPrefix("Nothing"), later.out)

        // A file the user made in Plain, without a final line ending.
        let made = folder.appendingPathComponent("cli/made.md")
        let fresh = Document()
        fresh.content.load("Made in Plain")
        fresh.makeWindowControllers()
        var outcome: Error??
        fresh.save(to: made, ofType: DocumentController.markdownType, for: .saveAsOperation) { outcome = .some($0) }
        spin(3) { outcome != nil }
        let madeOut = changes(made)
        check("--changes: a file made in Plain is all his, and a last line with no line end says so",
              madeOut.out.contains("--- /dev/null") && madeOut.out.contains("+Made in Plain\n\\ No newline at end of file\n"), madeOut.out)
        fresh.close()

        // Rewritten with the very same text by someone else: that is their version now.
        let same = write("cli/same.md", "One.\n")
        guard let tab = open(same) else { return check("--changes: a file to rewrite opens", false) }
        type("Two.\n", in: tab, at: 5)
        _ = save(tab)
        check("--changes: setup, his save shows", changes(same).out.contains("+Two.\n"))
        try? Data("One.\nTwo.\n".utf8).write(to: same)
        spin(0.5)
        let sameOpen = changes(same)
        check("--changes: an agent writing the same text again, the tab open: nothing", sameOpen.out.hasPrefix("Nothing"), sameOpen.out)
        type("Three.\n", in: tab, at: 10)
        _ = save(tab)
        let since = changes(same)
        check("--changes: his next save shows only what he changed since that write",
              since.out.contains("+Three.\n") && !since.out.contains("+Two."), since.out)
        tab.close()
        try? Data("One.\nTwo.\nThree.\n".utf8).write(to: same)
        let sameClosed = changes(same)
        check("--changes: the same with Plain closed: nothing", sameClosed.out.hasPrefix("Nothing"), sameClosed.out)
        if let back = open(same) {
            type("Four.\n", in: back, at: 17)
            _ = save(back)
            let reopened = changes(same)
            check("--changes: opened again and saved, only what he changed since",
                  reopened.out.contains("+Four.\n") && !reopened.out.contains("+Three."), reopened.out)
            back.close()
        }

        // The same, while the tab holds edits not saved: the write is found at the next save.
        let busy = write("cli/busy.md", "One.\n")
        if let tab = open(busy) {
            type("Two.\n", in: tab, at: 5)
            _ = save(tab)
            type("Three.\n", in: tab, at: 10)
            try? Data("One.\nTwo.\n".utf8).write(to: busy)
            spin(0.5)
            _ = save(tab)
            let found = changes(busy)
            check("--changes: the same text written again while the tab had edits: his save shows only what he changed since",
                  found.out.contains("+Three.\n") && !found.out.contains("+Two."), found.out)
            tab.close()
        }

        // Saved As over a file someone else wrote: the diff is from that file.
        let existing = write("cli/existing.md", "Someone's text.\n")
        let mine = Document()
        mine.content.load("Someone's text.\nMine.\n")
        mine.makeWindowControllers()
        var done: Error??
        mine.save(to: existing, ofType: DocumentController.markdownType, for: .saveAsOperation) { done = .some($0) }
        spin(3) { done != nil }
        let over = changes(existing)
        check("--changes: saved as over someone's file, the diff is from that file",
              over.out.contains("+Mine.\n") && over.out.contains(" Someone's text.\n") && !over.out.contains("/dev/null"), over.out)
        mine.close()
    }

    // MARK: Two Plains on one file

    /// `Plain --check-seen beside <file>`: another Plain, for `twoPlains`, with the file in a tab. It tells the
    /// size of each version it has read and noted, and how many changes it marks, and ends when its input does.
    private static func beside(_ file: String) -> Int32 {
        Document.settleTime = 0.02
        guard let document = open(URL(fileURLWithPath: file)) else { return 1 }
        DispatchQueue.global().async {
            while readLine() != nil {}
            exit(0)
        }
        var told: String?
        while true {
            if document.content.string != told {
                told = document.content.string
                SeenStore.flush()
                print("read \(document.content.string.utf8.count), marked \(editor(document).changeCount)")
                fflush(stdout)
            }
            spin(0.02)
        }
    }

    /// Each save is noted late here, long after the other Plain saw the file change: the order that lost his edits.
    private static func twoPlains() {
        let first = "- one\n- two\n- three\n"
        let url = write("two/list.md", first)
        guard let document = open(url) else { return check("two Plains: opens", false) }
        let other = Process(), input = Pipe(), output = Pipe()
        other.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        other.arguments = ["--check-seen", "beside", url.path]
        other.environment = ProcessInfo.processInfo.environment.merging(["PLAIN_STORE": SeenStore.folder.path]) { $1 }
        other.standardInput = input
        other.standardOutput = output
        var told = ""
        output.fileHandleForReading.readabilityHandler = { handle in
            let new = String(decoding: handle.availableData, as: UTF8.self)
            DispatchQueue.main.async { told += new }
        }
        do { try other.run() } catch { return check("two Plains: the other one starts", false, "\(error)") }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
            other.waitUntilExit()
            document.close()
        }
        func otherRead(_ text: String, marked: Int) -> Bool {
            let line = "read \(text.utf8.count), marked \(marked)\n"
            spin(10) { told.hasSuffix(line) }
            return told.hasSuffix(line)
        }
        func saveNotedLate(_ words: String) -> Bool {
            type(words, in: document, at: (document.content.string as NSString).length)
            FileCodec.whileRemoving = { SeenStore.queue.async { usleep(500_000) } }
            defer { FileCodec.whileRemoving = nil }
            return save(document)
        }
        check("two Plains: setup, the other one has the file open", otherRead(first, marked: 0), told)
        for round in 1...3 {
            let saved = saveNotedLate("Mine \(round).\n") && otherRead(document.content.string, marked: 0)
            let mine = changes(url)
            check("two Plains: save \(round), read by the other one before it is noted, is his, and not marked there", saved
                  && (1...round).allSatisfy { mine.out.contains("+Mine \($0).\n") } && mine.out.contains(" - three\n"), told + mine.out)
        }
        // An agent writes right after a save, before that save is noted.
        let agent = "- one\n- two, by the agent\n- three\nMine 1.\n"
        let saved = saveNotedLate("Mine 4.\n")
        try? Data(agent.utf8).write(to: url)
        spin(5) { document.content.string == agent }
        let read = document.content.string == agent && otherRead(agent, marked: 2)
        let theirs = changes(url)
        check("two Plains: an agent's write right after a save is not his", saved && read && theirs.out.hasPrefix("Nothing"), told + theirs.out)
        let again = saveNotedLate("Mine 5.\n")
        spin(5) { told.contains("read \(document.content.string.utf8.count),") }
        let since = changes(url)
        check("two Plains: his next save shows only what he changed since that write", again && since.out.contains("+Mine 5.\n")
              && since.out.contains(" - two, by the agent\n") && since.out.components(separatedBy: "\n+").count == 3, told + since.out)
    }

    // MARK: Renaming

    /// File > Rename… and the double-click on a tab's title end here: `Document.renameFile`.
    private static func renames() {
        // The name typed, and where the file goes.
        let md = folder.appendingPathComponent("rename/plan.md")
        func named(_ url: URL, _ typed: String) -> String? { (try? Document.renamed(url, to: typed))?.lastPathComponent }
        check("rename: a name with no extension keeps the file's one", named(md, "roadmap") == "roadmap.md")
        check("rename: another known extension is taken as typed", named(md, "roadmap.yml") == "roadmap.yml"
              && named(md, "roadmap.markdown") == "roadmap.markdown")
        check("rename: a dot that is no known extension stays in the name", named(md, "v1.2") == "v1.2.md")
        check("rename: a file with no extension gets none", named(folder.appendingPathComponent("COMMIT_EDITMSG"), "MSG") == "MSG")
        check("rename: the file's own unknown extension is kept as typed", named(folder.appendingPathComponent("a.json"), "b.json") == "b.json")
        check("rename: spaces around the name go", named(md, "  road map  ") == "road map.md")
        check("rename: an empty name, a slash, a colon are refused",
              named(md, " ") == nil && named(md, "a/b") == nil && named(md, "a:b") == nil)

        // Saved, then with unsaved edits: the bytes stay, the text stays unsaved, the store follows.
        let original = "# Plan\n\nOne.\n"
        let url = write("rename/plan.md", original)
        guard let document = open(url) else { return check("rename: opens", false) }
        type("Seen. ", in: document, at: 8)
        check("rename: setup, a save", save(document))
        document.markAsSeen(nil)
        let saved = try? Data(contentsOf: url)
        type("Unsaved. ", in: document, at: 8)
        let stamp = FileStamp.of(url)
        let new: URL?
        do { new = try document.renameFile(to: "roadmap") } catch { new = nil }
        let renamed = folder.appendingPathComponent("rename/roadmap.md")
        check("rename: the file is at the new name, nothing at the old one", new?.path == renamed.path
              && FileManager.default.fileExists(atPath: renamed.path) && !FileManager.default.fileExists(atPath: url.path))
        check("rename: the file's bytes do not change", (try? Data(contentsOf: renamed)) == saved && saved != nil)
        check("rename: the file itself is the same, by its stamp", FileStamp.of(renamed) == stamp && stamp != nil)
        check("rename: the tab is at the new place, with its text, still unsaved",
              document.fileURL.map { FileCodec.resolve($0).path } == renamed.path
                && document.content.string == "# Plan\n\nUnsaved. Seen. One.\n" && document.isDocumentEdited)
        check("rename: what Plain remembers goes to the new name", entry(url) == nil
              && entry(renamed)?.seen == "# Plan\n\nSeen. One.\n" && entry(renamed)?.unsaved == true,
              String(describing: entry(renamed)))
        check("rename: a Markdown name stays Markdown", document.fileType == DocumentController.markdownType && !document.content.isYAML)
        check("rename: setup, ⌘S after", save(document))
        check("rename: ⌘S after writes at the new name only", (try? String(contentsOf: renamed, encoding: .utf8)) == "# Plan\n\nUnsaved. Seen. One.\n"
              && !FileManager.default.fileExists(atPath: url.path))
        let answer = changes(renamed)
        check("rename: Plain --changes on the new name still answers", answer.status == 0 && answer.out.contains("+++ \(renamed.path)")
              && answer.out.contains("Unsaved."), answer.out)

        // An existing name: refused, and nothing changes.
        let other = write("rename/taken.md", "someone else's\n")
        type("More. ", in: document, at: 8)
        var refused: Error?
        do { try document.renameFile(to: "taken") } catch { refused = error }
        check("rename: a name that exists is refused with a plain message",
              (refused as? Document.RenameError) == .taken("taken.md")
                && refused?.localizedDescription == "“taken.md” already exists in this folder. Choose another name.",
              String(describing: refused))
        check("rename: refused, nothing changes", (try? String(contentsOf: other, encoding: .utf8)) == "someone else's\n"
              && (try? String(contentsOf: renamed, encoding: .utf8)) == "# Plan\n\nUnsaved. Seen. One.\n"
              && document.fileURL.map { FileCodec.resolve($0).path } == renamed.path && document.isDocumentEdited)
        // The same name: nothing to do.
        check("rename: the same name changes nothing", (try? document.renameFile(to: "roadmap.md")) == .some(nil))

        // Only the case: the same file on a disk that ignores case, renamed all the same.
        let cased = folder.appendingPathComponent("rename/Roadmap.md")
        let caseDone = (try? document.renameFile(to: "Roadmap")) != nil
        let listed = (try? FileManager.default.contentsOfDirectory(atPath: renamed.deletingLastPathComponent().path)) ?? []
        check("rename: only the case of the name changes", caseDone && listed.contains("Roadmap.md") && !listed.contains("roadmap.md")
              && document.fileURL?.lastPathComponent == "Roadmap.md", listed.joined(separator: ", "))

        // Another kind: `.md` to `.yml` shows it as typed.
        let yml = folder.appendingPathComponent("rename/roadmap.yml")
        let kindDone = (try? document.renameFile(to: "roadmap.yml")) != nil
        check("rename: to .yml, the tab shows the file as typed", kindDone && document.fileType == DocumentController.yamlType
              && document.content.isYAML && document.isDocumentEdited && FileManager.default.fileExists(atPath: yml.path)
              && !FileManager.default.fileExists(atPath: cased.path))
        check("rename: setup, ⌘S as YAML", save(document))
        check("rename: ⌘S as YAML keeps the name", FileManager.default.fileExists(atPath: yml.path)
              && !FileManager.default.fileExists(atPath: yml.path + ".md")
              && (try? String(contentsOf: yml, encoding: .utf8))?.contains("More.") == true)
        document.close()
    }
}
