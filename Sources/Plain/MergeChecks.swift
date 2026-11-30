import AppKit
import PlainKit

/// `Plain --check-merge`: a write on disk merged into unsaved edits, with no window on screen, in a
/// temp folder with a store of its own. The merge itself, against `git merge-file` (the diff3 of
/// macOS drops lines in one of these cases), then in a tab: the text, the caret, the undo step, the
/// marks, the save and `Plain --changes`.
enum MergeChecks {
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
        folder = FileCodec.resolve(FileManager.default.temporaryDirectory.appendingPathComponent("plain-merge-\(UUID().uuidString.prefix(8))"))
        SeenStore.folder = folder.appendingPathComponent("store")
        Document.settleTime = 0.02
        algorithm()
        inATab()
        sameLine()
        twoWrites()
        wordDiff()
        conflict()
        wideTableConflict()
        conflictAgain()
        conflictAfterUndo()
        topOfWindow()
        typedMeanwhile()
        speed()
        try? FileManager.default.removeItem(at: folder)
        print("MERGE: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    // MARK: Helpers

    private static func write(_ name: String, _ text: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    private static func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    /// The two ways a program writes a file.
    private static func rewrite(_ url: URL, _ text: String, byRename: Bool) {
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

    private static func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    private static func open(_ url: URL) -> Document? {
        guard let document = try? Document(contentsOf: url, ofType: DocumentController.type(of: url)) else { return nil }
        document.makeWindowControllers()
        SeenStore.flush()
        spin(0.05)
        return document
    }

    private static func editor(_ document: Document) -> PlainEditorView { document.editorController!.editor }

    private static func type(_ text: String, in document: Document, at location: Int) {
        let view = editor(document).textView
        view.setSelectedRange(NSRange(location: location, length: 0))
        view.insertText(text, replacementRange: view.selectedRange())
        spin(0.05)
    }

    private static func save(_ document: Document) -> Bool {
        guard let url = document.fileURL else { return false }
        var outcome: Error??
        document.save(to: url, ofType: document.fileType ?? DocumentController.markdownType, for: .saveOperation) { outcome = .some($0) }
        spin(3) { outcome != nil }
        return outcome.map { $0 == nil } ?? false
    }

    /// The text of each change's green tint.
    private static func tinted(_ document: Document) -> [String] {
        let text = document.content.string as NSString
        return editor(document).changeMarks.blocks.flatMap(\.added).map { text.substring(with: $0) }
    }

    /// `git merge-file -p mine base theirs`: the merged text, or nil on a conflict.
    private static func gitMerge(base: String, mine: String, theirs: String) -> String?? {
        let dir = folder.appendingPathComponent("git-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = [("mine", mine), ("base", base), ("theirs", theirs)].map { name, text -> String in
            let url = dir.appendingPathComponent(name)
            try? Data(text.utf8).write(to: url)
            return url.path
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["merge-file", "-p"] + files
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .none }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        switch process.terminationStatus {
        case 0: return .some(String(decoding: out, as: UTF8.self))
        case 1...127: return .some(nil)
        default: return .none
        }
    }

    /// The same, word by word: each of the change marks' words on a line of its own.
    private static func gitWordMerge(base: String, mine: String, theirs: String) -> String?? {
        func split(_ text: String) -> String {
            let units = Array(text.utf16)
            return ChangeDiff.tokens(units[...]).map { range in
                String(decoding: units[range], as: UTF16.self)
                    .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
                    .replacingOccurrences(of: "\r", with: "\\r") + "\n"
            }.joined()
        }
        guard let merged = gitMerge(base: split(base), mine: split(mine), theirs: split(theirs)) else { return .none }
        guard let merged else { return .some(nil) }
        var result = "", escaped = false
        for character in merged {
            if escaped {
                result.append(character == "n" ? "\n" : character == "r" ? "\r" : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character != "\n" {
                result.append(character)
            }
        }
        return .some(result)
    }

    // MARK: The merge

    private static func algorithm() {
        let base = "# Plan\n\nOne.\nTwo.\nThree.\nFour.\nFive.\nSix.\nSeven.\n"
        func lines(_ edit: (inout [String]) -> Void) -> String {
            var all = base.components(separatedBy: "\n").dropLast().map { $0 }
            edit(&all)
            return all.map { $0 + "\n" }.joined()
        }
        let cases: [(name: String, base: String, mine: String, theirs: String, merges: Bool)] = [
            ("different lines", base, lines { $0[2] = "One, mine." }, lines { $0[7] = "Six, theirs." }, true),
            ("the same line", base, lines { $0[3] = "Two, mine." }, lines { $0[3] = "Two, theirs." }, false),
            ("adjoining lines", base, lines { $0[3] = "Two, mine." }, lines { $0[4] = "Three, theirs." }, true),
            ("one line apart", base, lines { $0[3] = "Two, mine." }, lines { $0[5] = "Four, theirs." }, true),
            ("his insert at the end, theirs at the start", base, base + "Eight, mine.\n", "Intro, theirs.\n" + base, true),
            ("theirs deletes a block he did not touch", base, lines { $0[2] = "One, mine." }, lines { $0.removeSubrange(5...7) }, true),
            ("identical edits on both sides", base, lines { $0[4] = "Three, both." }, lines { $0[4] = "Three, both." }, true),
            ("identical edits, and one more of theirs", base, lines { $0[4] = "Three, both." },
             lines { $0[4] = "Three, both."; $0[8] = "Seven, theirs." }, true),
            ("empty base, both write", "", "Mine.\n", "Theirs.\n", false),
            ("empty base, only theirs", "", "", "Theirs.\n", true),
            ("CRLF file", "a\r\nb\r\nc\r\nd\r\ne\r\n", "A, mine.\r\nb\r\nc\r\nd\r\ne\r\n", "a\r\nb\r\nc\r\nd\r\nE, theirs.\r\n", true),
            ("no final newline, theirs edits the last line", "a\nb\nc\nd", "A, mine.\nb\nc\nd", "a\nb\nc\nD, theirs.", true),
            ("no final newline, theirs adds a line after it", "a\nb\nc\nd", "A, mine.\nb\nc\nd", "a\nb\nc\nd\ne, theirs.\n", true),
            ("no final newline, he adds one, theirs edits the first line", "a\nb\nc\nd", "a\nb\nc\nd\n", "A, theirs.\nb\nc\nd", true),
            ("theirs inserts where he deleted", base, lines { $0.remove(at: 4) }, lines { $0.insert("New, theirs.", at: 5) }, false),
            ("notes are text like any other", base, lines { $0[2] = "One. <!-- note: shorter -->" },
             lines { $0[8] = "Seven. <!-- note: done -->" }, true),
            // Merging inside a line.
            ("same line, different words", "Ship the plan on Monday.\n", "Ship the new plan on Monday.\n", "Ship the plan on Tuesday.\n", true),
            ("same line, different words, theirs before his", "Ship the plan on Monday.\n", "Ship the plan on Friday.\n",
             "Ship our plan on Monday.\n", true),
            ("same word", "Ship the plan on Monday.\n", "Ship the plan on Friday.\n", "Ship the plan on Tuesday.\n", false),
            ("words that touch: his word, their comma right after it", "Ship the plan on Monday.\n", "Ship the draft on Monday.\n",
             "Ship the plan, on Monday.\n", false),
            ("words that touch: his word, theirs right after, nothing between", "Ship the plan on Monday.\n",
             "Ship the plan on Monday!\n", "Ship the plan on Monday\n", false),
            ("both insert at the same place", "Ship the plan.\n", "Ship the new plan.\n", "Ship the old plan.\n", false),
            ("his word, their new line just below", base, lines { $0[3] = "Two, his." }, lines { $0.insert("New, theirs.", at: 4) }, true),
            ("his word, their new line just above", base, lines { $0[3] = "Two, his." }, lines { $0.insert("New, theirs.", at: 3) }, true),
            ("theirs deletes the line next to his edited one", base, lines { $0[3] = "Two, his." }, lines { $0.remove(at: 4) }, true),
            ("theirs deletes the line he edited", base, lines { $0[3] = "Two, his." }, lines { $0.remove(at: 3) }, false),
            ("he deletes the line next to one theirs edited", base, lines { $0.remove(at: 4) }, lines { $0[3] = "Two, theirs." }, true),
            ("a table row, he edits one cell, theirs another", "| Task | Owner | Due |\n| --- | --- | --- |\n| Ship | Ana | Monday |\n",
             "| Task | Owner | Due |\n| --- | --- | --- |\n| Ship | Clément | Monday |\n",
             "| Task | Owner | Due |\n| --- | --- | --- |\n| Ship | Ana | Friday |\n", true),
            ("a table row, both edit the same cell", "| Ship | Ana | Monday |\n", "| Ship | Ana | Friday |\n", "| Ship | Ana | Tuesday |\n", false),
            ("a list item", "- Buy milk\n- Call the bank\n", "- Buy oat milk\n- Call the bank\n", "- Buy milk today\n- Call the bank\n", true),
            ("CRLF, same line, different words", "a\r\nShip the plan on Monday.\r\nc\r\n", "a\r\nShip the new plan on Monday.\r\nc\r\n",
             "a\r\nShip the plan on Tuesday.\r\nc\r\n", true),
            ("CRLF, he edits a line, theirs the next", "a\r\nShip on Monday.\r\nAsk the team.\r\n", "a\r\nShip on Friday, early.\r\nAsk the team.\r\n",
             "a\r\nShip on Monday.\r\nAsk Tom, then Ana.\r\n", true),
            ("no final newline, same line, different words", "a\nShip the plan on Monday.", "a\nShip the new plan on Monday.",
             "a\nShip the plan on Tuesday.", true),
            ("no final newline, theirs adds one, he edits the last line", "a\nb", "a\nB, his.", "a\nb\n", false),
            ("a note in the line, he edits the text, theirs the note", "Ship it. <!-- note: check the date -->\n",
             "Ship it today. <!-- note: check the date -->\n", "Ship it. <!-- note: check the new date -->\n", true),
            ("a note in the line, theirs adds one after his word", "Ship it on Monday.\n", "Ship it on Friday.\n",
             "Ship it on Monday. <!-- note: sure? -->\n", true),
            ("both put in the same word, theirs also another", "It is a good plan for Monday.\n", "It is a very good plan for Monday.\n",
             "It is a very good plan for Tuesday.\n", true),
        ]
        for item in cases {
            let ours = LineMerge.merge(base: item.base, mine: item.mine, theirs: item.theirs)
            let git = gitMerge(base: item.base, mine: item.mine, theirs: item.theirs)
            check("merge: \(item.name): \(item.merges ? "merged" : "not merged")", (ours != nil) == item.merges,
                  String(describing: ours))
            if let git, git != nil {
                check("merge: \(item.name): as git merge-file gives", git == ours, "ours \(String(describing: ours)) git \(String(describing: git))")
            }
            let words = gitWordMerge(base: item.base, mine: item.mine, theirs: item.theirs)
            check("merge: \(item.name): as git merge-file gives word by word", words != nil && words! == ours,
                  "ours \(String(describing: ours)) git \(String(describing: words))")
        }
        check("merge: the same word put in by both is there once",
              LineMerge.merge(base: "It is a good plan for Monday.\n", mine: "It is a very good plan for Monday.\n",
                              theirs: "It is a very good plan for Tuesday.\n") == "It is a very good plan for Tuesday.\n")
        // The word diff puts the user's "very" after the space and the agent's before it, where "a"
        // is also changed. Merging both would duplicate "very".
        let twice = LineMerge.merge(base: "a good plan\n", mine: "a very good plan\n", theirs: "A very good plan\n")
        check("merge: the same word put in by both, read at two places, is not merged rather than there twice", twice == nil,
              String(describing: twice))
        // Both add a column, the agent also renames a task. Read at other places, the
        // new column's "|" would be there twice on some rows.
        let table = "| Task | Owner |\n| --- | --- |\n| Build | Ben |\n| Test | Tom |\n| Ship | Ana |\n"
        let column = "| Task | Status | Owner |\n| --- | --- | --- |\n| Build | | Ben |\n| Test | | Tom |\n| Ship | | Ana |\n"
        let columnMerged = LineMerge.merge(base: table, mine: column, theirs: column.replacingOccurrences(of: "Test", with: "Check"))
        check("merge: a column both add, a cell the agent changes: merged right, or not at all, never a cell twice",
              columnMerged == nil || columnMerged == column.replacingOccurrences(of: "Test", with: "Check"), String(describing: columnMerged))
        // A known limit: two short lines both rewritten with the same signs, only a line end
        // between, look like one change read at two places. git merges them.
        check("merge: two one-word lines both rewritten with a comma: not merged",
              LineMerge.merge(base: "a\nb\nc\n", mine: "a\nB, his.\nc\n", theirs: "a\nb\nC, theirs.\n") == nil)
        // The same with a filled column; the diff reads part of the shared column as a replacement.
        let dueTable = "| Task | Owner | Due |\n| --- | --- | --- |\n| Build | Ana | Monday |\n| Test | Tom | Monday |\n"
        let statusTable = "| Task | Status | Owner | Due |\n| --- | --- | --- | --- |\n| Build | Pending | Ana | Monday |\n| Test | Pending | Tom | Monday |\n"
        let statusMerged = LineMerge.merge(base: dueTable, mine: statusTable, theirs: statusTable.replacingOccurrences(of: "Build", with: "Compile"))
        check("merge: a filled column both add, a cell the agent changes: merged right, or not at all, never a cell twice",
              statusMerged == nil || statusMerged == statusTable.replacingOccurrences(of: "Build", with: "Compile"), String(describing: statusMerged))
        // A note on the line is left out of the marks, so the line is marked whole all the same.
        let note = " <!-- note: check the delivery date with everyone before publishing this plan -->"
        let noted = LineMerge.merge(base: "Ship the plan on Monday morning with the team.\(note)\n", mine: "Ship the plan on Friday morning with the team.\(note)\n",
                                    theirs: "Send our draft by Monday afternoon to your group.\(note)\n")
        check("merge: the same with a note on the line, which the marks leave out: not merged", noted == nil, String(describing: noted))
        // The marks cover the whole sentence the agent rewrote, so merging would mark the user's
        // changed word as the agent's too.
        let rewritten = LineMerge.merge(base: "Ship the plan on Monday morning with the team.\n", mine: "Ship the plan on Friday morning with the team.\n",
                                        theirs: "Send our draft by Monday afternoon to your group.\n")
        check("merge: a sentence the agent mostly rewrote, a word of his in it: not merged, as its marks would take his word in",
              rewritten == nil, String(describing: rewritten))

        // Random edits of lines that are each different, so that the diff has one answer.
        var generator = SplitMix(seed: 7)
        var trials = 300, byLines = 0, byWords = 0, refused = 0, kept = 0, differs = 0
        for trial in 0..<trials {
            let base = (0..<14).map { "line \($0)\n" }
            func edited(_ side: String) -> String {
                var lines = base
                for edit in 0..<Int(generator.next() % 3) + 1 {
                    let at = Int(generator.next() % UInt64(lines.count + 1))
                    switch generator.next() % 3 {
                    case 0 where at < lines.count: lines[at] = "\(side) \(trial).\(edit)\n"
                    case 1 where at < lines.count: lines.remove(at: at)
                    default: lines.insert("\(side) new \(trial).\(edit)\n", at: at)
                    }
                }
                return lines.joined()
            }
            let mine = edited("mine"), theirs = edited("theirs")
            let ours = LineMerge.merge(base: base.joined(), mine: mine, theirs: theirs)
            let git = gitMerge(base: base.joined(), mine: mine, theirs: theirs) ?? nil
            let words = gitWordMerge(base: base.joined(), mine: mine, theirs: theirs) ?? nil
            if let git {
                byLines += 1
                if ours != git { refused += 1; print("      line merge differs: mine \(mine.debugDescription) theirs \(theirs.debugDescription) ours \(String(describing: ours))") }
            } else if let ours {
                byWords += 1
                if let words, words != ours { differs += 1; print("      word merge differs: mine \(mine.debugDescription) theirs \(theirs.debugDescription) ours \(ours.debugDescription) git \(words.debugDescription)") }
            }
            if let ours, once(ours, base: base, mine: LineMerge.lines(mine).map { String(decoding: $0, as: UTF16.self) },
                             theirs: LineMerge.lines(theirs).map { String(decoding: $0, as: UTF16.self) }, split: { LineMerge.lines($0).map { String(decoding: $0, as: UTF16.self) } }) {
                kept += 1
            } else if let ours { print("      lost or twice: mine \(mine.debugDescription) theirs \(theirs.debugDescription) ours \(ours.debugDescription)") }
        }
        check("merge: \(trials) random pairs of line edits: what git merge-file merges by lines, merged the same (\(byLines))", refused == 0,
              "\(refused) differ")
        check("merge: of the others, \(byWords) merged word by word, as git merge-file does word by word when it merges", differs == 0,
              "\(differs) differ")
        check("merge: no line of either side is lost or there twice", kept == byLines + byWords, "\(kept) of \(byLines + byWords)")
        randomWords()
    }

    /// Each unit (line or word) in a merge of versions where every unit is different: one of the
    /// base that both kept, or a new one of either side, once; nothing else.
    private static func once(_ merged: String, base: [String], mine: [String], theirs: [String], split: (String) -> [String]) -> Bool {
        let kept = Set(base), mineSet = Set(mine), theirSet = Set(theirs)
        let expected = base.filter { mineSet.contains($0) && theirSet.contains($0) }
            + mine.filter { !kept.contains($0) } + theirs.filter { !kept.contains($0) }
        return split(merged).sorted() == expected.sorted()
    }

    /// Random edits of words, on lines next to each other, every word different: no word of
    /// either side lost or there twice, and the same text as git merge-file gives word by word
    /// whenever both merge.
    private static func randomWords() {
        var generator = SplitMix(seed: 11)
        var merged = 0, kept = 0, both = 0, agreed = 0, trials = 300
        func words(_ text: String) -> [String] { text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init) }
        for trial in 0..<trials {
            let base = (0..<4).map { line in (0..<6).map { "w\(line * 6 + $0)" } }
            func edited(_ side: String) -> String {
                var lines = base
                for edit in 0..<Int(generator.next() % 3) + 1 {
                    let line = Int(generator.next() % UInt64(lines.count))
                    let at = Int(generator.next() % UInt64(lines[line].count + 1))
                    let new = "\(side)\(trial)x\(edit)"
                    switch generator.next() % 3 {
                    case 0 where at < lines[line].count: lines[line][at] = new
                    case 1 where at < lines[line].count && lines[line].count > 1: lines[line].remove(at: at)
                    default: lines[line].insert(new, at: at)
                    }
                }
                return lines.map { $0.joined(separator: " ") + "\n" }.joined()
            }
            let mine = edited("m"), theirs = edited("t")
            let text = base.map { $0.joined(separator: " ") + "\n" }.joined()
            guard let ours = LineMerge.merge(base: text, mine: mine, theirs: theirs) else { continue }
            merged += 1
            if once(ours, base: base.joined().map { $0 }, mine: words(mine), theirs: words(theirs), split: words) { kept += 1 } else {
                print("      lost or twice: mine \(mine.debugDescription) theirs \(theirs.debugDescription) ours \(ours.debugDescription)")
            }
            if let git = gitWordMerge(base: text, mine: mine, theirs: theirs) ?? nil {
                both += 1
                if git == ours { agreed += 1 } else {
                    print("      differs: mine \(mine.debugDescription) theirs \(theirs.debugDescription) ours \(ours.debugDescription) git \(git.debugDescription)")
                }
            }
        }
        check("merge: \(trials) random pairs of word edits, \(merged) merged: no word of either side lost or there twice", kept == merged,
              "\(kept) of \(merged)")
        check("merge: the \(both) that git merge-file merges too, word by word, give the same text", agreed == both, "\(agreed) of \(both)")
    }

    /// The same numbers on every run.
    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: In a tab

    private static let plan = "# Plan\n\nOne.\nTwo.\nThree.\nFour.\nFive.\n"

    private static func inATab() {
        for byRename in [false, true] {
            let way = byRename ? "by a new file renamed over it" : "in place"
            let url = write("tab/plan-\(byRename ? "rename" : "inplace").md", plan)
            guard let document = open(url) else { return check("tab \(way): opens", false) }
            let view = editor(document).textView
            type("Mine. ", in: document, at: (plan as NSString).range(of: "Three.").location)
            let mine = document.content.snapshot()
            let caret = view.selectedRange().location
            let theirs = plan.replacingOccurrences(of: "# Plan\n", with: "# Plan\n\nIntro from the agent.\n")
                .replacingOccurrences(of: "Five.", with: "Five, from the agent.")
            rewrite(url, theirs, byRename: byRename)
            let expected = LineMerge.merge(base: plan, mine: mine, theirs: theirs)
            spin(3) { document.content.string == expected && editor(document).changeMarks.isCurrent }
            check("tab \(way): the agent's write is merged into his unsaved edits",
                  expected == "# Plan\n\nIntro from the agent.\n\nOne.\nTwo.\nMine. Three.\nFour.\nFive, from the agent.\n"
                    && document.content.string == expected && document.isDocumentEdited,
                  document.content.string.debugDescription)
            check("tab \(way): the caret stays after what he typed",
                  view.selectedRange() == NSRange(location: caret + ("\nIntro from the agent.\n" as NSString).length, length: 0),
                  "\(view.selectedRange()) was \(caret)")
            check("tab \(way): the file on disk is not written", text(url) == theirs)
            check("tab \(way): the disk's version is the one the next save replaces, so it asks nothing",
                  document.diskVersion == (try? Data(contentsOf: url)) && !document.notMerged)
            check("tab \(way): one undo step, Changes from Disk", document.undoManager?.undoActionName == "Changes from Disk",
                  document.undoManager?.undoActionName ?? "none")
            let marks = tinted(document)
            check("tab \(way): the agent's part is marked, his is not",
                  editor(document).changeCount == 2 && marks.contains { $0.contains("Intro") } && marks.contains { $0.contains("agent") }
                    && !marks.contains { $0.contains("Mine") } && document.editorController?.titleView.summary == "2 changes",
                  "\(editor(document).changeCount) \(marks) \(document.editorController?.titleView.summary ?? "")")

            document.undoManager?.undo()
            spin(1) { editor(document).changeMarks.isCurrent }
            check("tab \(way): ⌘Z takes the agent's part out, his stays", document.content.string == mine
                  && editor(document).changeCount == 0 && document.isDocumentEdited, document.content.string.debugDescription)
            check("tab \(way): and the caret stays after what he typed", view.selectedRange() == NSRange(location: caret, length: 0),
                  "\(view.selectedRange())")
            document.undoManager?.redo()
            spin(1) { editor(document).changeMarks.isCurrent }
            check("tab \(way): redo puts it back, marked", document.content.string == expected && editor(document).changeCount == 2
                  && !tinted(document).contains { $0.contains("Mine") })

            check("tab \(way): his save writes without asking", save(document) && !document.isDocumentEdited)
            check("tab \(way): the bytes saved are exactly the tab's text",
                  (try? Data(contentsOf: url)) == FileCodec.encode(text: document.content.string, hasBOM: false))
            let changes = changesCommand(url)
            let changed = changes.components(separatedBy: "\n").filter { ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
            check("tab \(way): Plain --changes then shows only his edit", changed == ["-Three.", "+Mine. Three."], changes.debugDescription)
            document.close()
        }

        // Undo returns to the text before typing, which still differs from disk, so the tab stays edited.
        let url = write("tab/undone.md", plan)
        if let document = open(url) {
            type("X", in: document, at: 0)
            rewrite(url, plan + "Six.\n", byRename: true)
            spin(3) { document.content.string.hasSuffix("Six.\n") }
            document.undoManager?.undo()
            document.undoManager?.undo()
            check("tab: the merge and his key undone, the tab still has edits, as its text is not the file's",
                  document.content.string == plan && document.isDocumentEdited, "\(document.content.string.debugDescription) \(document.isDocumentEdited)")
            document.close()
        } else { check("tab: opens", false) }

        // Keep the marks since last seen and add marks from the merge. Leave the user's typing unmarked.
        let seenURL = write("tab/seen.md", plan)
        if let first = open(seenURL) { first.close() }
        let agentBefore = plan.replacingOccurrences(of: "One.", with: "One, changed while closed.")
        try? Data(agentBefore.utf8).write(to: seenURL)
        if let document = open(seenURL) {
            spin(3) { editor(document).changeCount == 1 }
            type("Mine. ", in: document, at: (agentBefore as NSString).range(of: "Four.").location)
            rewrite(seenURL, agentBefore + "Six, from the agent.\n", byRename: false)
            spin(3) { document.content.string.hasSuffix("Six, from the agent.\n") && editor(document).changeMarks.isCurrent }
            let marks = tinted(document)
            check("tab: earlier marks stay, the merge is marked, his typing is not",
                  editor(document).changeCount == 2 && marks.contains { $0.contains("closed") } && marks.contains { $0.contains("Six") }
                    && !marks.contains { $0.contains("Mine") }, "\(marks)")
            document.close()
        } else { check("tab: opens a file changed since seen", false) }

        // YAML alike.
        let yaml = "name: plain\nversion: 1\nowner: me\nstate: draft\n"
        let yamlURL = write("tab/config.yaml", yaml)
        if let document = open(yamlURL) {
            type("# mine\n", in: document, at: 0)
            rewrite(yamlURL, yaml.replacingOccurrences(of: "draft", with: "done"), byRename: true)
            spin(3) { document.content.string.contains("done") && editor(document).changeMarks.isCurrent && editor(document).changeCount == 1 }
            check("tab: a YAML file merges alike", document.content.string == "# mine\nname: plain\nversion: 1\nowner: me\nstate: done\n"
                  && editor(document).changeCount == 1, document.content.string.debugDescription)
            document.close()
        } else { check("tab: opens a YAML file", false) }
    }

    /// The source line drawn at the top of the window, read from the layout.
    private static func lineAtTop(_ document: Document) -> String {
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

    /// Lines the agent adds above the window that styling makes shorter (a long link, a long
    /// note): the same line stays at the top, in a small file and in one styled off the main thread.
    private static func topOfWindow() {
        let url = "(https://example.com/" + String(repeating: "a-long-path/", count: 40) + ")"
        for (index, variant) in [(false, 5, true), (false, 55, true), (false, 55, false), (true, 55, false), (true, 5, true)].enumerated() {
            let (large, at, sized) = variant
            let size = (large ? "a file over 100 KB" : "a small file") + ", lines added at \(at + 1)\(sized ? "" : ", default window")"
            let filler = large ? String(repeating: "A line of filler text to make the file large enough. ", count: 2) : ""
            var lines = (1...(large ? 1200 : 120)).map { "Line \($0) of the plan. \(filler)" }
            let first = lines.joined(separator: "\n") + "\n"
            let path = write("top/plan-\(index).md", first)
            guard let document = open(path), let controller = document.editorController else { return check("top: opens", false) }
            if sized { controller.window?.setContentSize(NSSize(width: 760, height: 600)) }
            controller.editor.layoutManager.ensureLayout(for: controller.editor.container)
            controller.restore(EditorWindowController.Place(topLine: 60, offset: 0, caretLine: 69, caretColumn: 0))
            type("Mine: ", in: document, at: editor(document).textView.selectedRange().location)
            spin(0.3)
            let before = lineAtTop(document)
            lines.insert(contentsOf: ["See [the agent's link]\(url).", "And a note. <!-- note: \(String(repeating: "a long note ", count: 30)) -->"], at: at)
            rewrite(path, lines.joined(separator: "\n") + "\n", byRename: true)
            spin(4) { document.content.string.contains("agent's link") && document.content.isStyled }
            spin(0.5)
            check("top, \(size): setup, the window is scrolled down", before.hasPrefix("Line 6"), before)
            check("top, \(size): lines styled shorter above the window, the same line stays at the top",
                  lineAtTop(document) == before, "\(lineAtTop(document)) was \(before)")
            document.close()
        }
    }

    /// The user and the agent edit words on the same line, without touching.
    private static func sameLine() {
        let first = "# Plan\n\nThree apples and four pears.\nFive.\n"
        let url = write("tab/same-line.md", first)
        guard let document = open(url) else { return check("same line: opens", false) }
        let view = editor(document).textView
        type("big ", in: document, at: (first as NSString).range(of: "apples").location)
        let mine = document.content.snapshot()
        let caret = view.selectedRange().location
        let theirs = first.replacingOccurrences(of: "Three", with: "Thirteen").replacingOccurrences(of: "pears", with: "plums")
        rewrite(url, theirs, byRename: true)
        let expected = "# Plan\n\nThirteen big apples and four plums.\nFive.\n"
        spin(3) { document.content.string == expected && editor(document).changeMarks.isCurrent }
        check("same line: his word and the agent's two are all in the line, still unsaved",
              document.content.string == expected && document.isDocumentEdited && !document.notMerged, document.content.string.debugDescription)
        check("same line: the caret stays after what he typed, moved by the agent's longer word before it",
              view.selectedRange() == NSRange(location: caret + 3, length: 0), "\(view.selectedRange()) was \(caret)")
        check("same line: one undo step, Changes from Disk", document.undoManager?.undoActionName == "Changes from Disk")
        let marks = tinted(document)
        check("same line: the agent's words are marked, his is not",
              editor(document).changeCount == 1 && marks.contains { $0.contains("Thirteen") } && marks.contains { $0.contains("plums") }
                && !marks.contains { $0.contains("big") }, "\(editor(document).changeCount) \(marks)")
        document.undoManager?.undo()
        spin(1) { editor(document).changeMarks.isCurrent }
        check("same line: ⌘Z takes the agent's words out, his stay, the caret too",
              document.content.string == mine && editor(document).changeCount == 0 && document.isDocumentEdited
                && view.selectedRange() == NSRange(location: caret, length: 0), document.content.string.debugDescription)
        document.undoManager?.redo()
        spin(1) { editor(document).changeMarks.isCurrent }
        check("same line: his save writes without asking", document.content.string == expected && save(document) && text(url) == expected)
        let changes = changesCommand(url)
        let changed = changes.components(separatedBy: "\n").filter { ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
        check("same line: Plain --changes then shows only his edit",
              changed == ["-Thirteen apples and four plums.", "+Thirteen big apples and four plums."], changes.debugDescription)
        document.close()
    }

    /// Two agent writes in a row, without a save or a change marked as seen. The baseline stays
    /// at the text before the first write. The second rewrites enough of the line to mark it whole,
    /// which would mark the user's word too, so the line is left as a conflict.
    private static func twoWrites() {
        let first = "# Plan\n\nShip the plan on Monday morning with the team.\n\nAsk.\n"
        let url = write("tab/two-writes.md", first)
        guard let document = open(url) else { return check("two writes: opens", false) }
        let monday = (first as NSString).range(of: "Monday")
        editor(document).textView.setSelectedRange(monday)
        editor(document).textView.insertText("Friday", replacementRange: monday)
        spin(0.05)
        let once = "# Plan\n\nSend our draft on Monday morning with the team.\n\nAsk.\n"
        rewrite(url, once, byRename: true)
        let merged = once.replacingOccurrences(of: "Monday", with: "Friday")
        spin(3) { document.content.string == merged && editor(document).changeMarks.isCurrent }
        check("two writes: the first merges, his word kept and not marked",
              document.content.string == merged && !tinted(document).contains { $0.contains("Friday") }, "\(document.content.string.debugDescription) \(tinted(document))")
        rewrite(url, "# Plan\n\nSend our draft by Monday afternoon to your group.\n\nAsk.\n", byRename: false)
        spin(3) { !document.conflicts.isEmpty }
        check("two writes: a write no agent's hook recorded is named as the disk's",
              document.conflicts.first.map { editor(document).conflictBoxes.captions(of: $0) }
                == ["You and the disk both changed this line", "Yours", "On disk", "Keep yours", "Take the version on disk"],
              "\(document.conflicts.first.map { editor(document).conflictBoxes.captions(of: $0) } ?? [])")
        check("two writes: the second, which would mark his word as the agent's, leaves his line, with the agent's in a box",
              document.conflicts.map(\.theirs) == ["Send our draft by Monday afternoon to your group.\n"]
                && document.content.string == merged && !tinted(document).contains { $0.contains("Friday") },
              "\(document.conflicts) \(document.content.string.debugDescription) \(tinted(document))")
        document.close()
    }

    /// In a window wider than the text column and in one narrower: the box starts where the user's line
    /// does, is as wide as the column, never the window, and has its room before the next line.
    private static func boxInColumn(_ document: Document) {
        guard let window = document.windowControllers.first?.window, let container = editor(document).textView.textContainer,
              let layout = editor(document).textView.layoutManager else { return check("conflict box: a window", false) }
        let view = editor(document).textView, frame = window.frame
        for width: CGFloat in [1400, 600] {
            window.setContentSize(NSSize(width: width, height: 700))
            spin(0.1)
            let column = min(container.size.width - 2 * container.lineFragmentPadding, Theme.columnWidth)
            let conflict = document.conflicts[0]
            let line = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: conflict.range.location), effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let next = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(conflict.range)), effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let box = editor(document).conflictBoxes.boxes(in: view.bounds).first?.box ?? .zero
            check("conflict box: in a \(Int(width)) pt window, under his line, at its left edge, the text column's width",
                  abs(box.minX - line.minX - container.lineFragmentPadding) < 1 && abs(box.width - column) < 1 && box.minY >= line.maxY && box.maxY <= next.minY
                    && (width < 1000 || box.width < container.size.width - 100),
                  "box \(box), line \(line), next \(next), column \(column)")
        }
        // View > Bigger in the narrow window: the box's text is measured again at the new size, and it
        // still fits between the user's line and the next.
        let small = editor(document).conflictBoxes.boxes(in: view.bounds).first?.box ?? .zero
        PlainEditorView.fontSize = 24
        spin(0.1)
        let conflict = document.conflicts[0]
        let line = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: conflict.range.location), effectiveRange: nil)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let next = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(conflict.range)), effectiveRange: nil)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let big = editor(document).conflictBoxes.boxes(in: view.bounds).first?.box ?? .zero
        check("conflict box: after View > Bigger to 24 pt in a narrow window, taller, still between his line and the next",
              big.height > small.height + 10 && big.minY >= line.maxY && big.maxY <= next.minY,
              "box \(small) -> \(big), line \(line), next \(next)")
        PlainEditorView.fontSize = Theme.actualSize
        spin(0.1)
        window.setFrame(frame, display: false)
        spin(0.1)
    }

    /// A conflict on a row whose cells wrap. Its box hangs under
    /// the row's tallest cell, not over its lower lines, and the next row starts under the box.
    private static func wideTableConflict() {
        let long = "The importer kept dropping the last row of each batch after a restart of the worker, on the staging server only, twice."
        let table = "# Runs\n\n| # | Agent | What happened | What it did |\n|---|---|---|---|\n"
            + "| 1 | codex | \(long) | Short. |\n| 2 | claude | Short. | \(long) |\n\nAfter.\n"
        let url = write("tab/wide-conflict.md", table)
        guard let document = open(url), let layout = editor(document).textView.layoutManager,
              let container = editor(document).textView.textContainer else { return check("wide table conflict: opens", false) }
        type("Mine, ", in: document, at: (table as NSString).range(of: "Short. |\n| 2").location)
        // The user inserts words just before "Short." and the disk write replaces it. The edits touch.
        rewrite(url, table.replacingOccurrences(of: "Short. |\n| 2", with: "Brief. |\n| 2"), byRename: true)
        spin(3) { document.conflicts.count == 1 && editor(document).changeMarks.isCurrent }
        guard document.conflicts.count == 1 else { return check("wide table conflict: one conflict", false, "\(document.conflicts)") }
        layout.ensureLayout(for: container)
        let view = editor(document).textView
        let text = document.content.string as NSString
        let row = text.lineRange(for: NSRange(location: text.range(of: "| 1 |").location, length: 0))
        // The bottom of the row's tallest cell: its text, not the line of its line ending.
        var top = CGFloat.greatestFiniteMagnitude, cells: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: row, actualCharacterRange: nil)) { _, used, _, _, _ in
            top = min(top, used.minY); cells = max(cells, used.maxY)
        }
        let next = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(row) + 2), effectiveRange: nil)
        let box = editor(document).conflictBoxes.boxes(in: view.bounds).first?.box.offsetBy(dx: -view.textContainerOrigin.x, dy: -view.textContainerOrigin.y) ?? .zero
        check("wide table conflict: the box is under the row's tallest cell, the next row under the box",
              box.height > 0 && cells - top > 2 * Theme.lineHeight && box.minY >= cells && box.maxY <= next.minY,
              "box \(box), cells end at \(cells), next row at \(next.minY)")
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    /// The text of a conflict's lines in the tab.
    private static func lines(of conflict: Conflict, in document: Document) -> String {
        (document.content.string as NSString).substring(with: conflict.range)
    }

    /// A conflict shown as a word diff between the user's lines and the disk version. A line only
    /// one side has is marked whole.
    private static func wordDiff() {
        func words(_ mine: String, _ theirs: String) -> [[String]] {
            let found = ConflictBoxes.wordDiff(mine, theirs)
            return [found.mine.map { (mine as NSString).substring(with: $0) }, found.theirs.map { (theirs as NSString).substring(with: $0) }]
        }
        func expect(_ name: String, _ mine: String, _ theirs: String, _ expected: [[String]]) {
            let got = words(mine, theirs)
            check("word diff: \(name)", got == expected, "\(got)")
        }
        expect("words changed in a line, the words between them kept together",
               "Ship on next Monday to the beta group.\n", "Ship on Tuesday to the beta group.\n", [["next Monday"], ["Tuesday"]])
        expect("words changed in two places of a line", "Ask Sam on Monday.\n", "Ask Kim on Friday.\n", [["Sam", "Monday"], ["Kim", "Friday"]])
        expect("a line only theirs is whole, the line both have is not marked",
               "Ship it.\n", "Ship it.\nThen tell the whole team.\n", [[], ["Then tell the whole team."]])
        expect("his lines removed: all of theirs is whole", "", "One.\nTwo.\n", [[], ["One.", "Two."]])
        expect("the same lines: nothing", "Same.\n", "Same.\n", [[], []])
        expect("emoji and accents: ranges in UTF-16 units", "Café 👍 ok\n", "Café 👎 ok\n", [["👍"], ["👎"]])
        expect("Windows line ends", "a b\r\nc\r\n", "a x\r\nc\r\n", [["b"], ["x"]])
        // Words are compared line with line, never across lines.
        expect("a line added after his: his word is not matched in it", "Review by Friday\n",
               "Review by Monday\nNotify QA on Friday\n", [["Friday"], ["Monday", "Notify QA on Friday"]])
        expect("a line added before his", "Review by Friday\n", "Notify QA\nReview by Monday\n", [["Friday"], ["Notify QA", "Monday"]])
        // Two disk lines share the same number of words with the user's line. The one with fewer
        // unmatched words is paired with it.
        expect("a tie goes to the line closer to his", "Review by Friday\n", "Review by Monday\nNotify QA by Friday\n",
               [["Friday"], ["Monday", "Notify QA by Friday"]])
    }

    private static func conflict() {
        // The merge itself: a clean change of theirs before the conflict moves it.
        let found = LineMerge.result(base: "x\na\nb\nc\nd\n", mine: "x\na\nb\nMINE\nd\n", theirs: "x1\nx2\na\nb\nTHEIRS\nd\n")
        check("conflict: the merge gives the clean change and the conflict, placed in the merged text",
              found.edits.count == 1 && found.conflicts == [LineMerge.Conflict(range: NSRange(location: 10, length: 5), theirs: "THEIRS\n",
                                                                                theirLines: 4..<5, base: "c\n")], "\(found)")

        let url = write("tab/conflict.md", plan)
        guard let document = open(url) else { return check("conflict: opens", false) }
        type("Mine, ", in: document, at: (plan as NSString).range(of: "Two.").location)
        let mine = document.content.snapshot()
        // The user's insertion just before "Two" touches the disk edit that replaces it.
        // The separate edit to "Five" comes only from disk.
        let theirs = plan.replacingOccurrences(of: "Two.", with: "Deux.").replacingOccurrences(of: "Five.", with: "Five, from the agent.")
        // Written by Codex, as its hook records it: the box names it.
        Writers.append([WriterRecord(path: SeenStore.path(of: url), agent: "codex", session: "check", cwd: folder.path,
                                     time: Date().timeIntervalSince1970, fingerprint: Handoff.fingerprint(theirs))])
        rewrite(url, theirs, byRename: true)
        let merged = mine.replacingOccurrences(of: "Five.", with: "Five, from the agent.")
        spin(3) { document.conflicts.count == 1 && editor(document).changeMarks.isCurrent }
        check("conflict: what does not conflict is merged, his line stays where theirs touches it",
              document.content.string == merged && document.isDocumentEdited, document.content.string.debugDescription)
        check("conflict: one conflict, his line, the agent's kept aside",
              document.conflicts.count == 1 && lines(of: document.conflicts[0], in: document) == "Mine, Two.\n"
                && document.conflicts[0].theirs == "Deux.\n", "\(document.conflicts)")
        check("conflict: the box names the agent whose write it is",
              editor(document).conflictBoxes.captions(of: document.conflicts[0])
                == ["You and Codex both changed this line", "Yours", "Codex", "Keep yours", "Take Codex’s"],
              "\(editor(document).conflictBoxes.captions(of: document.conflicts[0]))")
        check("conflict: one undo step, Changes from Disk", document.undoManager?.undoActionName == "Changes from Disk")
        // Undoing the merge, a batch of edits, gives the box's keys back too.
        editor(document).nextConflict(nil)
        let goneTo = editor(document).conflictBoxes.active != nil
        document.undoManager?.undo()
        spin(0.1)
        let afterUndo = editor(document).conflictBoxes.active
        document.undoManager?.redo()
        spin(1) { editor(document).changeMarks.isCurrent }
        check("conflict: gone to, its box takes the keys; Undo Changes from Disk gives them back",
              goneTo && afterUndo == nil && document.content.string == merged && document.conflicts.count == 1,
              "\(goneTo) \(String(describing: afterUndo)) \(document.content.string.debugDescription)")
        check("conflict: the agent's part is marked, his is not",
              tinted(document).contains { $0.contains("agent") } && !tinted(document).contains { $0.contains("Mine") }, "\(tinted(document))")
        check("conflict: the bar says both counts", document.editorController?.titleView.summary == "1 change, 1 conflict",
              document.editorController?.titleView.summary ?? "")
        check("conflict: the file on disk is not written, and it is the version the next save replaces",
              text(url) == theirs && document.diskVersion == (try? Data(contentsOf: url)) && !document.notMerged)
        check("conflict: while it is open, the next write is merged from the disk's version with his line as the base had it",
              document.mergeBase() == plan.replacingOccurrences(of: "Five.", with: "Five, from the agent."), document.mergeBase().debugDescription)

        boxInColumn(document)

        // Take theirs, its undo and redo.
        let id = document.conflicts[0].id
        let took = merged.replacingOccurrences(of: "Mine, Two.", with: "Deux.")
        editor(document).decideConflict(id, takeTheirs: true)
        spin(1) { editor(document).changeMarks.isCurrent }
        check("conflict: Take theirs puts the agent's line in place of his, one undo step, marked as the agent's",
              document.content.string == took && document.conflicts.isEmpty && document.undoManager?.undoActionName == "Take Theirs"
                && tinted(document).contains { $0.contains("Deux") } && document.editorController?.titleView.summary == "2 changes",
              "\(document.content.string.debugDescription) \(tinted(document)) \(document.editorController?.titleView.summary ?? "")")
        check("conflict: decided, the base is the disk's version", document.mergeBase() == nil)
        document.undoManager?.undo()
        spin(1) { editor(document).changeMarks.isCurrent }
        check("conflict: ⌘Z after Take theirs puts his line and the box back",
              document.content.string == merged && document.conflicts.count == 1 && document.conflicts[0].id == id
                && lines(of: document.conflicts[0], in: document) == "Mine, Two.\n"
                && document.editorController?.titleView.summary == "1 change, 1 conflict",
              "\(document.content.string.debugDescription) \(document.conflicts)")
        document.undoManager?.redo()
        check("conflict: redo takes theirs again", document.content.string == took && document.conflicts.isEmpty)
        document.undoManager?.undo()

        // Keep mine, its undo and redo.
        editor(document).decideConflict(id, takeTheirs: false)
        check("conflict: Keep mine leaves his line, the box goes, one undo step",
              document.content.string == merged && document.conflicts.isEmpty && document.undoManager?.undoActionName == "Keep Mine"
                && document.editorController?.titleView.summary == "1 change")
        document.undoManager?.undo()
        check("conflict: ⌘Z after Keep mine brings the box back", document.content.string == merged && document.conflicts.count == 1)
        document.undoManager?.redo()
        check("conflict: redo keeps his line again", document.content.string == merged && document.conflicts.isEmpty && document.mergeBase() == nil)

        // A later write elsewhere merges without reopening the conflict the user decided.
        let again = theirs + "Six.\n"
        rewrite(url, again, byRename: false)
        spin(3) { document.content.string.hasSuffix("Six.\n") }
        check("conflict: after Keep mine, a later write elsewhere merges and does not ask about his line again",
              document.content.string == merged + "Six.\n" && document.conflicts.isEmpty, "\(document.content.string.debugDescription) \(document.conflicts)")
        check("conflict: his save then writes exactly the tab's text", save(document) && !document.isDocumentEdited
              && (try? Data(contentsOf: url)) == FileCodec.encode(text: document.content.string, hasBOM: false))
        document.close()
    }

    /// A new disk write can rediscover an open conflict while preserving edits and decisions
    /// made in the editor.
    private static func conflictAgain() {
        let url = write("tab/conflict-again.md", plan)
        guard let document = open(url) else { return check("conflict again: opens", false) }
        type("Mine, ", in: document, at: (plan as NSString).range(of: "Two.").location)
        type("Ours ", in: document, at: (document.content.string as NSString).range(of: "Four.").location)
        let first = plan.replacingOccurrences(of: "Two.", with: "Deux.").replacingOccurrences(of: "Four.", with: "Quatre.")
        func written(by agent: String, _ text: String) {
            Writers.append([WriterRecord(path: SeenStore.path(of: url), agent: agent, session: "check", cwd: folder.path,
                                         time: Date().timeIntervalSince1970, fingerprint: Handoff.fingerprint(text))])
        }
        written(by: "claude", first)
        rewrite(url, first, byRename: true)
        spin(3) { document.conflicts.count == 2 }
        check("conflict again: two conflicts", document.conflicts.map(\.theirs) == ["Deux.\n", "Quatre.\n"]
              && document.editorController?.titleView.summary == "2 conflicts", "\(document.conflicts) \(document.editorController?.titleView.summary ?? "")")
        // The user types inside the first conflict and takes the disk version of the second.
        type("really ", in: document, at: (document.content.string as NSString).range(of: "Two.").location)
        let second = document.conflicts[1].id
        editor(document).decideConflict(second, takeTheirs: true)
        check("conflict again: his typing stays in the conflict's lines", document.conflicts.count == 1
              && lines(of: document.conflicts[0], in: document) == "Mine, really Two.\n", "\(document.conflicts)")
        // The agent writes again, adding a line at the end and changing a word in the line the user took.
        let next = first.replacingOccurrences(of: "Quatre.", with: "Quatre, encore.") + "Six.\n"
        written(by: "codex", next)
        rewrite(url, next, byRename: false)
        spin(3) { document.content.string.hasSuffix("Six.\n") }
        check("conflict again: the new write is merged, the open conflict found again with what he typed, theirs kept",
              document.content.string == "# Plan\n\nOne.\nMine, really Two.\nThree.\nQuatre, encore.\nFive.\nSix.\n"
                && document.conflicts.count == 1 && lines(of: document.conflicts[0], in: document) == "Mine, really Two.\n"
                && document.conflicts[0].theirs == "Deux.\n",
              "\(document.content.string.debugDescription) \(document.conflicts)")
        check("conflict again: the conflict found again keeps the name of the agent that wrote its lines, not the later writer's",
              document.conflicts.first.map { editor(document).conflictBoxes.captions(of: $0)[0] } == "You and Claude both changed this line",
              "\(document.conflicts.first.map { editor(document).conflictBoxes.captions(of: $0) } ?? [])")
        check("conflict again: the base is the new version, the disk is not written",
              document.diskVersion == (try? Data(contentsOf: url)) && text(url) == next)
        // Undo past the later write and then undo taking the disk version. The user's line comes back
        // without its old box because that disk version is gone. The newer box stays.
        let open = document.conflicts.map(\.id)
        document.undoManager?.undo()
        document.undoManager?.undo()
        check("conflict again: an undo past the later write keeps its conflict open, and brings back no box of the earlier one",
              document.content.string.contains("Ours Four.") && document.conflicts.map(\.id) == open
                && editor(document).conflicts.map(\.id) == open, "\(document.content.string.debugDescription) \(editor(document).conflicts)")
        document.close()
    }

    /// The merge edits lines above and below a conflict in one batch. Undo keeps the conflict on
    /// the user's line without taking in everything between the first and last edits.
    private static func conflictAfterUndo() {
        let url = write("tab/conflict-undo.md", plan)
        guard let document = open(url) else { return check("conflict, undo: opens", false) }
        type("Mine, ", in: document, at: (plan as NSString).range(of: "Three.").location)
        let mine = document.content.snapshot()
        let theirs = plan.replacingOccurrences(of: "One.", with: "One, from the agent.")
            .replacingOccurrences(of: "Three.", with: "Trois.").replacingOccurrences(of: "Five.", with: "Five, from the agent.")
        rewrite(url, theirs, byRename: true)
        spin(3) { document.conflicts.count == 1 }
        document.undoManager?.undo()
        check("conflict, undo: Undo Changes from Disk leaves the conflict on his line only",
              document.content.string == mine && document.conflicts.count == 1 && lines(of: document.conflicts[0], in: document) == "Mine, Three.\n",
              "\(document.content.string.debugDescription) \(document.conflicts.map { lines(of: $0, in: document) })")
        document.undoManager?.redo()
        check("conflict, undo: redo of the merge, the conflict still his line",
              document.content.string == mine.replacingOccurrences(of: "One.", with: "One, from the agent.").replacingOccurrences(of: "Five.", with: "Five, from the agent.")
                && document.conflicts.count == 1 && lines(of: document.conflicts[0], in: document) == "Mine, Three.\n",
              "\(document.content.string.debugDescription) \(document.conflicts.map { lines(of: $0, in: document) })")
        document.undoManager?.undo()
        if let conflict = document.conflicts.first { editor(document).decideConflict(conflict.id, takeTheirs: true) }
        check("conflict, undo: then Take theirs replaces his line and nothing else",
              document.content.string == plan.replacingOccurrences(of: "Three.", with: "Trois."), document.content.string.debugDescription)
        document.undoManager?.undo()
        check("conflict, undo: and its undo puts his line and the conflict back",
              document.content.string == mine && document.conflicts.count == 1 && lines(of: document.conflicts[0], in: document) == "Mine, Three.\n")
        document.close()
        replaceAll(between: "\n")
        // A list, no unchanged line between the lines Replace All changes.
        replaceAll(between: "", bullet: "- ")
    }

    /// Replace All changes the user's line and lines on both sides in one notification, as do undo
    /// and redo. The conflict stays on the same line.
    private static func replaceAll(between: String, bullet: String = "") {
        let kind = bullet.isEmpty ? "" : " in a list"
        func lines(_ top: String, _ middle: String, _ bottom: String) -> String {
            "\(bullet)\(top)\n\(between)\(bullet)\(middle)\n\(between)\(bullet)\(bottom)\n"
        }
        let first = lines("Top Monday.", "Some Monday.", "Bottom Monday.")
        let url = write("tab/conflict-replace-all\(bullet.isEmpty ? "" : "-list").md", first)
        guard let document = open(url) else { return check("conflict, Replace All\(kind): opens", false) }
        type("Mine ", in: document, at: (first as NSString).range(of: "Some").location)
        rewrite(url, first.replacingOccurrences(of: "Some", with: "Their"), byRename: true)
        spin(3) { document.conflicts.count == 1 }
        let view = editor(document).textView
        func item(_ action: NSTextFinder.Action) -> NSMenuItem {
            let item = NSMenuItem()
            item.tag = action.rawValue
            return item
        }
        view.performTextFinderAction(item(.showReplaceInterface))
        spin(0.3)
        var fields: [NSTextField] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable { fields.append(field) }
            view.subviews.forEach(walk)
        }
        if let bar = editor(document).findBarView { walk(bar) }
        guard fields.count >= 2 else { return check("conflict, Replace All\(kind): the find bar shows its two fields", false, "\(fields.count)") }
        fields[0].stringValue = "Monday"
        fields[1].stringValue = "Friday"
        NSPasteboard(name: .find).clearContents()
        NSPasteboard(name: .find).setString("Monday", forType: .string)
        view.performTextFinderAction(item(.replaceAll))
        func his() -> [String] { document.conflicts.map { self.lines(of: $0, in: document) } }
        check("conflict, Replace All\(kind): on his line and on both sides of it, the conflict stays his line",
              document.content.string == lines("Top Friday.", "Mine Some Friday.", "Bottom Friday.") && his() == ["\(bullet)Mine Some Friday.\n"],
              "\(document.content.string.debugDescription) \(his())")
        document.undoManager?.undo()
        check("conflict, Replace All\(kind): undone, still his line", his() == ["\(bullet)Mine Some Monday.\n"],
              "\(document.content.string.debugDescription) \(his())")
        document.undoManager?.redo()
        check("conflict, Replace All\(kind): redone, still his line", his() == ["\(bullet)Mine Some Friday.\n"], "\(his())")
        if let conflict = document.conflicts.first { editor(document).decideConflict(conflict.id, takeTheirs: true) }
        check("conflict, Replace All\(kind): then Take theirs replaces his line and nothing else",
              document.content.string == lines("Top Friday.", "Their Monday.", "Bottom Friday."), document.content.string.debugDescription)
        document.close()
    }

    /// A key typed while the merge is being worked out: it starts again from the new text.
    private static func typedMeanwhile() {
        let url = write("tab/meanwhile.md", plan)
        guard let document = open(url) else { return check("meanwhile: opens", false) }
        type("A", in: document, at: 0)
        var held = 0
        Document.afterRead = { read in
            guard read.lastPathComponent == "meanwhile.md" else { return }
            held += 1
            if held == 1 { usleep(400_000) }
        }
        defer { Document.afterRead = nil }
        rewrite(url, plan + "Six, from the agent.\n", byRename: true)
        spin(0.2)
        let view = editor(document).textView
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.insertText("B", replacementRange: view.selectedRange())
        spin(3) { document.content.string.hasSuffix("Six, from the agent.\n") }
        check("meanwhile: a key typed during the merge is kept, and the merge is made from the text with it",
              document.content.string == "AB" + plan + "Six, from the agent.\n" && held >= 2, "\(document.content.string.debugDescription) reads \(held)")
        document.close()
    }

    // MARK: Speed

    /// A file of about 650 KB: one user edit near the top and two from the agent further down.
    /// The merge runs off the main thread. The check times the work the main thread does.
    private static func speed() {
        let line = "A line of a long plan, with **bold**, a [link](https://example.com) and some more words.\n"
        let base = (0..<7200).map { "\($0) " + line }.joined()
        var mineLines = LineMerge.lines(base).map { String(decoding: $0, as: UTF16.self) }
        mineLines[40] = "40 his edit.\n"
        var theirLines = mineLines
        theirLines[40] = String(decoding: LineMerge.lines(base)[40], as: UTF16.self)
        theirLines[3600] = "3600 the agent's edit.\n"
        theirLines.insert("A new line from the agent.\n", at: 7000)
        let mine = mineLines.joined(), theirs = theirLines.joined()
        let started = DispatchTime.now().uptimeNanoseconds
        let edits = LineMerge.edits(base: base, mine: mine, theirs: theirs)
        let merge = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        check("speed: the 650 KB merge has the agent's two edits", edits?.count == 2, String(describing: edits?.count))

        let url = write("speed/large.md", base)
        guard let document = open(url), let edits else { return check("speed: opens", false) }
        document.content.load(mine)
        spin(0.5)
        let applyStart = DispatchTime.now().uptimeNanoseconds
        _ = editor(document).apply(edits, undoName: "Changes from Disk")
        let apply = Double(DispatchTime.now().uptimeNanoseconds - applyStart) / 1_000_000
        check("speed: applied, the text is the merge", document.content.string == LineMerge.merge(base: base, mine: mine, theirs: theirs))
        // Time a keystroke immediately after applying the merge.
        let view = editor(document).textView
        view.setSelectedRange(NSRange(location: 10, length: 0))
        let keyStart = DispatchTime.now().uptimeNanoseconds
        view.insertText("k", replacementRange: view.selectedRange())
        let key = Double(DispatchTime.now().uptimeNanoseconds - keyStart) / 1_000_000
        // About the most a group is merged word by word: a paragraph of 1,800 words on 9 lines,
        // one word changed by the user. The agent rewrites alternate words, starting partway through each line.
        let paragraph = (0..<9).map { line in (0..<200).map { "word\(line * 200 + $0)" } }
        var hisWords = paragraph, theirWords = paragraph
        hisWords[0][3] = "his"
        for line in 0..<9 { for index in stride(from: 11, to: 200, by: 2) { theirWords[line][index] = "agent\(index)" } }
        func joined(_ lines: [[String]]) -> String { "# Plan\n" + lines.map { $0.joined(separator: " ") + "\n" }.joined() }
        let wordsStart = DispatchTime.now().uptimeNanoseconds
        let wordMerge = LineMerge.merge(base: joined(paragraph), mine: joined(hisWords), theirs: joined(theirWords))
        let words = Double(DispatchTime.now().uptimeNanoseconds - wordsStart) / 1_000_000
        var both = theirWords
        both[0][3] = "his"
        check("speed: a paragraph of 1,800 words on 9 lines, every other word rewritten, still merges word by word",
              wordMerge == joined(both), String(describing: wordMerge?.prefix(80)))
        print("SPEED merge: \(base.utf8.count / 1000) KB, the merge \(String(format: "%.1f", merge)) ms off the main thread, applying it \(String(format: "%.1f", apply)) ms on it, a key after it \(String(format: "%.1f", key)) ms; word by word, a paragraph of 1,800 words \(String(format: "%.1f", words)) ms off the main thread")
        document.close()
    }

    // MARK: Plain --changes

    private static func changesCommand(_ url: URL) -> String {
        SeenStore.flush()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--changes", url.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["PLAIN_STORE": SeenStore.folder.path]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "\(error)" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
