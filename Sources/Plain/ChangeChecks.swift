import AppKit
import PlainKit

/// `Plain --check-changes`: what changed since a baseline, with no window. The diff on its own,
/// then the marks in a view: they never change the text or the bytes a save writes, a put back is
/// one undo step, they follow typing, and on a large file typing does not wait for them.
enum ChangeChecks {
    private static var passed = 0
    private static var failures: [String] = []

    private static func expect(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    /// Lets queued work run: marks are found again just after an edit.
    private static func settle(_ seconds: Double = 0.05) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }

    /// The text of some ranges of a text.
    private static func pieces(_ ranges: [NSRange], of text: String) -> [String] {
        ranges.map { (text as NSString).substring(with: $0) }
    }

    /// A change in one line: what is tinted, and what each red mark holds, with what took its place.
    private static func describe(_ blocks: [ChangeDiff.Block], in text: String) -> String {
        blocks.map { block in
            let added = pieces(block.added, of: text).map { "+\($0.debugDescription)" }
            let removed = block.removed.map { "-\($0.text.debugDescription)@\($0.range.location)/\($0.range.length)" }
            return "[" + (added + removed).joined(separator: " ") + "]"
        }.joined(separator: " ")
    }

    static func run(_ arguments: [String]) -> Int32 {
        diffCases()
        bounds()
        editorCases()
        spacesAndRules()
        noteCases()
        savedBytes()
        reviewCases()
        muchChanged()
        largeFile()
        scrollAfterMerge()
        steadyWhileTyping()
        print("CHANGES: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    // MARK: The diff

    private static func diffCases() {
        func check(_ name: String, _ old: String, _ new: String, _ expected: String) {
            let got = describe(ChangeDiff.blocks(from: old, to: new), in: new)
            expect("diff: \(name)", got == expected, "got \(got), expected \(expected)")
        }
        check("identical texts give no change", "# Title\n\nSome text.\n", "# Title\n\nSome text.\n", "")
        check("both empty", "", "", "")
        check("insert a word inside a line", "The cat sat.\n", "The black cat sat.\n", "[+\"black \"]")
        check("delete a word inside a line", "The black cat sat.\n", "The cat sat.\n", "[-\"black \"@4/0]")
        check("change a word inside a line", "The cat sat.\n", "The dog sat.\n", "[+\"dog\" -\"cat\"@4/3]")
        check("two words changed, a space between, one change", "a b c d\n", "a x y d\n", "[+\"x y\" -\"b c\"@2/3]")
        check("insert a line", "one\nthree\n", "one\ntwo\nthree\n", "[+\"two\"]")
        check("delete a line", "one\ntwo\nthree\n", "one\nthree\n", "[-\"two\\n\"@4/0]")
        check("moved block: removed at one place, added at the other",
              "A line\nB line\nC line\n", "B line\nC line\nA line\n", "[-\"A line\\n\"@0/0] [+\"A line\"]")
        check("empty baseline: all of it added", "", "Hello\nWorld\n", "[+\"Hello\" +\"World\"]")
        check("all of it removed", "Hello\n", "", "[-\"Hello\\n\"@0/0]")
        check("a rewritten line is one change", "The quick brown fox\n", "A slow green turtle\n",
              "[+\"A slow green turtle\" -\"The quick brown fox\\n\"@0/20]")
        check("last line without a line end", "one\ntwo", "one\ntwo\nthree", "[+\"three\"]")
        check("accented words", "Un café noir\n", "Un thé noir\n", "[+\"thé\" -\"café\"@3/3]")
        check("two changes far apart", "a\nb\nc\nd\ne\n", "A\nb\nc\nd\nE\n", "[+\"A\" -\"a\\n\"@0/2] [+\"E\" -\"e\\n\"@8/2]")
        // Precomposed and decomposed é are one Character for Swift, two different texts for the file.
        let decomposed = ChangeDiff.blocks(from: "caf\u{E9}\n", to: "cafe\u{301}\n")
        expect("diff: a change Swift's String would call equal is a change",
               decomposed.count == 1 && decomposed[0].removed.first?.range == NSRange(location: 0, length: 6))
        // Hidden Markdown markers are text like any other.
        check("bold added around a word", "Make it count.\n", "Make it **count**.\n", "[+\"**\" +\"**\"]")
    }

    /// Random edits of random texts: every range inside the text, in order, never overlapping.
    private static func bounds() {
        var generator = SystemRandomNumberGenerator()
        let words = ["alpha", "beta", "**bold**", "- item", "| a | b |", "\n", "\n\n", " ", "é", "😀", "# Head", "`code`"]
        var bad: [String] = []
        for _ in 0..<300 {
            var old = ""
            for _ in 0..<Int.random(in: 0...40, using: &generator) { old += words.randomElement(using: &generator)! + " " }
            var new = Array(old)
            for _ in 0..<Int.random(in: 0...6, using: &generator) {
                let at = Int.random(in: 0...new.count, using: &generator)
                if Bool.random(using: &generator) || new.isEmpty {
                    new.insert(contentsOf: words.randomElement(using: &generator)!, at: at)
                } else {
                    new.removeSubrange(at..<min(new.count, at + Int.random(in: 1...8, using: &generator)))
                }
            }
            let text = String(new)
            let length = (text as NSString).length
            let blocks = ChangeDiff.blocks(from: old, to: text)
            var last = 0
            for block in blocks {
                let ranges = [block.lines] + block.added + block.removed.map(\.range)
                if ranges.contains(where: { $0.location < 0 || NSMaxRange($0) > length }) { bad.append("out of the text") }
                if block.lines.location < last { bad.append("blocks out of order") }
                last = NSMaxRange(block.lines)
                for range in block.added + block.removed.map(\.range) where block.lines.length > 0
                    && (range.location < block.lines.location || NSMaxRange(range) > NSMaxRange(block.lines)) {
                    bad.append("a mark outside its lines")
                }
            }
            if old == text, !blocks.isEmpty { bad.append("a change between identical texts") }
            if old != text, blocks.isEmpty { bad.append("no change between different texts") }
        }
        expect("diff: 300 random edits keep every mark inside the text, in order", bad.isEmpty, Set(bad).joined(separator: ", "))

        // One stretch removed from a line: putting every removal back, from the last, gives the baseline.
        var wrong: [String] = []
        for _ in 0..<300 {
            var lines: [String] = []
            for _ in 0..<Int.random(in: 1...8, using: &generator) {
                var line = ""
                for _ in 0..<Int.random(in: 1...10, using: &generator) {
                    line += words.filter { !$0.contains("\n") }.randomElement(using: &generator)! + " "
                }
                lines.append(line)
            }
            let old = lines.joined(separator: "\n") + "\n"
            let which = Int.random(in: 0..<lines.count, using: &generator)
            var line = Array(lines[which])
            let at = Int.random(in: 0..<line.count, using: &generator)
            line.removeSubrange(at..<min(line.count, at + Int.random(in: 1...12, using: &generator)))
            lines[which] = String(line)
            let text = lines.joined(separator: "\n") + "\n"
            let back = NSMutableString(string: text)
            for removal in ChangeDiff.blocks(from: old, to: text).flatMap(\.removed).reversed() {
                back.replaceCharacters(in: removal.range, with: removal.text)
            }
            if back as String != old { wrong.append("\(old.debugDescription) → \(text.debugDescription) → \((back as String).debugDescription)") }
        }
        expect("diff: 300 removals inside a line, all put back, give the baseline", wrong.isEmpty, wrong.first ?? "")
    }

    // MARK: In a view

    private static func editorCases() {
        let old = "# Notes\n\nThe cat sat on the mat.\n\nA line to remove.\n\nLast line.\n"
        let new = "# Notes\n\nThe dog sat on the mat today.\n\nLast line.\nAn added line.\n"
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        let textView = editor.textView
        editor.text = new
        let attributes = NSAttributedString(attributedString: editor.content.storage)
        var told = 0
        editor.onChangesChange = { told += 1 }
        expect("no baseline, no change", editor.changeCount == 0 && editor.baseline == nil)
        editor.baseline = old
        expect("a baseline shows its changes at once", editor.changeCount == 3, "\(editor.changeCount) changes")
        expect("and the host is told", told == 1, "told \(told) times")
        // Drawn, hovered, gone through: the text and its attributes stay exactly as they were.
        editor.layoutManager.ensureLayout(for: editor.container)
        if let rep = textView.bitmapImageRepForCachingDisplay(in: textView.bounds) { textView.cacheDisplay(in: textView.bounds, to: rep) }
        _ = editor.changeMarks.showLabel(removal: 0)
        editor.nextChange(nil)
        let first = textView.selectedRange().location
        editor.nextChange(nil)
        let second = textView.selectedRange().location
        editor.previousChange(nil)
        let back = textView.selectedRange().location
        expect("next change goes to the first, then the second; previous comes back",
               first == (new as NSString).range(of: "dog").location && second > first && back == first,
               "\(first) \(second) \(back)")
        for _ in 0..<editor.changeMarks.hunks.count { editor.nextChange(nil) }
        expect("next after the last goes round to the first", textView.selectedRange().location == first)
        expect("marks change neither the text nor its attributes",
               editor.text == new && editor.content.storage.isEqual(to: attributes) || attributesOnlyRevealed(editor, attributes, new),
               editor.text.debugDescription)

        // Put back, one undo step.
        textView.undoManager?.removeAllActions()
        guard let dogCat = editor.changeMarks.blocks.flatMap(\.removed).first(where: { $0.text == "cat" }) else {
            return expect("the change of a word has a red mark", false)
        }
        editor.changeMarks.putBack(dogCat)
        let putBack = "# Notes\n\nThe cat sat on the mat today.\n\nLast line.\nAn added line.\n"
        expect("put back replaces the changed word with what was there", editor.text == putBack, editor.text.debugDescription)
        for _ in 0..<40 where !editor.changeMarks.isCurrent { settle() }
        expect("and the marks follow", editor.changeCount == 3 && !describe(editor.changeMarks.blocks, in: editor.text).contains("cat"),
               describe(editor.changeMarks.blocks, in: editor.text))
        textView.undoManager?.undo()
        settle()
        expect("one undo takes the put back away", editor.text == new && textView.undoManager?.canUndo == false,
               "\(editor.text.debugDescription) canUndo \(textView.undoManager?.canUndo == true)")
        textView.undoManager?.redo()
        expect("and redo puts it back again", editor.text == putBack)
        textView.undoManager?.undo()
        settle()

        // A removed line, put back by a click on its mark.
        guard let line = editor.changeMarks.blocks.first(where: { $0.lines.length == 0 })?.removed.first else {
            return expect("a removed line has a red mark", false)
        }
        expect("the red mark of a removed line holds the line", line.text.trimmingCharacters(in: .newlines) == "A line to remove.",
               line.text.debugDescription)
        editor.changeMarks.putBack(line)
        settle()
        expect("put back, the line is there again and its change is gone",
               editor.text == "# Notes\n\nThe dog sat on the mat today.\n\nA line to remove.\n\nLast line.\nAn added line.\n"
               && editor.changeCount == 2, "\(editor.changeCount) \(editor.text.debugDescription)")
        textView.undoManager?.undo()
        settle()
        expect("undoing the put back of a line brings its mark back", editor.changeCount == 3
               && editor.changeMarks.blocks.contains { $0.lines.length == 0 }, "\(editor.changeCount) changes")

        // Typing inside a changed passage: the marks follow on the next turn of the run loop.
        let today = (editor.text as NSString).range(of: "today")
        textView.setSelectedRange(NSRange(location: NSMaxRange(today), length: 0))
        textView.insertText("!", replacementRange: textView.selectedRange())
        expect("right after a key, the marks have moved along with the text",
               editor.changeMarks.blocks.allSatisfy { NSMaxRange($0.lines) <= (editor.text as NSString).length })
        settle()
        let added = pieces(editor.changeMarks.blocks.flatMap(\.added), of: editor.text)
        expect("typing in a changed passage is marked with it", added.contains { $0.contains("today!") }, added.description)
        expect("found again, not only moved", editor.changeMarks.isCurrent)

        // Typing outside every change is the reader's own: never marked.
        editor.text = "The cat sat.\n"
        editor.baseline = "The cat sat.\n"
        expect("a text the same as its baseline has no change", editor.changeCount == 0)
        textView.insertText("x", replacementRange: NSRange(location: 3, length: 0))
        settle()
        expect("a key with no change around is not marked", editor.changeCount == 0 && editor.baseline == "Thex cat sat.\n",
               "\(editor.changeCount) \(String(describing: editor.baseline))")
        textView.undoManager?.undo()
        settle()
        expect("undoing it marks nothing either", editor.changeCount == 0 && editor.text == "The cat sat.\n"
               && editor.baseline == "The cat sat.\n")
        ownTyping(editor)

        // Nil clears every mark.
        editor.text = new
        editor.baseline = old
        told = 0
        editor.baseline = nil
        expect("baseline nil clears every mark, and the host is told",
               editor.changeCount == 0 && editor.changeMarks.blocks.isEmpty && told == 1 && editor.text == new)
        textView.insertText("more", replacementRange: NSRange(location: 0, length: 0))
        settle()
        expect("and typing then marks nothing", editor.changeCount == 0)

        // A view that cannot be typed in shows the marks and puts nothing back.
        editor.text = new
        editor.baseline = old
        editor.isEditable = false
        if let removal = editor.changeMarks.blocks.flatMap(\.removed).first { editor.changeMarks.putBack(removal) }
        expect("read only, nothing is put back", editor.text == new && editor.changeCount == 3)
        editor.isEditable = true

        // YAML, and the other font.
        editor.mode = .yaml
        editor.text = "name: plain\nversion: 2\n"
        editor.baseline = "name: plain\nversion: 1\n"
        expect("YAML: one change", editor.changeCount == 1 && editor.text == "name: plain\nversion: 2\n")
        let nested = "launch:\n  owner: Ana\n", flat = "launch:\nowner: Ana\n"
        let review = editor.changeMarks
        editor.text = flat
        editor.baseline = nested
        expect("YAML: removing an indent reaches review with the old spaces intact",
               editor.changeCount == 1 && review.hunks.first?.old == "  " && review.diffBlocks.first?.old.first?.text == "  owner: Ana")
        review.focus(0, activate: true)
        review.putBackFocused()
        expect("YAML: Put Back restores the nested key", editor.text == nested && editor.changeCount == 0)
        editor.baseline = flat
        expect("YAML: adding an indent is marked", review.hunks.first?.added == [NSRange(location: 8, length: 2)])
        review.keepBlock(0)
        expect("YAML: Keep accepts the new indent", editor.text == nested && editor.changeCount == 0)
        editor.text = "launch: \n  owner:  Ana\n \t\n"
        editor.baseline = nested + "\n"
        expect("YAML: spacing within a line and on blank lines stays quiet", editor.changeCount == 0)
        editor.mode = .markdown
        PlainEditorView.font = .systemSans
        editor.text = new
        editor.baseline = old
        expect("System Sans: the same changes", editor.changeCount == 3 && editor.text == new)
        PlainEditorView.font = .systemMono

        // The menu items.
        let item = NSMenuItem(title: "Next Change", action: #selector(PlainEditorView.nextChange(_:)), keyEquivalent: "")
        expect("Next Change is on while there are changes", editor.validateMenuItem(item))
        editor.baseline = nil
        expect("and off when there are none", !editor.validateMenuItem(item))
    }

    /// The reader's own typing, around the marks of an agent's changes.
    /// A change made only of spaces or tabs is no change; lines only
    /// removed are a red rule across the text; a label opens under the line of its mark.
    private static func spacesAndRules() {
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        func marks() -> String { describe(editor.changeMarks.blocks, in: editor.text) }
        editor.text = "The cat sat.\n    Indented.\nEnd. \n"
        editor.baseline = "The cat  sat.\n\tIndented.\nEnd.\n"
        expect("spaces: a change only of spaces or tabs has no mark and no count",
               editor.changeCount == 0 && editor.changeMarks.blocks.isEmpty, marks())
        editor.baseline = nil
        editor.text = "First line.\n\nSecond line.\n"
        editor.baseline = "First line.\nSecond line.\n"
        expect("spaces: an empty line added is a change (review 1)", editor.changeCount == 1, marks())
        editor.text = "One  two.\nThree.\n\nFour.\n"
        editor.baseline = "One two.\n\tThree.\nFour.\n"
        expect("spaces: a line break added next to spaces changed is a change", editor.changeCount == 1, marks())
        editor.text = "First line.<!-- note: keep -->\nSecond.\n\nMy note:\n<!-- note: mine -->\n"
        editor.baseline = "First  line.<!-- note: keep -->\nSecond.\n\nMy  note:\n<!-- note: mine -->\n"
        expect("spaces: on lines with notes too (review 2)", editor.changeCount == 0, marks())
        editor.text = "First line.<!-- note: keep -->\nSecond, changed.\n"
        editor.baseline = "First  line.<!-- note: keep -->\nSecond.\n"
        expect("spaces: a word changed next to them still counts", editor.changeCount == 1, marks())
        editor.baseline = nil

        editor.text = "Ship the-draft by noon.\n"
        editor.baseline = "Ship the draft today.\n"
        expect("spaces: a space removed inside a bigger change has no red mark, its words stay marked",
               editor.changeCount == 1 && editor.changeMarks.blocks.flatMap(\.removed).map(\.text) == ["today"]
                && pieces(editor.changeMarks.blocks.flatMap(\.added), of: editor.text).contains("-"), marks())
        editor.baseline = nil

        let old = "A b.\n\nC d.\n\nE f.\n"
        editor.text = "A  b.\n\nC e.\n\nE f.\n"
        editor.baseline = old
        expect("spaces: a change of a word next to one of spaces: only the word is marked",
               editor.changeCount == 1 && editor.changeMarks.blocks.flatMap(\.removed).map(\.text) == ["d"]
                && pieces(editor.changeMarks.blocks.flatMap(\.added), of: editor.text) == ["e"], marks())
        editor.textView.insertText("!", replacementRange: NSRange(location: (editor.text as NSString).length - 1, length: 0))
        settle()
        expect("spaces: typing after it is no change either: the spaces' place is known",
               editor.changeCount == 1 && !marks().contains("!") && editor.text.hasSuffix("E f.!\n"), marks())
        editor.baseline = nil
        editor.text = "C e.\n\nA  b.\n\nE f.\n"
        editor.baseline = "C d.\n\nA b.\n\nE f.\n"
        editor.textView.insertText("!", replacementRange: NSRange(location: (editor.text as NSString).length - 1, length: 0))
        settle()
        expect("spaces: the same with the spaces after the word changed",
               editor.changeCount == 1 && !marks().contains("!") && editor.text.hasSuffix("E f.!\n"), marks())
        editor.baseline = nil

        editor.text = "One.\n\nThree.\n"
        editor.baseline = "One.\n\nTwo.\n\nThree.\n"
        editor.layoutManager.ensureLayout(for: editor.container)
        let rules = editor.changeMarks.rules()
        let left = editor.textView.textContainerOrigin.x + editor.container.lineFragmentPadding + ((editor.container as? ColumnContainer)?.columnLeft ?? 0)
        expect("dash: a removed line is one change and one short red dash in the margin, where it was",
               editor.changeCount == 1 && rules.count == 1 && (rules.first?.maxX ?? .infinity) < left && (rules.first?.width ?? 0) < 30,
               "\(rules) column at \(left)")
        if let rule = rules.first {
            let hit = editor.changeMarks.hover(at: NSPoint(x: rule.midX, y: rule.midY))
            let label = editor.changeMarks.labelFrame
            expect("dash: the pointer over it shows the removed line, under it",
                   hit && label.map { $0.minY >= rule.midY } == true, "\(hit) \(String(describing: label)) dash \(rule)")
            _ = editor.changeMarks.hover(at: nil)
            expect("dash: nothing across the text where the line was", !editor.changeMarks.hover(at: NSPoint(x: left + 100, y: rule.midY)))
        }
        editor.baseline = nil

        // In a window wider than the column: the dash keeps to the column's margin.
        let wide = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 1400, height: 400))
        wide.text = "One.\n\nThree.\n"
        wide.baseline = "One.\n\nTwo.\n\nThree.\n"
        settle()
        wide.layoutManager.ensureLayout(for: wide.container)
        let dash = wide.changeMarks.rules().first ?? .zero
        let wideLeft = wide.textView.textContainerOrigin.x + wide.container.lineFragmentPadding + ((wide.container as? ColumnContainer)?.columnLeft ?? 0)
        expect("dash: in a wide window, in the margin just left of the column",
               wide.changeCount == 1 && dash.maxX < wideLeft && dash.minX > wideLeft - 40, "dash \(dash), column at \(wideLeft)")

        editor.text = "First line.\n\nThe sat on the mat.\n"
        editor.baseline = "First line.\n\nThe cat sat on the mat.\n"
        expect("words removed inside a line: with the bar closed, no old words drawn", editor.changeMarks.oldWordsShown == nil)
        editor.changeMarks.focus(0, activate: true)
        editor.layoutManager.ensureLayout(for: editor.container)
        let shown = editor.changeMarks.showLabel(removal: 0)
        expect("words removed inside a line: no red mark or label, the old word drawn before the change in focus",
               !shown && editor.changeMarks.rules().isEmpty && editor.changeMarks.oldWordsShown == "cat",
               "\(shown) \(editor.changeMarks.oldWordsShown ?? "no old words")")
        editor.baseline = nil
    }

    private static func ownTyping(_ editor: PlainEditorView) {
        let textView = editor.textView
        let old = "# Plan\n\nFirst line.\n\nSecond line.\n\nA line to remove.\nThird line.\n"
        let new = "# Plan\n\nFirst line, changed.\n\nSecond line.\n\nThird line.\nAdded at the end"
        editor.text = new
        editor.baseline = old
        func type(_ string: String, at location: Int) {
            textView.setSelectedRange(NSRange(location: location, length: 0))
            textView.insertText(string, replacementRange: textView.selectedRange())
            settle()
        }
        // What is marked, without where: typing elsewhere moves the marks after it.
        func now() -> String {
            describe(editor.changeMarks.blocks, in: editor.text).replacingOccurrences(of: "@[0-9]+/", with: "@/", options: .regularExpression)
        }
        let before = now()
        expect("own typing: setup, three changes", editor.changeCount == 3, before)
        type("My ", at: (editor.text as NSString).range(of: "Second").location)
        expect("own typing: a word typed in an unchanged line leaves the marks as they were", now() == before, now())
        type("Top. ", at: 0)
        expect("own typing: and at the very start", now() == before, now())
        type("x", at: (editor.text as NSString).range(of: "Third").location)
        expect("own typing: and at the start of the line after a removed one", now() == before, now())
        let changed = (editor.text as NSString).range(of: "changed")
        type("really ", at: changed.location)
        expect("own typing: inside a change, it is marked with that change",
               editor.changeCount == 3 && now().contains("really"), now())
        type("!", at: (editor.text as NSString).length)
        expect("own typing: at the end of a changed last line with no line end, marked with it",
               editor.changeCount == 3 && now().contains("end!"), now())
        // Deleted across an unchanged line and a change: marked until found again, then right again.
        let span = NSRange(location: (editor.text as NSString).range(of: "Second").location - 2, length: 0)
        textView.setSelectedRange(NSRange(location: span.location - 4, length: 6))
        textView.delete(nil)
        settle()
        type("y", at: 0)
        expect("own typing: after an edit over a change's edge, typing elsewhere is still not marked",
               !now().contains("+\"y\""), now())
        // Undo and redo of one's own typing are one's own too.
        textView.undoManager?.removeAllActions()
        let marks = now()
        type("zz", at: 0)
        textView.undoManager?.undo()
        settle()
        expect("own typing: undone, nothing new is marked", now() == marks, now())
        textView.undoManager?.redo()
        settle()
        expect("own typing: redone, nothing new is marked", !now().contains("zz"), now())
        // A whole new text from the host is not typing: it is compared with the baseline.
        editor.text = "# Plan\n\nFirst line.\n\nSecond line, rewritten by an agent.\n"
        settle()
        expect("own typing: a new text put in by the host is marked",
               editor.changeCount >= 1 && now().contains("rewritten"), now())
    }

    /// Moving the caret reveals the markers of its line, which changes some attributes of that line
    /// only. Compared with the text drawn from scratch with the caret at the same place.
    private static func attributesOnlyRevealed(_ editor: PlainEditorView, _ before: NSAttributedString, _ text: String) -> Bool {
        guard editor.text == text else { return false }
        let fresh = PlainEditorView(frame: editor.frame)
        fresh.text = text
        fresh.textView.arm(caret: editor.textView.selectedRange().location)
        return fresh.content.storage.isEqual(to: editor.content.storage)
    }

    /// The review: Put back and Keep act on each edit exactly as the diff found it, spaces and
    /// line ends included; two changes at one place keep the one chosen; Keep has an undo.
    private static func reviewCases() {
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 600))
        let marks = editor.changeMarks
        func putBackAll() {
            var steps = 0
            while !marks.hunks.isEmpty, steps < 20 {
                if marks.focusIndex == nil { marks.focus(0, activate: true) }
                marks.putBackFocused()
                for _ in 0..<40 where !marks.isCurrent { settle() }
                steps += 1
            }
        }
        for (name, old, new) in [("a checked task: Put back unchecks it", "- [ ] Ship\n", "- [x] Ship\n"),
                                 ("words added at the end of one line and the start of the next: Put back keeps the line end",
                                  "One two.\nThree four.\n", "One two, more.\nAlso Three four.\n"),
                                 ("a line removed and a word changed after it", "A line.\nShip on Monday.\n", "Send on Monday.\n"),
                                 ("a paragraph rewritten, a line added", "# Plan\n\nWe ship to ten people.\n", "# Plan\n\nWe ship to twenty people.\nThen we wait.\n")] {
            editor.text = new
            editor.baseline = old
            putBackAll()
            expect("review: \(name)", editor.text == old && marks.hunks.isEmpty, editor.text.debugDescription)
            editor.baseline = nil
            editor.text = new
            editor.baseline = old
            expect("review: \(name), no change in focus and no bar until asked", marks.focusIndex == nil && marks.card?.isHidden != false)
            var steps = 0
            while !marks.hunks.isEmpty, steps < 20 {
                if marks.focusIndex == nil { marks.focus(0, activate: true) }
                marks.keepFocused()
                steps += 1
            }
            expect("review: \(name), and Keep on each leaves the text, the baseline takes it", editor.text == new
                   && editor.baseline == new && marks.hunks.isEmpty, (editor.baseline ?? "nil").debugDescription)
            editor.baseline = nil
        }

        // Removing an added line leaves the note the user wrote on a line of its own.
        editor.text = "Intro.\nNew line.<!-- note: why -->\n# Next\n"
        editor.baseline = "Intro.\n# Next\n"
        putBackAll()
        expect("review: Remove on an added line with his note keeps the note on its own line, the heading after it intact",
               editor.text == "Intro.\n<!-- note: why -->\n# Next\n", editor.text.debugDescription)
        editor.baseline = nil

        // In a wide window, the bar sits right under the change's line, at the column's left, as
        // wide as the column, and the line after it moves down to make room.
        let wide = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 1400, height: 600))
        wide.text = "Intro.\n\nWe ship to twenty people.\n\nThe end.\n"
        wide.baseline = "Intro.\n\nWe ship to ten people.\n\nThe end.\n"
        settle()
        func top(of word: String) -> CGFloat {
            let at = (wide.text as NSString).range(of: word).location
            return wide.layoutManager.lineFragmentUsedRect(forGlyphAt: wide.layoutManager.glyphIndexForCharacter(at: at), effectiveRange: nil).minY
        }
        wide.layoutManager.ensureLayout(for: wide.container)
        let endBefore = top(of: "The end")
        expect("review: a wide window, the bar closed at first", wide.changeMarks.focusIndex == nil && wide.changeMarks.card == nil)
        wide.changeMarks.focus(0, activate: true)
        wide.layoutManager.ensureLayout(for: wide.container)
        wide.changeMarks.placeCard()
        let origin = wide.textView.textContainerOrigin
        let changed = (wide.text as NSString).range(of: "twenty").location
        let line = wide.layoutManager.lineFragmentUsedRect(forGlyphAt: wide.layoutManager.glyphIndexForCharacter(at: changed), effectiveRange: nil)
            .offsetBy(dx: origin.x, dy: origin.y)
        let left = origin.x + ConflictBoxes.columnLeft(wide.container)
        if let bar = wide.changeMarks.card?.frame {
            expect("review: a wide window, the bar right under the change's line at the column's left, no wider than what it holds",
                   bar.minY >= line.maxY && bar.minY - line.maxY < 20 && abs(bar.minX - left) <= 1
                    && bar.width > 200 && bar.width < ConflictBoxes.columnWidth(wide.container),
                   "bar \(bar) line \(line) left \(left)")
        } else {
            expect("review: a wide window, the bar shows once opened", false)
        }
        expect("review: the text after the change moves down to make room for the bar", top(of: "The end") - endBefore >= ChangeCard.height,
               "\(endBefore) → \(top(of: "The end"))")
        wide.changeMarks.close()
        wide.layoutManager.ensureLayout(for: wide.container)
        expect("review: closed, the bar and its room go", wide.changeMarks.card?.isHidden == true && top(of: "The end") == endBefore
               && wide.changeMarks.focusIndex == nil, "\(top(of: "The end"))")

        // The whole text removed: the bar at the top, at the column's left.
        wide.text = ""
        wide.baseline = "Old.\n"
        settle()
        wide.changeMarks.focus(0, activate: true)
        wide.changeMarks.placeCard()
        let emptied: NSRect = wide.changeMarks.card?.frame ?? .zero
        let atTop: Bool = abs(emptied.minX - left) <= 1 && emptied.minY >= 0 && emptied.minY < 60 && emptied.width > 0
        expect("review: the whole text removed, the bar at the top at the column's left", atTop, "\(emptied)")
        wide.baseline = nil

        // A changed row of a table wider than the column: the bar goes under the whole row.
        let cells = String(repeating: "cell ", count: 40)
        wide.text = "Intro.\n\n| a | b |\n|---|---|\n| \(cells)| changed |\n"
        wide.baseline = "Intro.\n\n| a | b |\n|---|---|\n| \(cells)| old |\n"
        settle()
        wide.changeMarks.focus(0, activate: true)
        wide.layoutManager.ensureLayout(for: wide.container)
        wide.changeMarks.placeCard()
        let row = (wide.text as NSString).range(of: "changed").location
        let rowRect = wide.layoutManager.lineFragmentUsedRect(forGlyphAt: wide.layoutManager.glyphIndexForCharacter(at: row), effectiveRange: nil)
            .offsetBy(dx: origin.x, dy: origin.y)
        expect("review: a changed table row, the bar under it at the column's left",
               (wide.changeMarks.card?.frame).map { $0.minY >= rowRect.maxY && abs($0.minX - left) <= 1 } == true,
               "\(String(describing: wide.changeMarks.card?.frame)) row \(rowRect)")
        wide.baseline = nil

        // The old words of a cell are in the bar: nothing in the row moves to make room for them.
        wide.text = "| Task | Who | When |\n|---|---|---|\n| Post | Ana | Friday |\n"
        wide.baseline = "| Task | Who | When |\n|---|---|---|\n| Post | Maxime | Friday |\n"
        settle()
        func cellX(_ word: String) -> CGFloat {
            let glyph = wide.layoutManager.glyphIndexForCharacter(at: (wide.text as NSString).range(of: word).location)
            return wide.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + wide.layoutManager.location(forGlyphAt: glyph).x
        }
        wide.layoutManager.ensureLayout(for: wide.container)
        let cellsBefore = [cellX("Ana"), cellX("Friday")]
        wide.changeMarks.focus(0, activate: true)
        wide.layoutManager.ensureLayout(for: wide.container)
        let cellsAfter = [cellX("Ana"), cellX("Friday")]
        expect("review: a changed table cell, its old word in the bar, the row still in its columns",
               wide.changeMarks.card?.old == "Maxime" && zip(cellsBefore, cellsAfter).allSatisfy { abs($0 - $1) < 1 },
               "\(wide.changeMarks.card?.old ?? "no bar") \(cellsBefore) → \(cellsAfter)")
        // In a narrow column the bar leaves out everything else before the old words.
        if let bar = wide.changeMarks.card {
            let shown = [600, 440, 380, 340, 290].map { column -> String in
                bar.setFrameSize(NSSize(width: bar.fit(column), height: ChangeCard.height))
                return bar.frame.width <= column ? bar.oldShown : "wider than \(column)"
            }
            expect("review: the old word of a cell whole in the bar down to a column of 290 pt", shown.allSatisfy { $0 == "Maxime" }, "\(shown)")
            bar.old = "0"
            bar.setFrameSize(NSSize(width: bar.fit(600), height: ChangeCard.height))
            expect("review: an old cell of one digit shows in the bar", bar.oldShown == "0", bar.oldShown)
        }

        // A row that wraps in a narrow window: its cells stay where they are as the bar opens and closes.
        do {
            let narrow = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 310, height: 600))
            narrow.text = "| Task | Who | When |\n|---|---|---|\n| Email to the list | Me | Thursday |\n| Social (post on X) | Ana | Before Friday |\n| Answer every reply | Me | Friday |\n\nThe end.\n"
            narrow.baseline = narrow.text.replacingOccurrences(of: "Ana", with: "Maxime").replacingOccurrences(of: "The end", with: "An end")
            settle()
            func cellPoints() -> [NSPoint] {
                narrow.layoutManager.ensureLayout(for: narrow.container)
                return ["Social", "Ana", "Before"].map { word in
                    let glyph = narrow.layoutManager.glyphIndexForCharacter(at: (narrow.text as NSString).range(of: word).location)
                    let line = narrow.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    return NSPoint(x: line.minX + narrow.layoutManager.location(forGlyphAt: glyph).x, y: line.minY)
                }
            }
            func same(_ a: [NSPoint], _ b: [NSPoint]) -> Bool { zip(a, b).allSatisfy { abs($0.x - $1.x) < 1 && abs($0.y - $1.y) < 1 } }
            let rest = cellPoints()
            narrow.changeMarks.focus(0, activate: true)
            let opened = cellPoints()
            narrow.changeMarks.keepFocused()
            let kept = cellPoints()
            narrow.changeMarks.close()
            let closed = cellPoints()
            expect("review: a row that wraps keeps its cells in their columns, the bar opened, kept and closed",
                   same(rest, opened) && same(rest, kept) && same(rest, closed), "\(rest) \(opened) \(kept) \(closed)")
            narrow.baseline = nil
        }
        wide.baseline = nil

        // Two changes at one place: the one chosen stays in focus.
        editor.text = "Send on Monday.\n"
        editor.baseline = "A line.\nShip on Monday.\n"
        let both = marks.hunks
        if both.count == 2, both[0].range.location == both[1].range.location {
            marks.focus(1, activate: true)
            expect("review: of two changes at one place, the second chosen is in focus", marks.focusIndex == 1)
            marks.keepFocused()
            expect("review: Keep keeps that one, the other stays", marks.hunks.count == 1 && marks.hunks[0].old == "A line.\n",
                   "\(marks.hunks)")
        } else {
            expect("review: setup, two changes at one place", false, "\(both)")
        }
        editor.baseline = nil

        // The whole text deleted, then put back by ⌘Z: the changes as before.
        editor.text = "# Plan\n\nWe ship to twenty people.\n\nAsk the whole team.\n"
        editor.baseline = "# Plan\n\nWe ship to ten people.\n\nAsk the team.\n"
        editor.textView.undoManager?.removeAllActions()
        let whole = NSRange(location: 0, length: (editor.text as NSString).length)
        if editor.textView.shouldChangeText(in: whole, replacementString: "") {
            editor.textView.textStorage?.replaceCharacters(in: whole, with: "")
            editor.textView.didChangeText()
        }
        for _ in 0..<40 where !marks.isCurrent { settle() }
        editor.textView.undoManager?.undo()
        for _ in 0..<40 where !marks.isCurrent { settle() }
        expect("review: the whole text deleted and undone: the same two changes, the baseline as it was",
               marks.hunks.count == 2 && editor.baseline == "# Plan\n\nWe ship to ten people.\n\nAsk the team.\n",
               "\(marks.hunks.count) \((editor.baseline ?? "nil").debugDescription)")
        editor.baseline = nil

        // Text the user pastes at the end, after lines the agent removed there, gets no change marks.
        editor.text = "Intro\n"
        editor.baseline = "Intro\nOld\n"
        editor.textView.setSelectedRange(NSRange(location: 6, length: 0))
        editor.textView.insertText("My draft\n", replacementRange: NSRange(location: 6, length: 0))
        for _ in 0..<40 where !marks.isCurrent { settle() }
        expect("review: typed at the end after lines removed there: only the removal is a change, Put back keeps his text",
               marks.hunks.count == 1 && marks.hunks[0].old == "Old\n" && marks.hunks[0].range.length == 0,
               "\(marks.hunks)")
        editor.textView.undoManager?.undo()
        for _ in 0..<40 where !marks.isCurrent { settle() }
        editor.textView.undoManager?.redo()
        for _ in 0..<40 where !marks.isCurrent { settle() }
        expect("review: that paste undone and redone: still his, only the removal is a change",
               editor.text == "Intro\nMy draft\n" && marks.hunks.count == 1 && marks.hunks[0].old == "Old\n" && marks.hunks[0].range.length == 0,
               "\(editor.text.debugDescription) \(marks.hunks)")
        editor.baseline = nil

        // Undo Keep.
        editor.text = "We ship to twenty people.\n"
        editor.baseline = "We ship to ten people.\n"
        marks.focus(0, activate: true)
        marks.keepFocused()
        let kept = marks.hunks.isEmpty && !marks.cardActive
        editor.textView.undoManager?.undo()
        expect("review: Keep, then its undo brings the change back, the text as it was",
               kept && marks.hunks.count == 1 && editor.baseline == "We ship to ten people.\n" && editor.text == "We ship to twenty people.\n",
               "\(kept) \(marks.hunks.count) \((editor.baseline ?? "nil").debugDescription)")
        editor.textView.undoManager?.redo()
        expect("review: and its redo keeps it again", marks.hunks.isEmpty && editor.baseline == editor.text)
        editor.baseline = nil
    }

    /// In Plain, the bytes a save would write: the same with marks as without.
    private static func savedBytes() {
        let data = Data("# Plan\n\nShip **today**.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".utf8)
        let document = Document()
        do { try document.load(data, name: "plan.md") } catch { return expect("a document loads", false) }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        editor.baseline = "# Plan\n\nShip tomorrow.\n"
        editor.layoutManager.ensureLayout(for: editor.container)
        if let rep = editor.textView.bitmapImageRepForCachingDisplay(in: editor.textView.bounds) {
            editor.textView.cacheDisplay(in: editor.textView.bounds, to: rep)
        }
        editor.nextChange(nil)
        _ = editor.changeMarks.showLabel(removal: 0)
        settle()
        expect("in Plain, marks leave the bytes a save writes as they were",
               editor.changeCount == 1 && document.bytesForSave() == data, "\(editor.changeCount) changes")
        editor.baseline = nil
        expect("and so does clearing them", document.bytesForSave() == data)
    }

    // MARK: Speed

    /// Under 100 KB, every line changed: pairing the lines is slow, and typing still never waits for it.
    private static func muchChanged() {
        let items = (1...190).map { n in
            "- Item \(n): the quarterly report needs a second look before it goes out, with the figures from the "
            + "finance team, the notes from the last review, and a short summary of what changed since the draft. "
            + "Owner \(n % 7), due in week \(n % 52), status pending review by the lead."
        }
        let old = items.joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "the quarterly report", with: "the annual statement")
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 800))
        editor.text = new
        editor.baseline = old
        let textView = editor.textView
        textView.setSelectedRange(NSRange(location: (new as NSString).length / 2, length: 0))
        var worst: UInt64 = 0
        var diff: Double = 0
        for _ in 0..<10 {
            textView.changeMarks?.mainTime = 0
            textView.insertText("x", replacementRange: textView.selectedRange())
            var waited = 0
            while editor.changeMarks.isCurrent == false, waited < 200 {
                settle(0.01)
                waited += 1
            }
            worst = max(worst, textView.changeMarks?.mainTime ?? 0)
            diff = max(diff, editor.changeMarks.lastDiffTime)
        }
        print(String(format: "SPEED: %d KB, every line changed: the diff %.0f ms off the main thread, the marks at most %.2f ms of it a key",
                     (new as NSString).length / 1000, diff, Double(worst) / 1_000_000))
        expect("Under 100 KB, every line changed: the diff runs off the main thread, typing does not wait for it",
               editor.changeMarks.isCurrent && editor.changeMarks.lastDiffOffMain && worst < 2_000_000 && editor.changeCount == 1,
               String(format: "%.2f ms, %d changes", Double(worst) / 1_000_000, editor.changeCount))
    }

    // MARK: Notes

    /// A note is never part of a change, whoever wrote it: the marks are found as if no note were
    /// there, and adding one, undoing or redoing it, moves nothing.
    private static func noteCases() {
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        let textView = editor.textView
        let old = "# Plan\n\nShip on Monday to ten people.\n\nOther line.\n"
        let new = "# Plan\n\nShip on Tuesday to ten people.\n\nOther line.\n"
        let marked = "[+\"Tuesday\" -\"Monday\"@16/7]"
        func marks() -> String { describe(editor.changeMarks.blocks, in: editor.text) }
        /// No tint over a note.
        func untinted() -> Bool {
            let tinted = editor.changeMarks.blocks.flatMap(\.added)
            return editor.content.styledNotes().allSatisfy { note in !tinted.contains { NSIntersectionRange($0, note.range).length > 0 } }
        }
        func note(_ text: String, after word: String) {
            let range = (editor.text as NSString).range(of: word)
            textView.setSelectedRange(range)
            guard let spot = textView.noteSpot() else { return expect("notes: a note can go after \(word)", false) }
            textView.insertNote(text, at: spot)
            settle()
        }
        editor.text = new
        editor.baseline = old
        textView.undoManager?.removeAllActions()
        expect("notes: setup, Tuesday for Monday", marks() == marked, marks())

        // The user's note on the changed word mentions the removed word, "Monday".
        note("why not Monday?", after: "Tuesday")
        let withNote = "# Plan\n\nShip on Tuesday<!-- note: \"Tuesday\": why not Monday? --> to ten people.\n\nOther line.\n"
        expect("notes: a note on a changed word is not part of the change, and Monday stays a red mark",
               editor.text == withNote && marks() == marked && editor.changeCount == 1 && untinted(), marks())
        textView.undoManager?.undo()
        settle()
        expect("notes: undoing it leaves the marks as they were", editor.text == new && marks() == marked && editor.changeCount == 1, marks())
        textView.undoManager?.redo()
        settle()
        expect("notes: redoing it too", editor.text == withNote && marks() == marked && editor.changeCount == 1 && untinted(), marks())
        expect("notes: the baseline gets no note in the change", editor.baseline?.contains("Ship on Monday to ten people.") == true,
               String(describing: editor.baseline))

        // Beside the change, on its line, and outside it.
        note("who?", after: "ten")
        expect("notes: a second note on the changed line, after it", marks() == marked && editor.changeCount == 1 && untinted(), marks())
        note("ok", after: "Other")
        expect("notes: a note outside every change", marks() == marked && editor.changeCount == 1 && untinted(), marks())
        textView.undoManager?.undo()
        textView.undoManager?.undo()
        settle()
        expect("notes: both undone, the marks are the same", editor.text == withNote && marks() == marked, marks())

        // Put back next to the note: Monday comes back, the note stays.
        guard let monday = editor.changeMarks.blocks.flatMap(\.removed).first(where: { $0.text == "Monday" }) else {
            return expect("notes: Monday has a red mark", false)
        }
        editor.changeMarks.putBack(monday)
        settle()
        expect("notes: put back next to a note restores the word and keeps the note",
               editor.text == "# Plan\n\nShip on Monday<!-- note: \"Tuesday\": why not Monday? --> to ten people.\n\nOther line.\n"
               && editor.changeCount == 0, "\(editor.changeCount) \(editor.text.debugDescription)")
        textView.undoManager?.undo()
        settle()
        expect("notes: undoing the put back brings the mark back", editor.text == withNote && marks() == marked, marks())

        // An agent's note: drawn as a note, with no tint and no change.
        editor.text = "# Plan\n\n<!-- note: an agent's note -->\nShip on Monday.<!-- note: and one inline -->\n"
        editor.baseline = "# Plan\n\nShip on Monday.\n"
        expect("notes: an agent's notes are no change", editor.changeCount == 0 && editor.content.styledNotes().count == 2,
               "\(editor.changeCount) changes, \(editor.content.notes.count) notes")
        editor.text = "# Plan\n\nShip on Monday.\n"
        editor.baseline = "# Plan\n\nShip on Monday.<!-- note: gone -->\n"
        expect("notes: a note taken out is no change either", editor.changeCount == 0)

        // A note inside text an agent rewrote stays when the old text is put back.
        editor.text = "Ship on Tuesday<!-- note: a -->and<!-- note: b --> Saturday.\n"
        editor.baseline = "Ship on Monday and Friday.\n"
        if let removal = editor.changeMarks.blocks.first?.removed.first { editor.changeMarks.putBack(removal) }
        settle()
        expect("notes: put back over a rewritten run keeps the notes inside, after it",
               editor.text == "Ship on Monday and Friday<!-- note: a --><!-- note: b -->.\n" && editor.changeCount == 0,
               "\(editor.changeCount) \(editor.text.debugDescription)")

        // When the agent removes code fences, a note the user leaves on that text goes inside the
        // fences in the baseline. It is code there and still does not count as a change.
        editor.text = "# Code\n\nalpha\nbeta\n\nEnd.\n"
        editor.baseline = "# Code\n\n```\nalpha\nbeta\n```\n\nEnd.\n"
        textView.undoManager?.removeAllActions()
        func unplaced() -> String { marks().replacingOccurrences(of: "@[0-9]+/", with: "@/", options: .regularExpression) }
        let unfenced = unplaced()
        expect("notes: setup, two fences taken away", editor.changeCount == 2, unfenced)
        note("why?", after: "beta")
        expect("notes: a note on what was code is no change", editor.changeCount == 2 && unplaced() == unfenced, marks())
        textView.undoManager?.undo()
        settle()
        textView.undoManager?.redo()
        settle()
        expect("notes: undone and redone, still none", editor.changeCount == 2 && unplaced() == unfenced
               && editor.text == "# Code\n\nalpha\nbeta<!-- note: \"beta\": why? -->\n\nEnd.\n", marks())

        // A `<!--` in inline code before a note does not take the note with it.
        editor.text = "Use `<!--` to open.\n\nShip on Tuesday to ten people.\n"
        editor.baseline = "Use `<!--` to open.\n\nShip on Monday to ten people.\n"
        note("why not Monday?", after: "Tuesday")
        expect("notes: a `<!--` in code before the note leaves Monday's red mark and no tint on the note",
               editor.changeCount == 1 && untinted() && editor.changeMarks.blocks.flatMap(\.removed).map(\.text) == ["Monday"], marks())

        // Not a note in code: there a comment is text, and changes as text.
        editor.text = "```\n<!-- note: in code, changed -->\n```\n"
        editor.baseline = "```\n<!-- note: in code -->\n```\n"
        expect("notes: a comment in code is text, and its change is marked", editor.changeCount == 1)
        editor.baseline = nil
    }

    // MARK: A large file

    /// About 650 KB: the diff runs off the main thread, and a key costs the main thread no more
    /// than without a baseline.
    private static func largeFile() {
        var lines: [String] = []
        var size = 0
        var n = 0
        while size < 650_000 {
            n += 1
            let line = n % 40 == 0 ? "## Section \(n)" : "Line \(n) of a long file, with **some** words and a [link](https://example.com/\(n))."
            lines.append(line)
            size += line.utf8.count + 1
        }
        let old = lines.joined(separator: "\n") + "\n"
        var edited = lines
        for index in stride(from: 100, to: edited.count, by: 1000) { edited[index] = edited[index].replacingOccurrences(of: "some", with: "other") }
        edited.insert("A paragraph an agent added.", at: edited.count / 2)
        edited.remove(at: edited.count - 50)
        let new = edited.joined(separator: "\n") + "\n"
        let expectedChanges = Array(stride(from: 100, to: lines.count, by: 1000)).count + 2

        /// The time a key takes on the main thread, on average, and the most the marks took of it
        /// on the turns of the run loop that follow, before the next key.
        func perKey(_ editor: PlainEditorView, keys: Int) -> (key: Double, marks: Double) {
            let textView = editor.textView
            textView.setSelectedRange(NSRange(location: (editor.text as NSString).length / 3, length: 0))
            var total: UInt64 = 0
            var marks: UInt64 = 0
            for _ in 0..<keys {
                textView.changeMarks?.mainTime = 0
                let start = DispatchTime.now().uptimeNanoseconds
                textView.insertText("x", replacementRange: textView.selectedRange())
                total += DispatchTime.now().uptimeNanoseconds - start
                settle(0.03)
                marks = max(marks, textView.changeMarks?.mainTime ?? 0)
            }
            return (Double(total) / Double(keys) / 1_000_000, Double(marks) / 1_000_000)
        }

        let plain = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 800))
        plain.text = new
        let without = perKey(plain, keys: 20)

        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 800))
        editor.text = new
        let setStart = DispatchTime.now().uptimeNanoseconds
        editor.baseline = old
        let setTime = Double(DispatchTime.now().uptimeNanoseconds - setStart) / 1_000_000
        var waited = 0
        while !editor.changeMarks.isCurrent, waited < 300 {
            settle(0.01)
            waited += 1
        }
        expect("650 KB: the changes are found off the main thread",
               editor.changeMarks.isCurrent && editor.changeMarks.lastDiffOffMain && editor.changeCount == expectedChanges,
               "\(editor.changeCount) changes, expected \(expectedChanges)")
        let diff = editor.changeMarks.lastDiffTime

        // Typing during the diff is accounted for when it finishes and gets no change marks.
        let pending = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 800))
        pending.text = new
        pending.baseline = old
        settle(0.002)
        let wasPending = !pending.changeMarks.isCurrent
        let spot = (pending.text as NSString).range(of: "Line 7 of").location
        pending.textView.setSelectedRange(NSRange(location: spot, length: 0))
        pending.textView.insertText("Mine ", replacementRange: pending.textView.selectedRange())
        var pendingWaited = 0
        while !pending.changeMarks.isCurrent, pendingWaited < 300 {
            settle(0.01)
            pendingWaited += 1
        }
        let typedMarked = pending.changeMarks.blocks.flatMap(\.added).contains { NSLocationInRange(spot, $0) }
        expect("650 KB: typing while the diff runs is not marked once it is done",
               wasPending && pending.changeMarks.isCurrent && !typedMarked && pending.changeCount == expectedChanges,
               "pending \(wasPending), \(pending.changeCount) changes, typed marked \(typedMarked)")

        let with = perKey(editor, keys: 20)
        var settled = 0
        while !editor.changeMarks.isCurrent, settled < 300 {
            settle(0.01)
            settled += 1
        }
        let typedDiff = editor.changeMarks.lastDiffTime
        print(String(format: "SPEED: %d KB, %d changes. Setting the baseline: %.1f ms on the main thread, then the diff %.1f ms off it. "
                     + "A key: %.2f ms with marks, %.2f ms without; the marks' own share on the main thread at most %.2f ms a key; "
                     + "the diff after a key %.1f ms off it",
                     (new as NSString).length / 1000, editor.changeCount, setTime, diff, with.key, without.key, with.marks, typedDiff))
        expect("650 KB: the marks take at most 2 ms of the main thread a key", with.marks <= 2,
               String(format: "%.2f ms", with.marks))
        expect("650 KB: typing outside the changes is not marked, once the diff is done", editor.changeMarks.isCurrent
               && editor.changeCount == expectedChanges, "\(editor.changeCount) changes")

        // The worst cases for a diff: every line moved, and nothing in common.
        func timed(_ new: String) -> (Double, Int) {
            let start = DispatchTime.now().uptimeNanoseconds
            let count = ChangeDiff.blocks(from: old, to: new).count
            return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, count)
        }
        var shuffled = lines
        var generator = SystemRandomNumberGenerator()
        shuffled.shuffle(using: &generator)
        let moved = timed(shuffled.joined(separator: "\n") + "\n")
        let other = timed(lines.map { $0.replacingOccurrences(of: "Line", with: "Row").replacingOccurrences(of: "words", with: "terms") }
            .joined(separator: "\n") + "\n")
        print(String(format: "SPEED: worst cases at 650 KB, off the main thread: every line moved %.0f ms (%d changes), "
                     + "every line changed %.0f ms (%d changes)", moved.0, moved.1, other.0, other.1))
        expect("650 KB: the worst cases take under a second", moved.0 < 1000 && other.0 < 1000)
    }

    /// The number of the line drawn at the top of the window.
    private static func lineAtTop(_ editor: PlainEditorView) -> Int {
        let view = editor.textView, clip = editor.contentView
        let y = view.convert(clip.bounds.origin, from: clip).y - view.textContainerOrigin.y + Theme.lineHeight / 2
        let glyph = editor.layoutManager.glyphIndex(for: NSPoint(x: Theme.textInset.width + 8, y: y), in: editor.container)
        let index = editor.layoutManager.characterIndexForGlyph(at: glyph)
        let before = (view.string as NSString).substring(to: min(index, (view.string as NSString).length))
        return before.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    // MARK: A scroll right after a merge

    /// Lines added above the window of a text of 640 KB, which is styled off the main thread: the
    /// line at the top is put back once it is styled, unless the user scrolled meanwhile (wheel,
    /// trackpad, Page Down). The scroll position the user chose is kept.
    private static func scrollAfterMerge() {
        let url = "(https://example.com/" + String(repeating: "a-long-path/", count: 40) + ")"
        let filler = String(repeating: "A line of filler text to make the file large enough. ", count: 2)
        let text = (1...5000).map { "Line \($0) of the plan. \(filler)" }.joined(separator: "\n") + "\n"

        func waitStyled(_ editor: PlainEditorView) {
            var waited = 0
            while !editor.content.isStyled, waited < 400 {
                settle(0.01)
                waited += 1
            }
            settle(0.1)
        }
        for scroll in ["none", "wheel", "Page Down", "⌘↓ with the caret at the end", "Jump to Selection"] {
            let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 600))
            // In a window never shown: a scroll view takes wheel events only in a window.
            let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = editor
            defer { window.close() }
            editor.text = text
            waitStyled(editor)
            editor.layoutManager.ensureLayout(for: editor.container)
            // Line 400 at the top.
            let start = (text as NSString).range(of: "Line 400 of").location
            // The caret where the key or the command leaves it in place.
            let caret = scroll.hasPrefix("⌘↓") ? (text as NSString).length
                : scroll == "Jump to Selection" ? (text as NSString).range(of: "Line 800 of").location : start
            editor.textView.setSelectedRange(NSRange(location: caret, length: 0))
            let fragment = editor.layoutManager.lineFragmentRect(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
            editor.contentView.scroll(to: NSPoint(x: 0, y: fragment.minY + editor.textView.textContainerOrigin.y))
            editor.reflectScrolledClipView(editor.contentView)
            let before = lineAtTop(editor)

            let added = "See [the agent's link]\(url).\nAnd a note. <!-- note: \(String(repeating: "a long note ", count: 30)) -->\n"
            let at = (text as NSString).range(of: "Line 6 of").location
            let applied = editor.apply([(NSRange(location: at, length: 0), added)], undoName: "Changes from Disk")
            let pending = !editor.content.isStyled
            let y = editor.contentView.bounds.origin.y
            switch scroll {
            case "wheel":
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -2000, wheel2: 0, wheel3: 0)
                    .flatMap { NSEvent(cgEvent: $0) }
                if let event { editor.scrollWheel(with: event) }
            case "Page Down":
                // What the key is bound to in a text view; a window never shown has no keyboard.
                editor.textView.doCommand(by: #selector(NSResponder.scrollPageDown(_:)))
            case "Jump to Selection":
                editor.textView.centerSelectionInVisibleArea(nil)
            case "none": break
            default:
                editor.textView.doCommand(by: #selector(NSResponder.moveToEndOfDocument(_:)))
            }
            // A wheel scrolls on a later turn of the run loop: the case is that of a scroll that
            // lands before the styles do.
            var turns = 0
            while editor.contentView.bounds.origin.y == y, !editor.content.isStyled, turns < 2000 {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
                turns += 1
            }
            let scrolledFirst = editor.contentView.bounds.origin.y != y && !editor.content.isStyled
            waitStyled(editor)
            let after = lineAtTop(editor)
            if scroll == "none" {
                expect("scroll after a merge, none: setup, merged unstyled with line 400 at the top", applied && pending && before == 400,
                       "applied \(applied), pending \(pending), line \(before) at the top")
                expect("scroll after a merge, none: once styled, line 400 is still at the top", after == 400 + 2, "line \(after)")
            } else {
                expect("scroll after a merge, \(scroll): setup, merged unstyled with line 400 at the top, scrolled before the styles land",
                       applied && pending && before == 400 && scrolledFirst,
                       "applied \(applied), pending \(pending), line \(before) at the top, scrolled first \(scrolledFirst)")
                // Put back, line 402 would be at the top again.
                expect("scroll after a merge, \(scroll): once styled, the window stays where he scrolled", after > 400 + 10, "line \(after)")
            }
        }
    }

    // MARK: Typing keeps the window still

    /// A text of 25 KB with tables, under the limit where it is styled at once, scrolled to its
    /// middle with the caret on screen: typing and adding a note move neither the window nor the
    /// line at its top. Laid out in pieces, the height of the text was a guess that changed with
    /// each key, and AppKit moved the window by a screen or more.
    private static func steadyWhileTyping() {
        let sample = """
            # Heading one

            A paragraph with **bold**, *italic* and `inline code`, and a [link](https://example.com/a/long/path).

            | Element | Shown as | Note |
            |---|---|---|
            | **Bold** cell | `code` cell | a longer cell that wraps onto a second line when the column is narrow |
            | Déjà vu | [link](https://example.com) | 👍 |

            - A list item with **bold**
              - A nested item that is long enough to wrap onto a second visual line in the window
            > A quote with `code`. <!-- note: an old note -->


            """
        var parts: [String] = []
        while parts.joined().utf16.count < 25_000 { parts.append(sample.replacingOccurrences(of: "Heading one", with: "Heading \(parts.count + 1)")) }
        let text = parts.joined()

        // As Plain opens a file: the document is read before its view is made.
        for way in ["opened", "set as the text"] {
            let document = Document()
            let editor: PlainEditorView
            if way == "opened" {
                guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return expect("steady: \(way): loads", false) }
                editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 600))
            } else {
                editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 600))
            }
            let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = editor
            defer { window.close() }
            if way != "opened" { editor.text = text }
            let textView = editor.textView
            settle(0.1)

            // The middle heading a third of the way down the window, the caret at its end.
            let heading = (text as NSString).range(of: "# Heading \(parts.count / 2)\n")
            let caret = NSMaxRange(heading) - 1
            let layout = editor.layoutManager
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: heading.location), effectiveRange: nil)
            editor.contentView.scroll(to: NSPoint(x: 0, y: line.minY + textView.textContainerOrigin.y - 200))
            editor.reflectScrolledClipView(editor.contentView)
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: caret, length: 0))
            /// What the window would draw now, as a shown window does after each key.
            func draw() {
                let visible = textView.visibleRect
                if let rep = textView.bitmapImageRepForCachingDisplay(in: visible) { textView.cacheDisplay(in: visible, to: rep) }
                settle(0.05)
            }
            draw()
            let origin = editor.contentView.bounds.origin.y, height = textView.frame.height, top = lineAtTop(editor)

            func steady(_ step: String) {
                draw()
                let movedBy = editor.contentView.bounds.origin.y - origin, grewBy = textView.frame.height - height
                expect("steady: \(way), \(step): the window and the line at its top stay",
                       abs(movedBy) <= Theme.lineHeight && abs(grewBy) <= Theme.lineHeight && lineAtTop(editor) == top,
                       "moved \(Int(movedBy)) pt, height \(Int(height)) → \(Int(textView.frame.height)), line \(top) → \(lineAtTop(editor)) at the top")
            }
            for key in ["a", "b", "c"] {
                textView.insertText(key, replacementRange: textView.selectedRange())
                steady("typed \(key)")
            }
            guard let spot = textView.noteSpot() else { return expect("steady: \(way): a note can go at the caret", false) }
            textView.insertNote("why here?", at: spot)
            steady("a note added")
            // The caret put inside the note's comment, which is not drawn: it goes next to its mark,
            // and what is typed then leaves the note whole.
            let inNote = (textView.string as NSString).range(of: "why here?", options: .backwards)
            textView.setSelectedRange(NSRange(location: inNote.location + 3, length: 0))
            steady("the caret next to the note")
            for key in ["d", "e"] {
                textView.insertText(key, replacementRange: textView.selectedRange())
                steady("typed \(key) next to the note")
            }
            let typed = (textView.string as NSString).substring(with: NSRange(location: max(0, inNote.location - 14), length: inNote.length + 24))
            expect("steady: \(way): the keys went next to the note, not into it",
                   typed.contains("<!-- note: why here? -->de") || typed.contains("de<!-- note: why here? -->"), typed.debugDescription)
        }
    }
}
