import AppKit
import PlainKit

/// Notes the agent can read, `<!-- note: … -->`. No window.
extension StyleChecks {
    static func notes() {
        // Drawn: a mark in place of the comment, wherever the caret is.
        func expectLine(_ name: String, _ text: String, caret: Int? = nil, line: Int = 1, yaml: Bool = false,
                        visible: String, runs expected: String) {
            let lines = drawn(text, caret: caret, yaml: yaml)
            guard line <= lines.count else { return record(name, false, "no line \(line), or the text changed") }
            let got = lines[line - 1]
            record(name, got.visible == visible && runs(got) == expected,
                   "visible \(got.visible.debugDescription) runs \(runs(got))")
        }
        expectLine("note: in a paragraph, a mark in place of the comment", "a b<!-- note: x y --> c\n",
                   visible: "a b✎ c", runs: "plain:a b¦note:✎¦plain: c")
        expectLine("note: on the caret's line, away from it, the mark", "a b<!-- note: x y --> c\n", caret: 1,
                   visible: "a b✎ c", runs: "plain:a b¦note:✎¦plain: c")
        for caret in [3, 21] {
            expectLine("note: the caret next to it, at \(caret), the mark still", "a b<!-- note: x y --> c\n", caret: caret,
                       visible: "a b✎ c", runs: "plain:a b¦note:✎¦plain: c")
        }
        expectLine("note: on its own line, the mark alone", "a\n\n<!-- note: x -->\n\nb\n", line: 3, visible: "✎", runs: "note:✎")
        expectLine("note: on its own line, the caret there, the mark still", "a\n\n<!-- note: x -->\n\nb\n", caret: 3, line: 3,
                   visible: "✎", runs: "note:✎")
        expectLine("note: in a heading", "# Title <!-- note: x -->\n", visible: "Title ✎", runs: "bold+21pt:Title ¦note:✎")
        expectLine("note: in a list item", "- item <!-- note: x -->\n", visible: "• item ✎", runs: "bullet:•¦plain: item ¦note:✎")
        expectLine("note: the tight form", "a <!--note:x--> b\n", visible: "a ✎ b", runs: "plain:a ¦note:✎¦plain: b")
        expectLine("note: in inline code, text", "`<!-- note: x -->`\n", visible: "<!-- note: x -->", runs: "background:<!-- note: x -->")
        expectLine("note: in a code block, text", "```\n<!-- note: x -->\n```\n", line: 2,
                   visible: "<!-- note: x -->", runs: "codeblock:<!-- note: x -->")
        expectLine("note: in front matter, text", "---\nt: <!-- note: x -->\n---\n", line: 2,
                   visible: "t: <!-- note: x -->", runs: "dim:t: <!-- note: x -->")
        expectLine("note: in YAML, text", "k: <!-- note: x -->\n", yaml: true, visible: "k: <!-- note: x -->", runs: "plain:k: <!-- note: x -->")
        expectLine("note: another comment shown as typed", "a <!-- x --> b\n", visible: "a <!-- x --> b", runs: "plain:a <!-- x --> b")
        expectLine("note: a comment block shown as typed", "<!-- todo -->\n", visible: "<!-- todo -->", runs: "plain:<!-- todo -->")
        expectLine("note: a note over two lines is text", "<!-- note: a\nb -->\n", visible: "<!-- note: a", runs: "plain:<!-- note: a")
        expectLine("note: inside another comment is text", "<!-- a <!-- note: x -->\n",
                   visible: "<!-- a <!-- note: x -->", runs: "plain:<!-- a <!-- note: x -->")
        expectLine("note: 'Note:' is not a note", "a <!-- Note: x --> b\n", visible: "a <!-- Note: x --> b", runs: "plain:a <!-- Note: x --> b")

        let found = Styler.style("a<!-- note:  one  -->\n\n<!-- note: two -->\n<!-- not -->\n")
        record("note: the styler lists each note with its text", found.notes.map(\.text) == ["one", "two"]
                   && found.notes.first?.range == NSRange(location: 1, length: 20), "\(found.notes)")
        record("note: a heading's title in the outline leaves its note out",
               Styler.style("# Title <!-- note: x -->\n").headings.first?.title == "Title", "")

        // A note in a cell keeps the columns lined up: its mark has its room in the width.
        let table = "| a | b |\n|---|---|\n| cell <!-- note: x --> | y |\n| longer cell | z |\n"
        let rows = drawn(table).filter { !$0.edges.isEmpty && !$0.visible.isEmpty }
        let lined = rows.count == 3 && Set(rows.map { $0.edges.map { ($0 * 10).rounded() } }).count == 1
        record("note: a note in a table cell keeps the columns lined up", lined, rows.map { "\($0.edges)" }.joined(separator: " / "))

        // Where Add Note puts a note. ‸ is the caret, « » a selection. nil: nowhere.
        func editor(_ marked: String, yaml: Bool = false) -> PlainEditorView {
            var text = marked
            var selection = NSRange(location: 0, length: 0)
            if let caret = text.range(of: "‸") {
                selection.location = (text[..<caret.lowerBound] as Substring).utf16.count
                text.removeSubrange(caret)
            } else if let open = text.range(of: "«") {
                selection.location = (text[..<open.lowerBound] as Substring).utf16.count
                text.removeSubrange(open)
                let close = text.range(of: "»")!
                selection.length = (text[..<close.lowerBound] as Substring).utf16.count - selection.location
                text.removeSubrange(close)
            }
            let view = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            view.mode = yaml ? .yaml : .markdown
            view.text = text
            view.textView.arm(caret: selection.location)
            view.textView.setSelectedRange(selection)
            return view
        }
        func copy(_ source: String, _ expected: String, yaml: Bool = false) {
            let view = editor(source, yaml: yaml)
            let before = view.text
            let got = view.textView.textWithoutNotes()
            record("Copy Without Notes: \(source.debugDescription)", got == expected && view.text == before, got)
        }
        let header = "---\r\ntitle: <!-- note: example -->\r\n---\r\n"
        let example = "`<!-- note: example -->`\r\n"
        copy(header + "A<!--note:one-->\r\n<!-- note: two -->\r\n" + example, header + "A\r\n" + example)
        copy("A<!-- note: pri«vate --> B<!-- note: se»cret --> C", " B")
        copy("k: <!-- note: text -->", "k: <!-- note: text -->", yaml: true)
        func add(_ name: String, _ marked: String, _ expected: String?, yaml: Bool = false) {
            let view = editor(marked, yaml: yaml)
            guard let spot = view.textView.noteSpot() else {
                return record("add note: " + name, expected == nil, "refused")
            }
            view.textView.insertNote("hi", at: spot)
            let caret = view.textView.selectedRange()
            let after = NSMaxRange((view.text as NSString).range(of: "hi -->"))
            record("add note: " + name, view.text == expected && caret == NSRange(location: after, length: 0),
                   "\(view.text.debugDescription), caret \(caret.location)")
        }
        add("at the caret", "a b‸ c\n", "a b<!-- note: hi --> c\n")
        add("after the selection", "«word» rest\n", "word<!-- note: \"word\": hi --> rest\n")
        add("a selection that ends with a line break: at the end of its line", "«line\n»next\n", "line<!-- note: \"line\": hi -->\nnext\n")
        add("a selection that ends with CRLF: before it", "«line\r\n»next\r\n", "line<!-- note: \"line\": hi -->\r\nnext\r\n")
        add("at the start of a line: at its end", "‸Hello world\n", "Hello world<!-- note: hi -->\n")
        add("after a list marker: at the end of the line", "- ‸item\n", "- item<!-- note: hi -->\n")
        add("after a task box: at the end of the line", "- [ ] ‸task\n", "- [ ] task<!-- note: hi -->\n")
        add("on an empty line", "a\n\n‸\n\nb\n", "a\n\n<!-- note: hi -->\n\nb\n")
        add("at the end of the text", "a‸", "a<!-- note: hi -->")
        add("inside a note: after it", "a<!-- no‸te: x -->b\n", "a<!-- note: x --><!-- note: hi -->b\n")
        add("in inline code: refused", "a `co‸de` b\n", nil)
        add("words in inline code selected: after it", "a `«co»de` b\n", "a `code`<!-- note: \"co\": hi --> b\n")
        add("all the words of inline code: after it", "a ``«code»`` b\n", "a ``code``<!-- note: \"code\": hi --> b\n")
        add("after inline code: there", "a «`code`» b\n", "a `code`<!-- note: \"`code`\": hi --> b\n")
        add("up to inline code, not in it", "a« »`code` b\n", "a <!-- note: hi -->`code` b\n")
        add("a selection that ends with an empty line: at the end of its text", "a «line\n\n»next\n", "a line<!-- note: \"line\": hi -->\n\nnext\n")
        add("across another note: named by the words around it", "«We ship<!-- note: \"ship\": deploy --> on Friday» now\n",
            "We ship<!-- note: \"ship\": deploy --> on Friday<!-- note: \"We ship … on Friday\": hi --> now\n")
        add("in indented code: refused", "a\n\n    co‸de\n", nil)
        add("three lines of a paragraph, not whole: after the selection", "a\n«b\nc»\nd\n", "a\nb\nc<!-- note: \"b … c\": hi -->\nd\n")
        add("in front matter: refused", "---\nt: ‸x\n---\nbody\n", nil)
        add("in YAML: refused", "k: ‸v\n", nil, yaml: true)

        // In a table, the note goes in the cell where it is made, never outside its pipes.
        let rule = "|---|---|\n"
        func addInCell(_ name: String, _ marked: String, _ expected: String, _ typed: String = "hi") {
            let view = editor(marked)
            let rows = view.content.tables.first?.rows.map(\.pipes.count)
            guard let place = view.textView.noteSpot() else { return record("cell note: " + name, false, "refused") }
            view.textView.insertNote(typed, at: place)
            let notes = view.content.styledNotes()
            let caret = view.textView.selectedRange().location
            record("cell note: " + name, view.text == expected && view.content.tables.first?.rows.map(\.pipes.count) == rows
                       && notes.contains { $0.said == typed && NSMaxRange($0.range) == caret && $0.block == nil },
                   "\(view.text.debugDescription), caret \(caret), notes \(notes)")
        }
        addInCell("at the caret", "| a | b |\n\(rule)| one t‸wo | d |\n", "| a | b |\n\(rule)| one t<!-- note: hi -->wo | d |\n")
        addInCell("after the selection", "| a | b |\n\(rule)| «one» two | d |\n", "| a | b |\n\(rule)| one<!-- note: \"one\": hi --> two | d |\n")
        addInCell("at the start of a cell: at the end of its text", "| a | b |\n\(rule)| ‸one two | d |\n",
                  "| a | b |\n\(rule)| one two<!-- note: hi --> | d |\n")
        addInCell("before the row's first pipe: in the first cell", "| a | b |\n\(rule)‸| one | d |\n",
                  "| a | b |\n\(rule)| one<!-- note: hi --> | d |\n")
        addInCell("after the row's last pipe: in the last cell", "| a | b |\n\(rule)| one | d |‸\n",
                  "| a | b |\n\(rule)| one | d<!-- note: hi --> |\n")
        addInCell("in an empty cell", "| a | b |\n\(rule)| one | ‸ |\n", "| a | b |\n\(rule)| one | <!-- note: hi --> |\n")
        addInCell("in the header row", "| a | b‸ |\n\(rule)| c | d |\n", "| a | b<!-- note: hi --> |\n\(rule)| c | d |\n")
        addInCell("a row selected with its line break: in its last cell", "| a | b |\n\(rule)«| c | d |\n»| e | f |\n",
                  "| a | b |\n\(rule)| c | d<!-- note: \"c \\| d\": hi --> |\n| e | f |\n")
        addInCell("two cells selected: in the second", "| a | b |\n\(rule)| «c | d» |\n",
                  "| a | b |\n\(rule)| c | d<!-- note: \"c \\| d\": hi --> |\n")
        addInCell("from the text above to a cell: in that cell", "«x\n\n| a | b |\n\(rule)| c» | d |\n",
                  "x\n\n| a | b |\n\(rule)| c<!-- note: \"x … \\| c\": hi --> | d |\n")
        addInCell("in inline code: after it", "| a | b |\n\(rule)| do `co‸de` now | d |\n",
                  "| a | b |\n\(rule)| do `code`<!-- note: hi --> now | d |\n")
        addInCell("inline code selected without its last backtick: after it", "| a | b |\n\(rule)| `«code»` | d |\n",
                  "| a | b |\n\(rule)| `code`<!-- note: \"code\": hi --> | d |\n")
        addInCell("after an escaped pipe", "| a | b |\n\(rule)| x \\‸| y | d |\n", "| a | b |\n\(rule)| x \\|<!-- note: hi --> y | d |\n")
        addInCell("after a path that ends with a backslash", "| a | b |\n\(rule)| C:\\x\\‸ | d |\n",
                  "| a | b |\n\(rule)| C:\\x\\ <!-- note: hi -->| d |\n")
        addInCell("inside a note: after it", "| a | b |\n\(rule)| c<!-- no‸te: x --> | d |\n",
                  "| a | b |\n\(rule)| c<!-- note: x --><!-- note: hi --> | d |\n")
        addInCell("no pipes around the row, with CRLF", "a | b\r\n---|---\r\n‸c | d\r\n", "a | b\r\n---|---\r\nc<!-- note: hi --> | d\r\n")
        addInCell("in a quote", "> | a | b |\n> \(rule)> | c‸ | d |\n", "> | a | b |\n> \(rule)> | c<!-- note: hi --> | d |\n")
        addInCell("a typed | written \\|, shown as typed", "| a | b |\n\(rule)| c‸ | d |\n",
                  "| a | b |\n\(rule)| c<!-- note: x \\| y \\\\\\| z --> | d |\n", "x | y \\| z")
        addInCell("a typed | after a cell that holds one", "| a | b |\n\(rule)| `p \\| q`‸ | d |\n",
                  "| a | b |\n\(rule)| `p \\| q`<!-- note: x \\| y --> | d |\n", "x | y")

        // Edit Note in a cell: the same text changes nothing, a typed `|` is written `\\|`.
        let piped = Styler.style("| a | b |\n\(rule)| c <!-- note: x \\| y --> | d |\n").notes.first
        record("cell note: edited, its | still written \\|, and nothing typed changes nothing",
               piped?.said == "x | y" && piped.map { NoteEdit.replacement($0, typed: "x | y", selection: NSRange()) == nil
                   && NoteEdit.replacement($0, typed: "x | z", selection: NSRange())?.text == "<!-- note: x \\| z -->" } == true, "\(String(describing: piped))")

        // The words a note names are the ones on its tint, and no part of what it says.
        func noted(_ name: String, _ text: String, _ words: String?, said: String, note: Int = 0) {
            let map = Styler.style(text), notes = map.notes
            guard notes.indices.contains(note) else { return record("noted words: " + name, false, "no note") }
            let got = notes[note].words.map { (text as NSString).substring(with: $0) }
            let tinted = map.styles.indices.filter { map.styles[$0] & Style.noted.rawValue != 0 }
            let all = notes.compactMap(\.words).flatMap { Array($0.location..<NSMaxRange($0)) }
            record("noted words: " + name, got == words && notes[note].said == said && Set(tinted) == Set(all), "\(String(describing: got)), says \(notes[note].said)")
        }
        noted("before it", "We ship on Friday<!-- note: \"Friday\": Monday -->.\n", "Friday", said: "Monday")
        noted("the last of two", "Friday, or Friday<!-- note: \"Friday\": x -->\n", "Friday", said: "x")
        noted("around another note", "We ship<!-- note: x --> on Friday<!-- note: \"We ship … on Friday\": y -->\n", "We ship<!-- note: x --> on Friday", said: "y", note: 1)
        noted("not in another note", "a<!-- note: \"a\": a --><!-- note: \"a\": b -->\n", "a", said: "b", note: 1)
        noted("across bold and code", "a **b `c` d**<!-- note: \"b `c` d\": x --> e\n", "b `c` d", said: "x")
        noted("holding a quote and a colon", "\"a\": b<!-- note: \"\"a\": b\": x -->\n", "\"a\": b", said: "x")
        noted("a long passage, by its ends", "In one two three four five six<!-- note: \"one two … five six\": x -->\n", "one two three four five six", said: "x")
        noted("lines below it", "<!-- note: \"one … two\": x -->\none\n\nand two\n", "one\n\nand two", said: "x")
        noted("in a cell", "| a |\n|---|\n| c \\| d<!-- note: \"c \\\\\\| d\": x --> |\n", "c \\| d", said: "x")
        noted("words that are not there any more", "We ship<!-- note: \"Friday\": Monday -->.\n", nil, said: "\"Friday\": Monday")
        noted("not on another line", "Friday\nWe ship<!-- note: \"Friday\": Monday -->.\n", nil, said: "\"Friday\": Monday")
        noted("a note without any", "We ship on Friday<!-- note: Monday -->.\n", nil, said: "Monday")
        let onWords = Styler.style("c | d<!-- note: \"d\": x -->\n").notes.first
        record("noted words: an edit keeps them", onWords.flatMap { NoteEdit.replacement($0, typed: "y", selection: NSRange())?.text } == "<!-- note: \"d\": y -->"
                   && onWords.map { NoteEdit.replacement($0, typed: "x", selection: NSRange()) == nil } == true, "\(String(describing: onWords))")

        // Whatever is selected, the words named are those, and the text around is as it was.
        let page = "One **two** three.\nFour -- five.\n\n- six\n- seven `eight`\n\n| a | b |\n\(rule)| c \\| d | e |\n\nA last \"line\": it is.\n"
        let pageMap = Styler.style(page), units = page as NSString
        var wrong: [String] = [], made = 0
        for from in 0..<units.length {
            for to in (from + 1)...units.length {
                let selection = NSRange(from..<to)
                // Not up to the half of a list's `- `: a note there is not read as one.
                if units.character(at: to - 1) == 45, to > 1, units.character(at: to - 2) == 10 { continue }
                guard let place = NoteEdit.place(selection: selection, text: units, notes: [], codeBlocks: [], tables: pageMap.tables, styles: pageMap.styles, body: 0),
                      let words = place.words else { continue }
                let change = NoteEdit.insertion("hi", at: place, source: units, selection: selection)
                let text = units.replacingCharacters(in: change.range, with: change.text)
                made += 1
                let note = Styler.style(text).notes.first, cut = CharacterSet(charactersIn: " \n|")
                let marked = note?.words.map { (text as NSString).substring(with: $0).trimmingCharacters(in: cut) } ?? ""
                let selected = units.substring(with: selection).trimmingCharacters(in: cut)
                // In a table, the note is in the cell where the selection ends, before the end of what is selected.
                // Over several lines, first words of a letter or two that come again are the nearer ones.
                let again = words.contains(NoteEdit.gap) && selected.hasSuffix(marked)
                if note?.said != "hi" || marked.isEmpty || !(marked == selected || again || place.inCell && selected.hasPrefix(marked)) {
                    wrong.append("\(selected.debugDescription) as \(words.debugDescription): \(marked.debugDescription)")
                }
            }
        }
        record("noted words: every selection of a page is named, and found again", wrong.isEmpty && made > 3000,
               "\(wrong.count) of \(made): " + wrong.prefix(4).joined(separator: " / "))
        let many = Styler.style(String(repeating: "\":", count: 5000) + "<!-- note: " + String(repeating: "\":", count: 5000) + " -->\n")
        record("noted words: thousands of quotes are read at once", many.notes.count == 1, "")

        // A file can hold thousands of backslashes in a row: read at once, not for seconds.
        let run = String(repeating: "\\", count: 3000)
        let began = Date()
        let slashes = Styler.style("| a | b |\n\(rule)| c <!-- note: \(run)x --> | d |\n").notes.first
        let took = Date().timeIntervalSince(began)
        record("cell note: 3,000 backslashes are read at once", slashes?.said == run + "x" && took < 0.5, String(format: "%.0f ms", took * 1000))
        let pipes = String(repeating: "\\|", count: 6400)
        let started = Date()
        let typed = editor("| a | b |\n\(rule)| c <!-- note: \(pipes)x --> | d‸ |\n").content.notes.first
        let spent = Date().timeIntervalSince(started)
        record("cell note: 6,400 escaped pipes are read and laid out at once", typed?.said == String(repeating: "|", count: 6400) + "x" && spent < 1,
               String(format: "%.0f ms", spent * 1000))

        // In a cell the note stays its mark with the caret at it: columns move by the mark's room at
        // most, and the caret, typing and ⌫ take the mark as one character.
        let noted = "<!-- note: a note much longer than its column, which it must not widen -->"
        func edges(_ view: PlainEditorView) -> [CGFloat] {
            view.layoutManager.ensureLayout(for: view.container)
            return (view.content.tables.first?.rows ?? []).flatMap(\.pipes).map {
                view.layoutManager.boundingRect(forGlyphRange: NSRange(location: view.layoutManager.glyphIndexForCharacter(at: $0), length: 1), in: view.container).minX
            }
        }
        for (name, marked) in [("caret in a word", "| a | b |\n\(rule)| one t‸wo | d |\n"),
                               ("caret after a word", "| a | b |\n\(rule)| one two‸ | d |\n| three | e |\n"),
                               ("text selected", "| a | b |\n\(rule)| one | «two» |\n")] {
            let view = editor(marked)
            let before = edges(view)
            guard let place = view.textView.noteSpot() else { record("cell note: columns, " + name, false, "refused"); continue }
            view.textView.insertNote("a note much longer than its column, which it must not widen", at: place)
            view.content.restyleNow()
            func moved() -> CGFloat { zip(before, edges(view)).map { abs($0 - $1) }.max() ?? .infinity }
            let after = moved(), marks = view.textView.noteMarks.visibleMarks().count
            view.textView.setSelectedRange(NSRange(location: 0, length: 0))
            let away = moved()
            view.textView.setSelectedRange((view.text as NSString).range(of: noted))
            let selected = moved()
            record("cell note: after Return it is its mark, the columns move by no more than the mark, " + name,
                   max(after, away, selected) <= Notes.markRoom + 0.5 && marks == 1 && before.count == edges(view).count,
                   "after Return \(after), caret away \(away), note selected \(selected), marks \(marks)")
        }
        let cell = "| a | b |\n\(rule)| one\(noted) two | d |\n"
        let start = (cell as NSString).range(of: noted).location, end = start + noted.utf16.count
        func atNote(_ name: String, from location: Int, length: Int = 0, _ act: (EditorTextView) -> Void, text: String = cell, selection: NSRange) {
            let view = editor("‸" + cell)
            view.textView.setSelectedRange(NSRange(location: location, length: length))
            act(view.textView)
            view.content.restyleNow()
            record("cell note: " + name, view.text == text && view.textView.selectedRange() == selection,
                   "\(view.text.debugDescription), selection \(view.textView.selectedRange()), note \(start)..<\(end)")
        }
        func replaced(_ range: Range<Int>, _ with: String) -> String { (cell as NSString).replacingCharacters(in: NSRange(range), with: with) }
        func at(_ location: Int, _ length: Int = 0) -> NSRange { NSRange(location: location, length: length) }
        atNote("→ steps over the mark", from: start, { $0.moveRight(nil) }, selection: at(end))
        atNote("← steps over the mark", from: end, { $0.moveLeft(nil) }, selection: at(start))
        atNote("⌥→ ends after the mark", from: start, { $0.moveWordRight(nil) }, selection: at(end))
        atNote("⌥← ends before the mark", from: end, { $0.moveWordLeft(nil) }, selection: at(start))
        atNote("⇧→ selects the mark", from: start, { $0.moveRightAndModifySelection(nil) }, selection: at(start, end - start))
        atNote("⇧→ then ⇧← selects nothing", from: start, { $0.moveRightAndModifySelection(nil); $0.moveLeftAndModifySelection(nil) }, selection: at(start))
        atNote("words of the note found: the mark is selected", from: 0, { $0.setSelectedRange(at(start + 12, 4)) }, selection: at(start, end - start))
        atNote("typing just before the mark", from: start, { $0.insertText("x", replacementRange: at(NSNotFound)) }, text: replaced(start..<start, "x"), selection: at(start + 1))
        atNote("typing just after the mark", from: end, { $0.insertText("x", replacementRange: at(NSNotFound)) }, text: replaced(end..<end, "x"), selection: at(end + 1))
        atNote("⌫ just after the mark takes the note out", from: end, { $0.deleteBackward(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("⌦ just before the mark takes the note out", from: start, { $0.deleteForward(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("⌥⌫ just after the mark takes the note out", from: end, { $0.deleteWordBackward(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("⌥⌦ just before the mark takes the note out", from: start, { $0.deleteWordForward(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("⌫ just before the mark takes one letter", from: start, { $0.deleteBackward(nil) }, text: replaced(start - 1..<start, ""), selection: at(start - 1))
        atNote("Delete Note with the caret after the mark", from: end, { $0.deleteNote(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("Delete Note with the caret before the mark", from: start, { $0.deleteNote(nil) }, text: replaced(start..<end, ""), selection: at(start))
        atNote("Next Note goes to the mark", from: 0, { $0.nextNote(nil) }, selection: at(start))
        atNote("Previous Note goes to the mark", from: end, { $0.previousNote(nil) }, selection: at(start))

        // The field opens at the end of the selection, in a wrapped table and a code block too.
        let wide = String(repeating: "one long cell that wraps ", count: 12)
        for (name, marked) in [("wrapped, compact cell", "|a|b|\n|-|-|\n|\(wide)|\(wide)«last»|\n"),
                               ("wrapped cell", "| a | b |\n\(rule)| \(wide)«last» | \(wide) |\n"),
                               ("code block", "```\none\n«two»\n```\n")] {
            let view = editor(marked)
            view.layoutManager.ensureLayout(for: view.container)
            let end = NSMaxRange(view.textView.selectedRange())
            let last = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: view.layoutManager.glyphIndexForCharacter(at: end - 1), length: 1), in: view.container)
                .offsetBy(dx: view.textView.textContainerOrigin.x, dy: view.textView.textContainerOrigin.y)
            let at = view.textView.noteAnchor()
            record("add note: the field opens at the end of the selection, " + name,
                   abs(at.minX - last.maxX) < 1 && abs(at.minY - last.minY) < Theme.lineHeight / 2 && at.height < 2 * Theme.lineHeight, "\(at), selected text ends \(last)")
        }

        // In a code block, on whole blocks or on a whole table, the note goes on its own
        // line above the block, the selection staying on what it was on.
        func addAbove(_ name: String, _ marked: String, _ expected: String) {
            let view = editor(marked)
            let before = view.textView.selectedRange()
            guard let place = view.textView.noteSpot(), place.lead != nil else {
                return record("block note: " + name, false, "no note above a block: \(String(describing: view.textView.noteSpot()))")
            }
            view.textView.insertNote("hi", at: place)
            let line = NSMaxRange((view.text as NSString).lineRange(for: (view.text as NSString).range(of: "<!-- note:")))
            let shifted = NSRange(location: before.location + line - place.spot, length: before.length)
            record("block note: " + name, view.text == expected && view.textView.selectedRange() == shifted,
                   "\(view.text.debugDescription), selection \(view.textView.selectedRange()) for \(shifted)")
        }
        addAbove("the caret in a code block: on the whole block, above its fence", "a\n\n```swift\nlet x‸ = 1\n```\n",
                 "a\n\n<!-- note: hi -->\n```swift\nlet x = 1\n```\n")
        addAbove("the caret on a fence line: above it", "```‸\ncode\n```\n", "<!-- note: hi -->\n```\ncode\n```\n")
        addAbove("lines 2 to 3 selected: named", "```\none\nt«wo\nthr»ee\nfour\n```\n",
                 "<!-- note: lines 2-3: hi -->\n```\none\ntwo\nthree\nfour\n```\n")
        addAbove("one line selected with its line break: line 2", "```\none\n«two\n»three\n```\n",
                 "<!-- note: line 2: hi -->\n```\none\ntwo\nthree\n```\n")
        addAbove("from the fence to the closing fence: on the whole block", "«```\none\ntwo\n```»\n",
                 "<!-- note: hi -->\n```\none\ntwo\n```\n")
        addAbove("from the fence to line 1: line 1", "«```\non»e\ntwo\n```\n", "<!-- note: line 1: hi -->\n```\none\ntwo\n```\n")
        addAbove("past the block's end: on the whole block", "```\non«e\n```\n\nnext»\n",
                 "<!-- note: hi -->\n```\none\n```\n\nnext\n")
        addAbove("in a quote: the note in the quote", "> ```\n> co‸de\n> ```\n", "> <!-- note: hi -->\n> ```\n> code\n> ```\n")
        addAbove("in a list item: with its indent", "- item\n\n  ```\n  co‸de\n  ```\n",
                 "- item\n\n  <!-- note: hi -->\n  ```\n  code\n  ```\n")
        addAbove("with CRLF: its line ended so", "```\r\nco‸de\r\n```\r\n", "<!-- note: hi -->\r\n```\r\ncode\r\n```\r\n")
        addAbove("on the --- row: above the header row", "Text.\n\n| a | b |\n|--‸-|---|\n| c | d |\n",
                 "Text.\n\n<!-- note: hi -->\n| a | b |\n|---|---|\n| c | d |\n")
        addAbove("the whole table selected: above its header row", "> | «a | b |\n> |---|---|\n> | c | d» |\n",
                 "> <!-- note: hi -->\n> | a | b |\n> |---|---|\n> | c | d |\n")
        addAbove("a cell the header has no column for: above the header row", "| a | b |\n|---|---|\n| c | d | e‸ |\n",
                 "<!-- note: hi -->\n| a | b |\n|---|---|\n| c | d | e |\n")
        addAbove("whole paragraphs over several lines: above the first", "a\n\n«one\ntwo\n\nthree»\n\nb\n",
                 "a\n\n<!-- note: \"one … three\": hi -->\none\ntwo\n\nthree\n\nb\n")
        addAbove("a whole list: above it", "«- one\n- two»\n", "<!-- note: \"- one … - two\": hi -->\n- one\n- two\n")
        let undoBlock = editor("```\nco‸de\n```\n")
        if let place = undoBlock.textView.noteSpot() { undoBlock.textView.insertNote("hi", at: place) }
        let blockManager = undoBlock.textView.undoManager
        while (blockManager?.groupingLevel ?? 0) > 0 { blockManager?.endUndoGrouping() }
        blockManager?.undo()
        record("block note: one undo step takes the line back", undoBlock.text == "```\ncode\n```\n", undoBlock.text.debugDescription)

        // Read back: which notes are on a block, and what each one marks.
        func shape(_ text: String) -> NoteShape? { Styler.style(text).notes.first }
        let code = "<!-- note: lines 2-3: x -->\n```\none\ntwo\nthree\n```\n"
        let named = shape(code)
        let two = (code as NSString).range(of: "two")
        record("block note: on a code block, its lines named, those lines marked",
               named?.block == NSRange(location: 28, length: 22) && named?.lines == 2...3 && named?.said == "x"
                   && named?.marked == NSRange(location: two.location, length: 9) && named?.isOnWholeBlock == false, "\(String(describing: named))")
        let past = shape("<!-- note: lines 2-9: x -->\n```\none\ntwo\n```\n")
        record("block note: lines past the block's end mark the whole block", past?.isOnWholeBlock == true && past?.lines == 2...9, "\(String(describing: past))")
        let whole = shape("<!-- note: x -->\n```\none\n```\n")
        record("block note: no lines named, the whole block", whole?.isOnWholeBlock == true && whole?.lines == nil && whole?.said == "x", "\(String(describing: whole))")
        let onTable = shape("<!-- note: x -->\n| a | b |\n|---|---|\n| c | d |\n")
        record("block note: on a table, the whole table", onTable?.onTable == true && onTable?.isOnWholeBlock == true, "\(String(describing: onTable))")
        record("block note: in a quote", shape("> <!-- note: x -->\n> ```\n> a\n> ```\n")?.block != nil, "")
        for (name, text) in [("with text before it on its line", "a <!-- note: x -->\n```\nb\n```\n"),
                             ("above a paragraph", "<!-- note: x -->\nText.\n"),
                             ("a blank line before the block", "<!-- note: x -->\n\n```\nb\n```\n"),
                             ("above indented code", "a\n\n<!-- note: x -->\n    code\n")] {
            record("block note: not on a block, " + name, shape(text).map { $0.block == nil } ?? false, "\(String(describing: shape(text)))")
        }

        // Drawn: the note's line takes no room, but with the caret on it.
        let drawnBlock = "a\n\n<!-- note: line 1: x -->\n```\ncode\n```\n"
        let away = drawn(drawnBlock)
        let there = drawn(drawnBlock, caret: 4)
        record("block note: its line takes no room off the caret's line, and shows as typed on it",
               away.count > 2 && away[2].visible.isEmpty && away[2].height == 0
                   && there.count > 2 && there[2].visible == "<!-- note: line 1: x -->" && there[2].height == Theme.lineHeight,
               "away \(away.count > 2 ? away[2].description : "-"), there \(there.count > 2 ? there[2].description : "-")")
        let shown = editor("a\n\n<!-- note: line 1: x -->\n```\ncode\n```\n")
        shown.layoutManager.ensureLayout(for: shown.container)
        let marks = shown.textView.noteMarks.visibleMarks()
        let codeLine = (shown.text as NSString).range(of: "code").location
        let codeTop = shown.layoutManager.lineFragmentRect(forGlyphAt: shown.layoutManager.glyphIndexForCharacter(at: codeLine),
                                                           effectiveRange: nil).minY + shown.textView.textContainerOrigin.y
        let columnRight = shown.textView.textContainerOrigin.x + ((shown.container as? ColumnContainer)?.columnLeft ?? 0) + Theme.columnWidth
        record("block note: its mark in the right margin, level with the line it names",
               marks.count == 1 && marks[0].mark.minY == codeTop && marks[0].mark.minX >= columnRight,
               "\(marks.map(\.mark)), line at \(codeTop), column ends at \(columnRight)")

        // Scrolled so the first line it names is above the window: the lines on screen keep their underline.
        let long = "<!-- note: lines 2-60: x -->\n```\n" + (1...60).map { "line \($0)" }.joined(separator: "\n") + "\n```\n\nend\n"
        let scrolled = editor(long)
        scrolled.layoutManager.ensureLayout(for: scrolled.container)
        scrolled.textView.arm(caret: (long as NSString).range(of: "line 50").location)
        scrolled.textView.scrollRangeToVisible((long as NSString).range(of: "line 50"))
        let firstShown = scrolled.textView.visibleRect.minY
        let lineTwo = (long as NSString).range(of: "line 2\n").location
        let lineTwoTop = scrolled.layoutManager.lineFragmentRect(forGlyphAt: scrolled.layoutManager.glyphIndexForCharacter(at: lineTwo),
                                                                 effectiveRange: nil).maxY + scrolled.textView.textContainerOrigin.y
        record("block note: scrolled past the first line it names, still drawn for the lines on screen",
               lineTwoTop < firstShown && scrolled.textView.noteMarks.visibleMarks().count == 1,
               "line 2 ends at \(lineTwoTop), window from \(firstShown), \(scrolled.textView.noteMarks.visibleMarks().count) marks")

        // ↑ and ↓ stop on its line, as on the marker of a table of contents; Delete Note takes the line out.
        let arrows = editor("a\n\n> <!-- note: x -->\n> ```\n> code\n> ```\n")
        let noteLine = (arrows.text as NSString).range(of: "> <!-- note").location
        let fenceLine = (arrows.text as NSString).range(of: "> ```").location
        arrows.textView.arm(caret: fenceLine)
        arrows.textView.moveUp(nil)
        let up = arrows.textView.selectedRange().location
        arrows.textView.arm(caret: 1)
        arrows.textView.moveDown(nil)
        arrows.textView.moveDown(nil)
        let down = arrows.textView.selectedRange().location
        record("block note: ↑ and ↓ stop on its line", up == noteLine && (noteLine...noteLine + 2).contains(down), "up \(up), down \(down), line at \(noteLine)")
        arrows.textView.arm(caret: fenceLine + 2)
        arrows.previousNote()
        let atNote = arrows.textView.selectedRange().location
        arrows.deleteNote()
        record("block note: Previous Note goes to it, Delete Note takes its whole line out, its > too",
               atNote == noteLine + 2 && arrows.text == "a\n\n> ```\n> code\n> ```\n", "at \(atNote), \(arrows.text.debugDescription)")

        // The bytes a save writes are the text with exactly the comment inserted.
        let document = Document()
        let source = "# Plan\r\n\r\nStep one.\r\n"
        try? document.load(Data(source.utf8), name: "plan.md")
        let saved = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        saved.textView.arm(caret: 19)
        if let spot = saved.textView.noteSpot() { saved.textView.insertNote("make it two steps", at: spot) }
        record("add note: the bytes saved are the text with the comment, nothing else",
               document.bytesForSave() == Data("# Plan\r\n\r\nStep one.<!-- note: make it two steps -->\r\n".utf8),
               String(decoding: document.bytesForSave() ?? Data(), as: UTF8.self).debugDescription)
        record("add note: the new note is drawn as one", document.content.notes.map(\.text) == ["make it two steps"], "")

        // One undo step, and redo.
        let undoable = editor("a b‸ c\n")
        if let spot = undoable.textView.noteSpot() { undoable.textView.insertNote("hi", at: spot) }
        let manager = undoable.textView.undoManager
        while (manager?.groupingLevel ?? 0) > 0 { manager?.endUndoGrouping() }
        let name = manager?.undoActionName
        manager?.undo()
        let undone = undoable.text
        while (manager?.groupingLevel ?? 0) > 0 { manager?.endUndoGrouping() }
        manager?.redo()
        record("add note: one undo step, named Add Note, and redo", name == "Add Note" && undone == "a b c\n"
                   && undoable.text == "a b<!-- note: hi --> c\n", "\(name ?? "nil") \(undone.debugDescription) \(undoable.text.debugDescription)")

        // What the field lets in.
        record("add note: the field's text on one line, trimmed", Notes.cleaned("  one\ntwo  ") == "one two", "")
        record("add note: nothing typed adds nothing", Notes.cleaned("   ") == nil, "")
        record("add note: '--' is refused, it would end the comment", Notes.cleaned("a -- b") == nil && Notes.cleaned("a->b") == "a->b", "")

        // Delete Note: the note at the caret, and its line when nothing else is on it.
        func delete(_ name: String, _ marked: String, _ expected: String) {
            let view = editor(marked)
            view.deleteNote()
            record("delete note: " + name, view.text == expected, view.text.debugDescription)
        }
        delete("in a line", "a<!-- note: x -->‸ b\n", "a b\n")
        delete("caret at its start", "a‸<!-- note: x --> b\n", "a b\n")
        delete("alone on its line: the line goes", "a\n\n<!-- no‸te: x -->\n\nb\n", "a\n\n\nb\n")
        delete("caret in no note: nothing", "a‸ <!-- note: x --> b\n", "a <!-- note: x --> b\n")
        delete("another comment: nothing", "a <!-- n‸ot -->\n", "a <!-- not -->\n")

        // Next Note and Previous Note go round.
        let walk = editor("‸a<!-- note: 1 --> b\n\n<!-- note: 2 -->\n")
        var stops: [Int] = []
        for _ in 0..<3 {
            walk.nextNote()
            stops.append(walk.textView.selectedRange().location)
        }
        walk.previousNote()
        stops.append(walk.textView.selectedRange().location)
        record("next note, previous note: to each note's start, round", stops == [1, 21, 1, 21], "\(stops)")

        // The Notes menu: its items reach the view with the keyboard, and their keys are taken by no other item.
        let notesMenu = PlainEditorView.notesMenu()
        record("notes menu: Add Note…, Next Note, Previous Note, Delete Note",
               notesMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Add Note…", "Next Note", "Previous Note", "Delete Note"]
                   && notesMenu.items.allSatisfy { $0.target == nil }, "")
        let menu = MainActor.assumeIsolated { AppDelegate().buildMenu() }
        func keyed(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item -> [String] in
                if let submenu = item.submenu { return keyed(submenu) }
                return item.keyEquivalent.isEmpty ? [] : [Shortcuts.keys(item.keyEquivalent, item.keyEquivalentModifierMask)]
            }
        }
        let keys = keyed(menu)
        let shared = Set(keys.filter { key in keys.filter { $0 == key }.count > 1 })
        record("notes menu: in Plain's menus, no key taken twice", menu.items.contains { $0.submenu?.title == "Notes" } && shared.isEmpty,
               "\(shared)")
    }
}
