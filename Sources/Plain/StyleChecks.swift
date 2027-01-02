import AppKit
import PlainKit

/// Dump assertions for every element Plain draws. No window needed.
/// Each case gives a text, where the caret is (nil: the file was just opened), and for one line
/// the text left visible and the style of each run, written `style:text` joined by `¦`.
enum StyleChecks {
    private static var passed = 0
    private static var failures: [String] = []
    /// The font the checks run in, before the name of each. Empty in System Mono.
    private static var font = ""

    static func drawn(_ text: String, caret: Int? = nil, selection: NSRange? = nil, yaml: Bool = false) -> [Dump.Line] {
        let document = Document()
        document.content.isYAML = yaml
        do {
            try document.load(Data(text.utf8), name: "check.md")
        } catch {
            return []
        }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        if let caret { editor.textView.arm(caret: caret) }
        if let selection {
            editor.textView.arm(caret: selection.location)
            editor.textView.setSelectedRange(selection)
            editor.textView.revealNow() // as once the selection has rested
        }
        let lines = Dump.lines(of: editor)
        // Styling and moving the caret never change the text.
        return document.content.snapshot() == text ? lines : []
    }

    static func runs(_ line: Dump.Line) -> String {
        line.runs.map { "\($0.style):\($0.text)" }.joined(separator: "¦")
    }

    private static func expect(_ name: String, _ text: String, caret: Int? = nil, selection: NSRange? = nil,
                               line: Int = 1, visible: String, runs expected: String, yaml: Bool = false) {
        let name = font + name
        let lines = drawn(text, caret: caret, selection: selection, yaml: yaml)
        guard line <= lines.count else {
            failures.append(name)
            print("FAIL  \(name)  -- no line \(line), or the text changed")
            return
        }
        let got = lines[line - 1]
        if got.visible == visible && runs(got) == expected {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)\n      visible  \(got.visible.debugDescription)\n      expected \(visible.debugDescription)"
                  + "\n      runs     \(runs(got))\n      expected \(expected)")
        }
    }

    static func record(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String) {
        let name = font + name
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    /// Every row of the table has each of its pipes drawn at the same place as the other rows.
    private static func expectAligned(_ name: String, _ text: String, caret: Int? = nil, rows: Int, pipes: Int,
                                      revealedRow: String? = nil) {
        let lines = drawn(text, caret: caret)
        let tableRows = lines.filter { !$0.edges.isEmpty }
        var ok = tableRows.count == rows && tableRows.allSatisfy { $0.edges.count == pipes }
        if ok {
            for column in 0..<pipes {
                let positions = tableRows.map { $0.edges[column] }
                if (positions.max() ?? 0) - (positions.min() ?? 0) > 0.3 { ok = false }
                if column > 0, positions[0] <= tableRows[0].edges[column - 1] { ok = false }
            }
        }
        if let revealedRow { ok = ok && lines.contains { $0.visible == revealedRow } }
        record(name, ok, tableRows.map { $0.edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }.joined(separator: " / "))
    }

    /// The source line wraps, and every drawn line after the first starts under the text,
    /// `prefix` character cells in.
    private static func expectWrap(_ name: String, _ text: String, line: Int = 1, prefix: Int, inset: CGFloat = 0, yaml: Bool = false) {
        let lines = drawn(text, yaml: yaml)
        guard line <= lines.count else {
            record(name, false, "no line \(line)")
            return
        }
        let starts = lines[line - 1].starts
        let left: CGFloat = 5 + inset // the margin the text system keeps on each side of a line, and a code block's own
        let under = left + CGFloat(prefix) * Theme.advance
        let ok = starts.count >= 2 && abs(starts[0] - left) < 0.3 && starts.dropFirst().allSatisfy { abs($0 - under) < 0.3 }
        record(name, ok, "starts \(starts.map { String(format: "%.1f", $0) }) want \(String(format: "%.1f", under))")
    }

    private static func tablesAndWraps() {
        let table = "| Name | Value | Note |\n|---|---|---|\n| **bold** | `code` | plain |\n"
            + "| Déjà vu | [link](https://example.com/x) | e\u{301}te\u{301} |\n| a | b | c |\n\nAfter.\n"
        expectAligned("table: every row has its column edges at the same place, with hidden markers and accents",
                      table, rows: 5, pipes: 4)
        let inBold = (table as NSString).range(of: "bold").location
        expectAligned("table, caret in the bold of a row: it shows the bold's markers, not the code's, and the table is lined up again",
                      table, caret: inBold, rows: 5, pipes: 4, revealedRow: "| **bold** | code | plain |")
        let inLink = (table as NSString).range(of: "link").location
        expectAligned("table, caret in the text of a link in a row: its address folded, and the table is lined up again",
                      table, caret: inLink, rows: 5, pipes: 4, revealedRow: "| Déjà vu | [link](…) | e\u{301}te\u{301} |")
        let inAddress = (table as NSString).range(of: "example").location
        expectAligned("table, caret in the address of a link in a row: it shows the address, and the table is lined up again",
                      table, caret: inAddress, rows: 5, pipes: 4, revealedRow: "| Déjà vu | [link](https://example.com/x) | e\u{301}te\u{301} |")
        expectAligned("table, caret after the table: lined up as on open", table, caret: (table as NSString).length - 2, rows: 5, pipes: 4)
        expectAligned("table without outer pipes", "a | b\n--|--\nccc | d\n", rows: 3, pipes: 1)
        expectAligned("table with cells of very different widths",
                      "| a | b |\n|:--|--:|\n| a much longer cell | x |\n| y | another long cell here |\n", rows: 4, pipes: 3)
        expectAligned("table in a quote", "> | a | bb |\n> |---|---|\n> | ccc | d |\n", rows: 3, pipes: 3)
        expect("table, caret in a row: the text is unchanged and the row shows its pipes and the markers of the element under the caret",
               table, caret: inBold, line: 3, visible: "| **bold** | code | plain |",
               runs: "dim:|¦plain: ¦dim:**¦bold:bold¦dim:**¦plain: ¦dim:|¦plain: ¦background:code¦plain: ¦dim:|¦plain: plain ¦dim:|")

        // A table too wide for the window: the columns that fit are lined up, the rest is left as typed,
        // so a short row is not pushed past the edge and wrapped.
        let wide = "| Key | What it does |\n|---|---|\n| a | short |\n| bbbb | " + String(repeating: "long words ", count: 14) + "|\n"
        let wideLines = drawn(wide)
        let wideRows = wideLines.filter { !$0.edges.isEmpty }
        record("wide table: the columns that fit are lined up",
               wideRows.count == 4 && wideRows.allSatisfy { $0.edges.count == 3 && abs($0.edges[1] - wideRows[0].edges[1]) < 0.3 },
               wideRows.map { $0.edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }.joined(separator: " / "))
        record("wide table: a short row is not padded past the edge of the window, only the long row wraps",
               wideRows.count == 4 && wideRows[2].starts.count == 1 && wideRows[0].starts.count == 1 && wideRows[3].starts.count > 1,
               wideRows.map { "\($0.starts.count)" }.joined(separator: " "))

        let long = "words that go on and on until the line is far too long for the window and has to wrap at least once, and then some more of them"
        expectWrap("wrapped list item starts under its text", "- \(long)\n", prefix: 2)
        expectWrap("wrapped nested list item", "- top\n  - \(long)\n", line: 2, prefix: 4)
        expectWrap("wrapped numbered item", "10. \(long)\n", prefix: 4)
        expectWrap("wrapped task", "- [ ] \(long)\n", prefix: 3)
        expectWrap("wrapped second line of a list item", "- first\n  \(long)\n", line: 2, prefix: 2)
        expectWrap("wrapped quote starts under its text", "> \(long)\n", prefix: 2)
        expectWrap("wrapped quote in a quote", "> > \(long)\n", prefix: 4)
        expectWrap("wrapped list item in a quote", "> - \(long)\n", prefix: 4)
        expectWrap("a plain paragraph wraps to the left edge", "\(long)\n", prefix: 0)
        expectWrap("a line of code wraps to the left edge of its band's text", "- item\n\n  ```\n  \(long)\n  ```\n", line: 4, prefix: 0,
                   inset: Theme.codeInset)
        let both = drawn("| a | b |\n|---|---|\n| \(long) | \(long) |\n")
        record("a wide table keeps its grid when both columns wrap", both.count == 3
               && both.allSatisfy { !$0.gridLines.isEmpty } && both[2].height > 30, "\(both.map(\.height))")

        // Rows that are not written alike.
        func edges(_ lines: [Dump.Line]) -> String {
            lines.filter { !$0.edges.isEmpty }.map { $0.edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }.joined(separator: " / ")
        }
        let mixed = drawn("| Name | Value |\n|---|---|\nx | y\n")
        record("table: a row written without its leading pipe has its separator where the other rows have theirs",
               mixed.count >= 3 && mixed[0].edges.count == 3 && mixed[1].edges.count == 3 && mixed[2].edges.count == 1
                && abs(mixed[2].edges[0] - mixed[0].edges[1]) < 0.3 && abs(mixed[1].edges[1] - mixed[0].edges[1]) < 0.3
                && abs(mixed[1].edges[2] - mixed[0].edges[2]) < 0.3, edges(mixed))
        let bare = drawn("Name | Value\n--- | ---\n**x** | y\n")
        record("table: no row has a leading pipe, the separators are lined up",
               bare.count >= 3 && bare.prefix(3).allSatisfy { $0.edges.count == 1 && abs($0.edges[0] - bare[0].edges[0]) < 0.3 }, edges(bare))
        expectAligned("table: a row indented by two more spaces is lined up with the others",
                      "| a | b |\n|---|---|\n  | c | d |\n", rows: 3, pipes: 3)
        expectAligned("table: a row indented, another without a trailing space, with hidden markers",
                      "   | **a** | b |\n|---|---|\n | c | `d` |\n", rows: 3, pipes: 3)
        expectAligned("table: tabs inside cells, at the end of a cell and in the middle of one",
                      "|h1|h2|\n|--|--|\n|a\t|b|\n|abc\t|d|\n|a\tb|c\td|\n|\t|é\t|\n", rows: 6, pipes: 3)
        expectAligned("table: tabs inside cells, with the caret in a row", "|h1|h2|\n|--|--|\n|**a**\t|b|\n|abc\t|d|\n", caret: 19,
                      rows: 4, pipes: 3, revealedRow: "|**a**\t|b|")
        expectWrap("wrapped list item whose marker is followed by a tab", "-\t\(long)\n", prefix: 4)
        expectWrap("wrapped quote inside a list item", "- > \(long)\n", prefix: 4)
        expectWrap("wrapped list inside a list item, on one line", "- - \(long)\n", prefix: 4)
        expectWrap("wrapped task after a number and a tab", "1.\t[ ] \(long)\n", prefix: 8)
        expectWrap("wrapped quote, a tab after its marker", ">\t\(long)\n", prefix: 4)
        // After a task box comes the text of the task, whatever it looks like.
        expectWrap("wrapped task whose text starts with >", "- [ ] > \(long)\n", prefix: 3)
        expectWrap("wrapped task whose text starts with -", "- [ ] - \(long)\n", prefix: 3)
        expectWrap("wrapped task whose text starts with a number and a dot", "- [x] 1. \(long)\n", prefix: 3)
        expectWrap("wrapped task with three spaces after its box", "- [x]   \(long)\n", prefix: 5)
        expectWrap("wrapped numbered task", "1. [ ] \(long)\n", prefix: 7)
        expectWrap("wrapped task in a list in a quote", "> - [ ] \(long)\n", prefix: 5)
        expectWrap("wrapped task inside a list item", "- a\n  - [ ] > \(long)\n", line: 2, prefix: 5)
        expectWrap("a box with no space after it is text", "- [ ]\(long)\n", prefix: 2)
        // Only what the parser calls a marker is one.
        expectWrap("a second line of an item that starts with a number and a dot is text", "- first\n  2024. \(long)\n", line: 2, prefix: 2)
        expectWrap("a list item that holds a numbered list", "- 2024. \(long)\n", prefix: 8)
        expectWrap("a quote on the second line of a list item", "- first\n  > \(long)\n", line: 2, prefix: 4)
        expectWrap("a quote whose text starts with a number and a dot, not from 1", "> text\n> 2024. \(long)\n", line: 2, prefix: 2)
    }

    /// A point inside a drawn character answers with that character, on lines whose markers are
    /// hidden and across the long hidden URL of a wrapped link. This is the question a click asks.
    private static func pointing() {
        let text = SelfTest.editingText
        let document = Document()
        guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 828, height: 600))
        let view = editor.textView
        let layout = editor.layoutManager
        layout.ensureLayout(for: editor.container)
        let source = text as NSString
        var wrong: [String] = []
        for (needle, offset) in [("Notes", 2), ("bold", 1), ("word and", 2), ("sure, because", 1), ("end.", 1),
                                 ("très", 2), ("vu 👍", 1), ("ici.", 2), ("line** here", 2), ("here.", 3)] {
            let target = source.range(of: needle).location + offset
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: target, length: 1), actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: editor.container)
            let point = NSPoint(x: rect.minX + rect.width * 0.2 + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y)
            let answer = view.characterIndexForInsertion(at: point)
            if answer != target { wrong.append("\(needle)+\(offset): \(answer) instead of \(target)") }
        }
        if wrong.isEmpty {
            passed += 1
            print("PASS  a point inside a character on a line with hidden markers is that character")
        } else {
            failures.append("a point inside a character on a line with hidden markers is that character")
            print("FAIL  a point inside a character on a line with hidden markers is that character  -- \(wrong)")
        }
    }

    /// A YAML file is shown as typed, every line, the caret on it or not, in System Sans
    /// in the mono font. What would be Markdown elsewhere is text here.
    private static func yaml() {
        let lines = ["# A comment, not a heading", "name: **plain** `x` _y_", "list:", "  - one", "  - [x] done",
                     "> quote: [link](u)", "url: https://example.com", "row: | a | b |", "---", "```", "", "/table"]
        let text = lines.joined(separator: "\n") + "\n"
        var start = 0
        for (index, line) in lines.enumerated() {
            let shown = line.isEmpty ? "" : "plain:\(line)"
            expect("yaml: as typed: \(line.debugDescription)", text, line: index + 1, visible: line, runs: shown, yaml: true)
            expect("yaml: as typed, caret on the line: \(line.debugDescription)", text, caret: start + min(line.utf16.count, 3),
                   line: index + 1, visible: line, runs: shown, yaml: true)
            start += line.utf16.count + 1
        }
        expect("yaml: the same text as Markdown is styled, so the cases above say something", text, visible: "A comment, not a heading",
               runs: "bold+21pt:A comment, not a heading")
        let long = String(repeating: "long words ", count: 16)
        expectWrap("yaml: a wrapped line starts under its text, after the indent", "key:\n    value: \(long)\n", line: 2, prefix: 4,
                   yaml: true)
        expectWrap("yaml: and after the - of a list item", "list:\n  - - \(long)\n", line: 2, prefix: 6, yaml: true)
        expectWrap("yaml: a line that is not indented wraps to the left edge", "key: \(long)\n", prefix: 0, yaml: true)
        expectWrap("yaml: a dash with no space after it is text", "  -\(long)\n", prefix: 2, yaml: true)
        Theme.use(.sans)
        defer { Theme.use(.mono) }
        for (index, line) in lines.enumerated() where !line.isEmpty {
            expect("yaml: sans: in the mono font: \(line.debugDescription)", text, line: index + 1, visible: line,
                   runs: "mono:\(line)", yaml: true)
        }
    }

    /// Any font but a mono one (View > Font). The text is in it. Code, front matter, HTML blocks, what
    /// comes before the text of a list item or a quote, and the pipes of a table are in the mono
    /// font, so wrapped lines and table columns line up as in System Mono. "mono" in a run is that font.
    private static func words() {
        expect("text, bold, italic and struck text in its font", "a **b** *i* ~~s~~\n", visible: "a b i s",
               runs: "plain:a ¦bold:b¦plain: ¦italic:i¦plain: ¦strike:s")
        expect("heading in the bold of its font, with its code in the bold mono font", "## A `c` [l](u)\n", visible: "A c l",
               runs: "bold+17pt:A ¦bold+mono+17pt+background:c¦bold+17pt: ¦bold+17pt+link+underline:l")
        expect("inline code in the mono font", "x `code` y\n", visible: "x code y", runs: "plain:x ¦mono+background:code¦plain: y")
        expect("inline code, caret in it", "x `code` y\n", caret: 3, visible: "x `code` y",
               runs: "plain:x ¦dim:`¦mono+background:code¦dim:`¦plain: y")
        let fence = "```swift\nlet x = **no**\n```\n"
        expect("a code fence, caret on it, in the mono font", fence, caret: 3, visible: "```swift",
               runs: "mono+dim+codeblock:```swift")
        expect("the code in it in the mono font, as typed", fence, line: 2, visible: "let x = **no**",
               runs: "mono+codeblock:let x = **no**")
        expect("front matter in the mono font", "---\ntitle: Plain\n---\n\ntext\n", line: 2, visible: "title: Plain",
               runs: "mono+dim:title: Plain")
        expect("an HTML block in the mono font", "<div>**x**</div>\n", visible: "<div>**x**</div>", runs: "mono:<div>**x**</div>")
        expect("inline HTML in its font", "a <b>c</b> d\n", visible: "a <b>c</b> d", runs: "plain:a <b>c</b> d")
        expect("a list marker and the space after it in the mono font", "- one\n", visible: "• one", runs: "bullet:•¦mono: ¦plain:one")
        expect("a number marker in the mono font", "10. ten\n", visible: "10. ten", runs: "mono:10. ¦plain:ten")
        expect("a task box in the mono font", "- [x] done\n", visible: "☑ done", runs: "box:☑¦mono: ¦secondary:done")
        expect("a nested item, its indent in the mono font", "- a\n  - **b**\n", line: 2, visible: "  ◦ b",
               runs: "mono:  ¦bullet:◦¦mono: ¦bold:b")
        expect("a quote marker drawn as a bar, the space after it in the mono font", "> quoted **b**\n", visible: "┃ quoted b",
               runs: "bar:┃¦mono: ¦plain:quoted ¦bold:b")
        expect("table pipes in the mono font, drawn as lines", "| a | b |\n|---|---|\n| c | d |\n", line: 3, visible: "│ c │ d │",
               runs: "line:│¦plain: c ¦line:│¦plain: d ¦line:│")
        expect("table pipes in the mono font, caret in the row", "| a | b |\n|---|---|\n| c | d |\n", caret: 22, line: 3,
               visible: "| c | d |", runs: "mono+dim:|¦plain: c ¦mono+dim:|¦plain: d ¦mono+dim:|")
        expect("a heading, caret on the line: its marker in its font, not bold", "# Title\n", caret: 3,
               visible: "# Title", runs: "21pt+dim:# ¦bold+21pt:Title")
        expect("accents and emoji", "Déjà **vu** 👍 e\u{301}\n", visible: "Déjà vu 👍 e\u{301}",
               runs: "plain:Déjà ¦bold:vu¦plain: ¦otherfont:👍¦plain: e\u{301}")

        // Tables line up in its font: bold and accented cells are measured as drawn.
        let table = "| Name | Value | Note |\n|---|---|---|\n| **bold** | `code` | plain |\n"
            + "| Déjà vu | [link](https://example.com/x) | e\u{301}te\u{301} |\n| *iiii* | WWWW | c |\n\nAfter.\n"
        expectAligned("every row has its column edges at the same place, bold, code, accents and narrow letters",
                      table, rows: 5, pipes: 4)
        expectAligned("caret in the bold of a row, the table is lined up again", table,
                      caret: (table as NSString).range(of: "bold").location, rows: 5, pipes: 4, revealedRow: "| **bold** | code | plain |")
        expectAligned("caret in the address of a link in a row, the table is lined up again", table,
                      caret: (table as NSString).range(of: "example").location, rows: 5, pipes: 4,
                      revealedRow: "| Déjà vu | [link](https://example.com/x) | e\u{301}te\u{301} |")
        expectAligned("a table in a quote", "> | a | bb |\n> |---|---|\n> | **ccc** | d |\n", rows: 3, pipes: 3)
        expectAligned("a row without its leading pipe", "| Name | Value |\n|---|---|\n| x | y |\n", rows: 3, pipes: 3)
        expectAligned("tabs inside cells", "|h1|h2|\n|--|--|\n|a\t|b|\n|abc\t|d|\n|a\tb|c\td|\n", rows: 5, pipes: 3)

        // Wrapped lines start under the text, as in System Mono: what comes before it is in the mono font.
        let long = "words that go on and on until the line is far too long for the window and has to wrap at least once, "
            + "and then some more of them, and more words again so that it wraps in its font too"
        expectWrap("wrapped list item starts under its text", "- \(long)\n", prefix: 2)
        expectWrap("wrapped nested list item", "- top\n  - \(long)\n", line: 2, prefix: 4)
        expectWrap("wrapped task", "- [ ] \(long)\n", prefix: 3)
        expectWrap("wrapped numbered item", "10. \(long)\n", prefix: 4)
        expectWrap("wrapped quote", "> \(long)\n", prefix: 2)
        expectWrap("wrapped list item in a quote", "> - \(long)\n", prefix: 4)
        expectWrap("a plain paragraph wraps to the left edge", "\(long)\n", prefix: 0)

        // Every line uses `Theme.lineHeight`, regardless of the fonts it holds.
        let mixed = "Plain **bold** `code` 👍 日本\n\n- item\n> quote\n| a | b |\n|---|---|\n"
        let document = Document()
        if (try? document.load(Data(mixed.utf8), name: "check.md")) != nil {
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            editor.layoutManager.ensureLayout(for: editor.container)
            var heights: [CGFloat] = []
            editor.layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: editor.layoutManager.numberOfGlyphs)) {
                rect, _, _, _, _ in heights.append(rect.height)
            }
            record("every line is 20 pt high", !heights.isEmpty && heights.allSatisfy { $0 == Theme.lineHeight }, "\(heights)")
        }
    }

    /// Bullets, task boxes and tables drawn as shapes. The characters stay in the text; the
    /// dump writes what is drawn in their place. The caret's line shows them as typed.
    private static func shapes(_ face: String) {
        // Bullets, by level.
        let levels = "- a\n  - b\n    - c\n      - d\n"
        for (index, (visible, runs)) in [("• a", "bullet:•¦plain: a"), ("  ◦ b", "plain:  ¦bullet:◦¦plain: b"),
                                          ("    ▪ c", "plain:    ¦bullet:▪¦plain: c"),
                                          ("      • d", "plain:      ¦bullet:•¦plain: d")].enumerated() {
            expect("\(face)bullets by level, line \(index + 1)", levels, line: index + 1, visible: visible,
                   runs: Theme.isMono ? runs : runs.replacingOccurrences(of: "plain:  ", with: "mono:  ")
                    .replacingOccurrences(of: "¦plain: ", with: "¦mono: ¦plain:"))
        }
        expect("\(face)a bullet, caret on its line: the marker as typed", "- one\n", caret: 3, visible: "- one",
               runs: Theme.isMono ? "plain:- one" : "mono:- ¦plain:one")
        expect("\(face)no bullet for a - that is text", "a - b and * c\n", visible: "a - b and * c", runs: "plain:a - b and * c")
        expect("\(face)no bullet for an escaped -", "\\- not a list\n", visible: "\\- not a list", runs: "plain:\\- not a list")
        expect("\(face)no bullet in a code block", "```\n- x\n```\n", line: 2, visible: "- x",
               runs: Theme.isMono ? "codeblock:- x" : "mono+codeblock:- x")
        expect("\(face)no bullet for a rule made of dashes", "text\n\n- - -\n", line: 3, visible: "───", runs: "rule:───")
        expect("\(face)no bullet for a rule made of stars", "text\n\n* * *\n", line: 3, visible: "───", runs: "rule:───")
        expect("\(face)numbers stay as typed", "1. a\n2) b\n", line: 2, visible: "2) b",
               runs: Theme.isMono ? "plain:2) b" : "mono:2) ¦plain:b")
        expect("\(face)a bullet in a quote", "> - quoted\n", visible: "┃ • quoted",
               runs: Theme.isMono ? "bar:┃¦plain: ¦bullet:•¦plain: quoted" : "bar:┃¦mono: ¦bullet:•¦mono: ¦plain:quoted")

        // Tasks.
        // The task box stays drawn on the caret's line; with the caret inside it, its
        // `[ ]` as typed, dimmed, in the box's room.
        expect("\(face)a task, caret on its text: the box stays drawn", "- [ ] open\n", caret: 7, visible: "☐ open",
               runs: Theme.isMono ? "box:☐¦plain: open" : "box:☐¦mono: ¦plain:open")
        expect("\(face)a task, caret inside its box: [ ] as typed, dimmed", "- [ ] open\n", caret: 3, visible: "[ ] open",
               runs: Theme.isMono ? "dim:[ ]¦plain: open" : "dim:[ ]¦mono: ¦plain:open")
        expect("\(face)a done task, caret inside its box: [x] as typed, dimmed", "- [x] done\n", caret: 4, visible: "[x] done",
               runs: Theme.isMono ? "dim:[x]¦plain: ¦secondary:done" : "dim:[x]¦mono: ¦secondary:done")
        expect("\(face)a task, caret before its [: the box stays drawn", "- [ ] open\n", caret: 2, visible: "☐ open",
               runs: Theme.isMono ? "box:☐¦plain: open" : "box:☐¦mono: ¦plain:open")
        expect("\(face)a numbered task, caret inside its box: [ ] as typed, dimmed", "1. [ ] x\n", caret: 4, visible: "1. [ ] x",
               runs: Theme.isMono ? "plain:1. ¦dim:[ ]¦plain: x" : "mono:1. ¦dim:[ ]¦mono: ¦plain:x")
        expect("\(face)a done task with a link keeps the link colour", "- [x] see [l](u)\n", visible: "☑ see l",
               runs: Theme.isMono ? "box:☑¦plain: ¦secondary:see ¦link+underline:l" : "box:☑¦mono: ¦secondary:see ¦link+underline:l")
        expect("\(face)a task in a quote", "> - [x] q\n", visible: "┃ ☑ q",
               runs: Theme.isMono ? "bar:┃¦plain: ¦box:☑¦plain: ¦secondary:q" : "bar:┃¦mono: ¦box:☑¦mono: ¦secondary:q")
        expect("\(face)a numbered task: the number stays, the box is drawn over [ ]", "1. [ ] x\n", visible: "1. ☐ x",
               runs: Theme.isMono ? "plain:1. ¦box:☐¦plain: x" : "mono:1. ¦box:☐¦mono: ¦plain:x")
        expect("\(face)a capital X ticks the box too", "- [X] done\n", visible: "☑ done",
               runs: Theme.isMono ? "box:☑¦plain: ¦secondary:done" : "box:☑¦mono: ¦secondary:done")
        expect("\(face)brackets that are not a task box stay as typed", "a [ ] b\n- [ ]x\n", line: 2, visible: "• [ ]x",
               runs: Theme.isMono ? "bullet:•¦plain: [ ]x" : "bullet:•¦mono: ¦plain:[ ]x")
        expect("\(face)no box in a code block", "```\n- [ ] x\n```\n", line: 2, visible: "- [ ] x",
               runs: Theme.isMono ? "codeblock:- [ ] x" : "mono+codeblock:- [ ] x")

        // Tables drawn as a grid.
        func row(_ lines: [Dump.Line], _ number: Int) -> Dump.Line? { number <= lines.count ? lines[number - 1] : nil }
        func show(_ lines: [Dump.Line]) -> String {
            lines.map { "\($0.number): \($0.visible) h\($0.height) edges \($0.edges.map { String(format: "%.1f", $0) }) "
                + "grid \($0.gridLines.map { String(format: "%.1f", $0) }) starts \($0.starts.map { String(format: "%.1f", $0) })" }
                .joined(separator: " / ")
        }
        /// Every row has the same lines, and every pipe of every row is on the middle of one of them. When
        /// the last column wraps, the last pipe of a row is wherever its text ends: it is drawn as the
        /// line at the right edge, and not checked here.
        // The line of a table's leading pipe is at the outer edge of that pipe, as is the line of its
        // closing pipe; the lines between columns are on the middle of their pipes. `outer`: the table
        // has a leading pipe and, unless its last column is open, a closing one.
        func gridHolds(_ lines: [Dump.Line], rows: Int, lastOpen: Bool = false, outer: Bool = true) -> Bool {
            let table = lines.filter { !$0.gridLines.isEmpty }
            guard table.count == rows, let first = table.first else { return false }
            return table.allSatisfy { line in
                line.gridLines == first.gridLines
                    && line.edges.dropLast(lastOpen ? 1 : 0).enumerated().allSatisfy { index, edge in
                        let at = outer && index == 0 ? edge
                            : outer && !lastOpen && index == line.edges.count - 1 ? edge + Theme.advance : edge + Theme.advance / 2
                        return first.gridLines.contains { abs($0 - at) < 0.3 }
                    }
            }
        }
        let grid = "| Name | Value |\n|---|---|\n| **Déjà** | `code` |\n| a | bb |\n\nAfter.\n"
        let drawnGrid = drawn(grid)
        record("\(face)grid: every row has its lines at the same place, on the middle of its pipes, the outer ones at the edges", gridHolds(drawnGrid, rows: 4),
               show(drawnGrid))
        let rowHeight = Theme.lineHeight + 2 * Theme.tableRowPadding
        record("\(face)grid: the --- row is a thin line, the other rows taller than a line, 30 pt",
               row(drawnGrid, 2)?.height == Shapes.ruleHeight && row(drawnGrid, 1)?.height == rowHeight
                && row(drawnGrid, 3)?.height == rowHeight && row(drawnGrid, 4)?.height == rowHeight, show(drawnGrid))
        record("\(face)grid: the header row is bold, its pipes drawn as lines",
               row(drawnGrid, 1).map { StyleChecks.runs($0) == "line:│¦bold: Name ¦line:│¦bold: Value ¦line:│" } == true, show(drawnGrid))
        let inBold = drawn(grid, caret: (grid as NSString).range(of: "Déjà").location)
        record("\(face)grid, caret in a row: it shows its pipes and the markers under the caret, the lines stay on the pipes",
               gridHolds(inBold, rows: 4) && row(inBold, 3)?.visible == "| **Déjà** | code |", show(inBold))
        let onRule = drawn(grid, caret: (grid as NSString).range(of: "|---").location + 2)
        record("\(face)grid, caret on the --- row: it is shown as typed, 20 pt high",
               row(onRule, 2)?.visible == "|---|---|" && row(onRule, 2)?.height == Theme.lineHeight && gridHolds(onRule, rows: 4),
               show(onRule))
        let bare = drawn("a | b\n--|--\nccc | d\n")
        record("\(face)grid without outer pipes: a line where the pipe is",
               gridHolds(bare, rows: 3, outer: false) && row(bare, 3)?.visible == "ccc │ d" && row(bare, 1)?.gridLines.count == 1, show(bare))
        let quoted = drawn("> | a | bb |\n> |---|---|\n> | ccc | d |\n")
        record("\(face)grid in a quote", gridHolds(quoted, rows: 3) && row(quoted, 3)?.visible == "┃ │ ccc │ d │", show(quoted))

        // The last column does not fit: its cells wrap inside it, under their text.
        let words = String(repeating: "long words ", count: 16)
        let open = drawn("| Key | What it does |\n|---|---|\n| a | short |\n| bbbb | \(words)|\n")
        let openStarts = row(open, 4)?.starts ?? []
        // After the pipe, one cell of the mono font, comes a space in the font of the text.
        let space = (" " as NSString).size(withAttributes: [.font: Theme.font]).width
        let cellText = row(open, 4).flatMap { $0.edges.count > 1 ? $0.edges[1] + Theme.advance + space : nil } ?? 0
        record("\(face)grid whose last column does not fit: the long cell wraps inside its column, under its text",
               gridHolds(open, rows: 4, lastOpen: true) && openStarts.count > 1 && openStarts.dropFirst().allSatisfy { abs($0 - cellText) < 0.5 }
                && row(open, 3)?.starts.count == 1, show(open))
        record("\(face)grid whose last column does not fit: a line at the right margin of the window, the last pipe drawn as it",
               row(open, 1).map { $0.gridLines.count == 3 && $0.visible == "│ Key │ What it does │" } == true
                // From the column's left edge, in the 760 pt window of these checks, less its 16 pt margins.
                && abs((row(open, 1)?.gridLines.last ?? 0) - (760 - 2 * Theme.textInset.width - 5 - columnLeft(760))) < 1, show(open))

        // A table of one column too wide for the window is a grid whose column wraps inside it.
        let single = drawn("| Only column |\n|---|\n| \(words)|\n| short |\n")
        let singleText = Theme.advance + (" " as NSString).size(withAttributes: [.font: Theme.font]).width + 5
        record("\(face)grid of one column too wide for the window: it wraps inside the column, under its text",
               row(single, 1)?.gridLines.count == 2 && row(single, 2)?.height == Shapes.ruleHeight
                && (row(single, 3)?.starts.count ?? 0) > 1
                && (row(single, 3)?.starts.dropFirst().allSatisfy { abs($0 - singleText) < 0.5 } ?? false), show(single))

        // A done task is grey on all its lines; an item nested in it is not.
        let doneTask = "- [x] first line\n  second line\n  - [ ] nested open\n"
        let doneLines = drawn(doneTask)
        record("\(face)a done task over two lines: both are in the secondary colour, the item nested in it is not",
               row(doneLines, 2).map { StyleChecks.runs($0) == (Theme.isMono ? "secondary:  second line" : "mono+secondary:  ¦secondary:second line") } == true
                && row(doneLines, 3).map { !StyleChecks.runs($0).contains("secondary") } == true,
               doneLines.prefix(3).map { StyleChecks.runs($0) }.joined(separator: " / "))

        // A task line revealed keeps its box: its wrapped lines start 3 cells in, under its text, caret on it or not.
        let longTask = "- [ ] \(words)\n"
        let hiddenTask = row(drawn(longTask), 1)?.starts ?? []
        let shownTask = row(drawn(longTask, caret: 8), 1)?.starts ?? []
        record("\(face)a long task: wrapped under its text, 3 cells in, with the caret on it too",
               hiddenTask.count > 1 && hiddenTask.dropFirst().allSatisfy { abs($0 - (5 + 3 * Theme.advance)) < 0.3 }
                && shownTask == hiddenTask,
               "hidden \(hiddenTask.map { String(format: "%.1f", $0) }) shown \(shownTask.map { String(format: "%.1f", $0) })")

        // Return typed at the end of that task, revealed: the task wraps 3 cells in, before and after.
        let typed = Document()
        if (try? typed.load(Data(longTask.utf8), name: "check.md")) != nil {
            let editor = PlainEditorView(content: typed.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            let lineEnd = (longTask as NSString).length - 1
            editor.textView.arm(caret: lineEnd)
            let revealedWide = Dump.lines(of: editor).first?.starts ?? []
            editor.textView.insertText("\n", replacementRange: editor.textView.selectedRange())
            editor.textView.updateReveal() // as after a key press
            typed.content.restyleNow()
            let after = Dump.lines(of: editor)
            let starts = after.first?.starts ?? []
            record("\(face)Return at the end of a long revealed task: the task wraps 3 cells in still, the new line is revealed",
                   revealedWide.dropFirst().allSatisfy { abs($0 - (5 + 3 * Theme.advance)) < 0.3 } && revealedWide.count > 1
                    && typed.content.snapshot() == longTask + "\n" && after.first?.visible.hasPrefix("☐ long") == true
                    && starts.count > 1 && starts.dropFirst().allSatisfy { abs($0 - (5 + 3 * Theme.advance)) < 0.3 },
                   "before \(revealedWide.map { String(format: "%.1f", $0) }) after \(starts.map { String(format: "%.1f", $0) })")
        }

        // A column other than the last does not fit: still a grid, and that column's cells wrap
        // inside it. A table whose rows end differently is shown without a grid.
        let middle = drawn("| a | \(words)| c |\n|---|---|---|\n| x | y | z |\n")
        record("\(face)a table whose middle column does not fit keeps its grid and wraps that cell",
               gridHolds(middle, rows: 3) && row(middle, 2)?.visible == "" && row(middle, 2)?.height == Shapes.ruleHeight
                && (row(middle, 1)?.height ?? 0) > rowHeight && row(middle, 3)?.height == rowHeight
                && row(middle, 3)?.visible == "│ x │ y │ z │", show(middle))
        let mixed = drawn("| a | b |\n|---|---|\n| c | d\n")
        record("\(face)a table whose rows end differently is not a grid", mixed.allSatisfy { $0.gridLines.isEmpty }
                && row(mixed, 3)?.visible == "| c | d", show(mixed))
    }

    /// Quotes drawn with a bar, code fences not drawn, taller table rows, room above headings.
    private static func blocks(_ face: String) {
        func heights(_ text: String, caret: Int? = nil) -> [CGFloat] { drawn(text, caret: caret).map(\.height) }
        func line(_ lines: [Dump.Line], _ number: Int) -> Dump.Line? { number <= lines.count ? lines[number - 1] : nil }

        // Quotes: a bar on every line of the quote, its empty lines too.
        let quote = drawn("> a\n>\n> b\n")
        record("\(face)a quote: a bar on each of its lines, the empty one too",
               quote.prefix(3).map(\.visible) == ["┃ a", "┃", "┃ b"], quote.map(\.visible).joined(separator: " / "))

        // A fence line uses the normal line height, hidden or shown as typed under the caret.
        let fence = "Before\n```swift\nlet x = 1\n```\nAfter\n"
        let fenceHeights = heights(fence)
        record("\(face)code block: its fence lines show nothing of their text, and every line is 20 pt",
               fenceHeights.prefix(5) == [Theme.lineHeight, Theme.lineHeight, Theme.lineHeight, Theme.lineHeight, Theme.lineHeight]
                && drawn(fence)[1].visible.isEmpty && drawn(fence)[3].visible.isEmpty, "\(fenceHeights)")
        record("\(face)code block, caret on the opening fence: 20 pt, as typed",
               heights(fence, caret: 9)[1] == Theme.lineHeight && line(drawn(fence, caret: 9), 2)?.visible == "```swift", "\(heights(fence, caret: 9))")
        let listed = drawn("- item\n\n  ```\n  code\n  ```\n")
        record("\(face)code block in a list item: its fence lines show nothing, the indent before them too",
               line(listed, 3)?.height == Theme.lineHeight && line(listed, 3)?.visible == ""
                && line(listed, 5)?.height == Theme.lineHeight, listed.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        let quotedFence = drawn("> ```\n> code\n> ```\n")
        record("\(face)code block in a quote: the bar goes on, the fence lines show nothing else",
               quotedFence.prefix(3).map(\.visible) == ["┃", "┃ code", "┃"] && line(quotedFence, 1)?.height == Theme.lineHeight,
               quotedFence.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        let open = drawn("```\n**a**\n")
        record("\(face)a code block left open: its fence line shows nothing, its code as typed",
               line(open, 1)?.height == Theme.lineHeight && line(open, 2)?.visible == "**a**", open.map(\.visible).joined(separator: " / "))

        // Only what the parser takes for a fence is hidden. A line that only looks like one is code.
        let longer = drawn("````\ncode\n```\n")
        record("\(face)three backticks inside a block opened with four are code, shown and 20 pt",
               line(longer, 3)?.visible == "```" && line(longer, 3)?.height == Theme.lineHeight && line(longer, 1)?.visible == "",
               longer.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        let deep = drawn("```\ncode\n    ```\n")
        record("\(face)a closing fence indented four spaces is code, shown and 20 pt",
               line(deep, 3)?.visible == "    ```" && line(deep, 3)?.height == Theme.lineHeight,
               deep.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        let indented = drawn("Text\n\n    ```\n    x\n")
        record("\(face)backticks at the start of an indented code block are code, shown and 20 pt",
               line(indented, 3)?.visible == "    ```" && line(indented, 3)?.height == Theme.lineHeight,
               indented.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        func shown(_ text: String) -> String { drawn(text).map { "\($0.visible)|\(Int($0.height))" }.joined(separator: " / ") }
        for (name, text, expected) in [
            ("an indented code block with blank lines after it: its backticks are code", "Text\n\n    ```\n    x\n\n\n",
             "Text|20 / |20 /     ```|20 /     x|20 / |20 / |20"),
            ("a fence with only an empty line after it, at the end: the fence is hidden", "```\n\n", "|20 / |20"),
            ("a code line that repeats the opening fence is code, the fences are hidden", "```js\n```js\n```\n", "|20 / ```js|20 / |20"),
            ("an indented code block in a list item: its backticks are code", "- item\n\n      ```\n      x\n",
             "• item|20 / |20 /       ```|20 /       x|20"),
            ("an indented code block in a quote: its backticks are code", "> Text\n>\n>     ```\n>     x\n",
             "┃ Text|20 / ┃|20 / ┃     ```|20 / ┃     x|20"),
            ("a longer closing fence closes: hidden", "~~~\ncode\n~~~~\n", "|20 / code|20 / |20"),
            ("a block left open, blank lines at its end: only the opening fence is hidden", "```\ncode\n\n\n", "|20 / code|20 / |20 / |20"),
            ("an indented code block whose last line is a > : its backticks are code", "Text\n\n    ```\n    >\n",
             "Text|20 / |20 /     ```|20 /     >|20"),
            ("the same in a quote", "> Text\n>\n>     ```\n>     >\n", "┃ Text|20 / ┃|20 / ┃     ```|20 / ┃     >|20"),
            ("a fenced block in a quote with an empty quote line at its end, open: the fence hidden", "> ```\n> code\n>\n",
             "┃|20 / ┃ code|20 / ┃|20"),
        ] {
            record("\(face)\(name)", shown(text).hasPrefix(expected), shown(text))
        }
        let longInfo = drawn("```swift " + String(repeating: "a", count: 220) + "\ncode\n```\n")
        record("\(face)a fence line with a long info string is one line, not several",
               line(longInfo, 1)?.height == Theme.lineHeight && line(longInfo, 1)?.visible == "",
               longInfo.map { "\($0.visible.prefix(10)) h\($0.height)" }.joined(separator: " / "))
        // In a quote in a quote, the bars of a fence line are where they are on the code line.
        let nested = "> > ```\n> > code\n> > ```\n"
        let nestedDocument = Document()
        if (try? nestedDocument.load(Data(nested.utf8), name: "check.md")) != nil {
            let editor = PlainEditorView(content: nestedDocument.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            let source = nested as NSString
            let fenceSecond = Dump.x(of: 2, in: editor.layoutManager)
            let codeSecond = Dump.x(of: source.range(of: "> code").location, in: editor.layoutManager)
            let lines = Dump.lines(of: editor)
            record("\(face)a fence line in a quote in a quote: its bars where the code line has them, the line 20 pt",
                   abs(fenceSecond - codeSecond) < 0.3 && lines.first?.height == Theme.lineHeight && lines.first?.visible == "┃┃",
                   String(format: "second bar at %.1f on the fence line, %.1f on the code line; ", fenceSecond, codeSecond)
                    + lines.map { "\($0.visible) h\($0.height)" }.joined(separator: " / "))
        }

        // Headings: room above, more for a higher level; the same with the caret on them.
        let levels = "# One\n\ntext\n\n## Two\n\n### Three\n\n#### Four\n"
        let levelHeights = heights(levels)
        // Level 1 to 3 lines are also taller by the step their text is larger: 8, 4 and 2 pt (21, 17, 15 pt text).
        record("\(face)headings: 16 pt above level 1, 12 above level 2, 8 above levels 3 and more, nothing above text",
               levelHeights.count >= 9 && levelHeights[0] == 44 && levelHeights[2] == 20 && levelHeights[4] == 36
                && levelHeights[6] == 30 && levelHeights[8] == 28, "\(levelHeights)")
        record("\(face)a heading with the caret on it keeps its room above", heights(levels, caret: 2).first == 44,
               "\(heights(levels, caret: 2))")
        let underlined = heights("Title\n=====\n\nSub\n---\n")
        record("\(face)underlined headings: level 1 and level 2 room above their text line",
               underlined.count >= 5 && underlined[0] == 44 && underlined[1] == 20 && underlined[3] == 36, "\(underlined)")
        let longHeading = drawn("## " + String(repeating: "A heading long enough to wrap ", count: 6) + "\n")
        record("\(face)a heading that wraps has the room above its first drawn line only",
               longHeading.first.map { $0.starts.count > 1 && $0.height == CGFloat($0.starts.count) * (Theme.lineHeight + 4) + 12 } == true,
               longHeading.first.map { "\($0.starts.count) lines, \($0.height) pt" } ?? "")

        // Table rows: 5 pt above and below the text, however many lines a row takes; the last pipe of a
        // row whose cell wraps never takes a line of its own.
        var table = "| Key | What |\n|---|---|\n"
        for length in 60..<220 { table += "| k | " + String(repeating: "word ", count: length / 5) + "abcde".prefix(length % 5 + 1) + " |\n" }
        let rows = drawn(table).filter { !$0.gridLines.isEmpty && $0.number != 2 }
        let wrong = rows.filter { $0.height != CGFloat(max($0.starts.count, 1)) * Theme.lineHeight + 2 * Theme.tableRowPadding }
        record("\(face)every row of a grid is its lines plus 10 pt", rows.count > 60 && wrong.isEmpty,
               wrong.prefix(3).map { "line \($0.number): \($0.starts.count) lines, \($0.height) pt" }.joined(separator: "; "))
        // The last drawn line of each row holds some of its text, not only its last pipe and blanks.
        let document = Document()
        if (try? document.load(Data(table.utf8), name: "check.md")) != nil {
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            let layout = editor.layoutManager
            let text = table as NSString
            var lone: [Int] = []
            var number = 0
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]) {
                _, range, _, _ in
                number += 1
                guard number > 2, range.length > 0 else { return }
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var fragment = NSRange()
                _ = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: &fragment)
                let characters = layout.characterRange(forGlyphRange: NSIntersectionRange(fragment, glyphs), actualGlyphRange: nil)
                let tail = text.substring(with: characters).trimmingCharacters(in: CharacterSet(charactersIn: " |"))
                if tail.isEmpty { lone.append(number) }
            }
            record("\(face)the last pipe of a row whose cell wraps is never alone on a drawn line", lone.isEmpty,
                   "rows \(lone.prefix(5)) end with a line that holds only their pipe")
        }
    }

    /// A text with a table is replaced by one without (a reload): nothing of the old grid is drawn.
    /// And drawing the top of a very long table lays out the top, not the whole table.
    private static func gridLifecycle() {
        let document = Document()
        let table = "| a | b |\n|---|---|\n| c | d |\n"
        guard (try? document.load(Data(table.utf8), name: "check.md")) != nil else {
            return record("load the table for the grid reload check", false, "could not load the table")
        }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        let before = document.content.grids.count
        let plain = String(repeating: "Plain text that is long enough to stand where the table was. ", count: 8) + "\n"
        guard (try? document.load(Data(plain.utf8), name: "check.md")) != nil else {
            return record("reload the grid check as plain text", false, "could not load the replacement text")
        }
        record("a table reloaded as plain text: the old grid is gone", before == 1 && document.content.grids.isEmpty
                && Dump.lines(of: editor).allSatisfy { $0.gridLines.isEmpty }, "grids \(before) -> \(document.content.grids.count)")

        var long = "| Key | Value |\n|---|---|\n"
        for row in 1...8000 { long += "| row \(row) | value \(row) |\n" }
        let big = Document()
        guard (try? big.load(Data(long.utf8), name: "check.md")) != nil else {
            return record("load the 8,000-row table for the grid drawing check", false, "could not load the table")
        }
        let bigEditor = PlainEditorView(content: big.content, frame: NSRect(x: 0, y: 0, width: 760, height: 600))
        let view = bigEditor.textView
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: NSRect(x: 0, y: 0, width: 760, height: 600)) else {
            return record("create a bitmap for the grid drawing check", false, "no bitmap returned")
        }
        let started = DispatchTime.now().uptimeNanoseconds
        view.cacheDisplay(in: NSRect(x: 0, y: 0, width: 760, height: 600), to: bitmap)
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        let laidOut = bigEditor.layoutManager.firstUnlaidCharacterIndex()
        let length = big.content.storage.length
        record("a table of 8,000 rows: drawing its top lays out its top only",
               big.content.grids.count == 1 && laidOut < length / 10,
               String(format: "laid out to %d of %d characters, %.0f ms", laidOut, length, milliseconds))
    }

    /// The font changes under an open text: the result is drawn as if the text had been opened in that font.
    private static func switching() {
        let text = "# T\n\nA **b** `c` 👍\n\n- item\n\n| **Déjà** | x |\n|---|---|\n| a | bbbbbbbb |\n"
        let document = Document()
        guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        func picture() -> String {
            Dump.lines(of: editor).map { "\(runs($0)) \($0.edges.map { String(format: "%.1f", $0) })" }.joined(separator: "\n")
        }
        let monoBefore = picture()
        Theme.use(.sans)
        document.content.faceChanged()
        let switched = picture()
        let opened = drawn(text)
        let openedPicture = opened.map { "\(runs($0)) \($0.edges.map { String(format: "%.1f", $0) })" }.joined(separator: "\n")
        record("switching an open text to System Sans draws it as if opened in System Sans", switched == openedPicture,
               "\(switched)\n  vs\n\(openedPicture)")
        Theme.use(.mono)
        document.content.faceChanged()
        record("switching back to System Mono draws it as before", picture() == monoBefore, picture())
        record("switching fonts does not change the text", document.content.snapshot() == text, document.content.snapshot())
    }

    /// A font switch with a selection over several lines, from above the window, that starts on a
    /// line with a hidden link: the same line stays at the top. In a window that is never shown.
    private static func switchingKeepsPlace() {
        var text = "# Place\n\n"
        for line in 1...200 {
            text += line == 20
                ? "Line 20 has [a link](https://example.com/" + String(repeating: "long/path/", count: 30) + ") in it.\n"
                : "Line \(line) holds enough words to run past the width of the window in the mono font, and it still fits on one line in sans.\n"
        }
        let document = Document()
        guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return }
        document.makeWindowControllers()
        NSDocumentController.shared.addDocument(document)
        defer {
            NSDocumentController.shared.removeDocument(document)
            document.editorController?.window?.close()
        }
        guard let controller = document.editorController else { return }
        let source = text as NSString
        let start = source.range(of: "Line 20 has").location + 3
        let span = NSRange(location: start, length: source.range(of: "Line 45 holds").location - start)
        // Laid out to the end, so the window can be scrolled that far before it is ever shown.
        controller.editor.layoutManager.ensureLayout(for: controller.editor.container)
        controller.textView.sizeToFit()
        // As after a first click: from then on the caret's line is revealed.
        controller.textView.arm(caret: 0)
        controller.restore(EditorWindowController.Place(topLine: 40, offset: 0, caretLine: 0, caretColumn: 0))
        controller.textView.setSelectedRange(span)
        let before = controller.place()
        Fonts.choose(.sans)
        let sans = controller.place()
        let sansSelection = controller.textView.selectedRange()
        Fonts.choose(.mono)
        let mono = controller.place()
        record("font switch with a selection over several lines from above the window: the same line stays at the top",
               before.topLine == 40 && sans.topLine == before.topLine && mono.topLine == before.topLine
                && sansSelection == span && controller.textView.selectedRange() == span && document.content.snapshot() == text,
               "top \(before.topLine) -> sans \(sans.topLine) -> mono \(mono.topLine), selection \(sansSelection)")
    }

    /// The choice is read from the defaults at launch; nothing stored is System Mono.
    private static func storing() {
        let name = "com.clementrog.plain.check-\(ProcessInfo.processInfo.processIdentifier)"
        guard let defaults = UserDefaults(suiteName: name) else { return }
        defer { defaults.removePersistentDomain(forName: name) }
        let empty = Fonts.stored(in: defaults)
        Fonts.store(.sans, in: defaults)
        let sans = Fonts.stored(in: defaults)
        record("font choice: nothing stored is System Mono, System Sans is read back as it was stored before", empty == .mono && sans == .sans
                && defaults.string(forKey: Fonts.key) == "sans", "\(empty) \(sans)")
        for face in Fonts.system + [.family("Georgia")] {
            Fonts.store(face, in: defaults)
            record("font choice: \(face.name) is read back", Fonts.stored(in: defaults) == face, "\(Fonts.stored(in: defaults))")
        }
        // A family that is not on the Mac, chosen before, or gone while Plain runs.
        defer { Theme.use(.mono) }
        for name in ["No Such Family", ""] {
            Fonts.store(.family(name), in: defaults)
            Theme.use(.sans)
            Theme.use(Fonts.stored(in: defaults))
            record("font choice: \(name.debugDescription), not on this Mac, is drawn in System Mono and stays the choice",
                   Theme.face == .mono && Theme.isMono && Theme.font.familyName == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).familyName
                    && Fonts.stored(in: defaults) == .family(name), "\(Theme.face)")
        }
    }

    /// The system's fonts are the very ones of before there were others, and a family without a bold or an italic
    /// has both made up for, which take no more room.
    private static func made() {
        /// The text, the bold, the italic and the bold italic of a line, as they are in a page.
        func cuts() -> [[NSAttributedString.Key: Any]] {
            let text = "p **b** *i* ***x***\n", document = Document()
            try? document.load(Data(text.utf8), name: "check.md")
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            return withExtendedLifetime(editor) {
                ["p", "b", "i", "x"].map { document.content.storage.attributes(at: (text as NSString).range(of: $0).location, effectiveRange: nil) }
            }
        }
        func fonts(_ cuts: [[NSAttributedString.Key: Any]]) -> [NSFont?] { cuts.map { $0[.font] as? NSFont } }
        defer { Theme.use(.mono) }
        for (face, regular, bold) in [(Theme.Face.mono, NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)),
                                      (.sans, NSFont.systemFont(ofSize: 13), NSFont.systemFont(ofSize: 13, weight: .bold))] {
            Theme.use(face)
            let drawn = cuts(), own = [regular, bold] + [regular, bold].map { NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask) }
            record("\(face.name): its four fonts are the system's own", fonts(drawn) == own
                    && drawn.allSatisfy { $0[.strokeWidth] == nil && $0[.obliqueness] == nil }, "\(fonts(drawn))")
        }
        for (face, hasBold, hasItalic) in [(Theme.Face.serif, true, true), (.rounded, true, false), (.family("Georgia"), true, true),
                                           (.family("Menlo"), true, true), (.family("Monaco"), false, false), (.family("Impact"), false, false)] {
            Theme.use(face)
            let drawn = cuts(), font = fonts(drawn)
            func width(_ cut: Int) -> CGFloat { ("Plain" as NSString).size(withAttributes: drawn[cut]).width }
            record("\(face.name): bold and italic apart from the plain text, \(hasBold ? "its own" : "a made") bold, \(hasItalic ? "its own" : "a made") italic",
                   Theme.face == face && (font[1] != font[0]) == hasBold && (font[2] != font[0]) == hasItalic
                    && drawn.map { $0[.strokeWidth] != nil } == [false, !hasBold, false, !hasBold]
                    && drawn.map { $0[.obliqueness] != nil } == [false, false, !hasItalic, !hasItalic]
                    && (hasBold || width(1) == width(0)) && (hasItalic || width(2) == width(0)), "\(font) \(drawn.map { [$0[.strokeWidth], $0[.obliqueness]] })")
        }
        Theme.use(.family("Futura"))
        let futura = cuts(), own = fonts(futura)
        record("Futura, with an italic and no bold one: bold italic is its bold, slanted", Theme.face == .family("Futura") && own[2] != own[0] && own[3] == own[1]
                && own[1] != own[0] && futura[3][.obliqueness] != nil && futura[2][.obliqueness] == nil, "\(own)")
        let isMono = ["Menlo", "Monaco", "Courier New", "Andale Mono", "PT Mono", "Georgia", "Impact", "Helvetica"].map { name -> Bool in
            Theme.use(.family(name))
            return Theme.isMono
        }
        record("a family is mono by the width of its letters", isMono == [true, true, true, true, true, false, false, false], "\(isMono)")
    }

    /// Copy puts the Markdown source on the pasteboard, hidden markers included.
    /// A pasteboard of its own keeps the real clipboard intact.
    private static func copying() {
        let text = SelfTest.editingText
        let document = Document()
        guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 828, height: 600))
        let board = NSPasteboard(name: NSPasteboard.Name("plain-check-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        editor.textView.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))
        let types = editor.textView.writablePasteboardTypes
        let wrote = editor.textView.writeSelection(to: board, types: types)
        record("copy copies the Markdown source, hidden markers included", wrote && board.string(forType: .string) == text,
               "wrote \(wrote), types \(types.map(\.rawValue)), got \(String(describing: board.string(forType: .string)?.prefix(40)))")
        let link = (text as NSString).range(of: "[a long link text")
        editor.textView.setSelectedRange(NSRange(location: link.location - 4, length: 30))
        _ = editor.textView.writeSelection(to: board, types: types)
        record("copy of a part with hidden markers copies those markers too",
               board.string(forType: .string) == (text as NSString).substring(with: NSRange(location: link.location - 4, length: 30)),
               String(describing: board.string(forType: .string)))
    }

    /// What a code block's copy button copies, and where the button is.
    /// The column: about 80 characters of the font of the text, centred with even margins on a wider
    /// window; a narrower window uses its whole width. A table's lines start at the column's left edge
    /// and may take the room up to the right margin of the window. A switch of font fits the column.
    /// Where the column starts in a view this wide, from the left of its text container.
    static func columnLeft(_ width: CGFloat) -> CGFloat {
        max(0, ((width - 2 * Theme.textInset.width - 10 - Theme.columnWidth) / 2).rounded(.down))
    }

    private static func column() {
        let text = "text\n\n| a | b |\n|---|---|\n| c | d |\n"
        /// Where the first line of text starts and how wide it may be, and the room of the table's last row.
        func measure(_ editor: PlainEditorView) -> (left: CGFloat, right: CGFloat, line: CGFloat, table: CGFloat) {
            editor.layoutManager.ensureLayout(for: editor.container)
            let view = editor.textView, padding = editor.container.lineFragmentPadding
            func fragment(_ index: Int) -> NSRect {
                editor.layoutManager.lineFragmentRect(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil)
            }
            let first = fragment(0), row = fragment((text as NSString).length - 3)
            let left = view.textContainerOrigin.x + first.minX + padding, line = first.width - 2 * padding
            return (left, view.bounds.width - left - line, line, row.width - 2 * padding)
        }
        var documents: [Document] = []
        func editor(width: CGFloat) -> PlainEditorView {
            let document = Document()
            try? document.load(Data(text.utf8), name: "check.md")
            documents.append(document)
            return PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 400))
        }
        let wide = editor(width: 1100), mono = measure(wide)
        record("column: in a 1100 pt window, 80 cells of the mono font, centred",
               abs(mono.line / Theme.advance - 80) < 0.3 && abs(mono.left - mono.right) <= 1, "\(mono)")
        record("column: a table's lines start at the column's left edge and reach the right margin of the window",
               abs(mono.table - (wide.textView.bounds.width - mono.left - Theme.textInset.width - 5)) < 1, "\(mono)")
        // A table typed after the text was opened: its lines take the wide room once it is styled.
        let typed = editor(width: 1100)
        typed.textView.setSelectedRange(NSRange(location: 0, length: 0))
        typed.textView.insertText("| x | y |\n|---|---|\n| z | w |\n\n", replacementRange: NSRange(location: 0, length: 0))
        typed.content.restyleNow()
        typed.layoutManager.ensureLayout(for: typed.container)
        let typedRow = typed.layoutManager.lineFragmentRect(forGlyphAt: typed.layoutManager.glyphIndexForCharacter(at: 22), effectiveRange: nil)
        let typedText = typed.layoutManager.lineFragmentRect(forGlyphAt: typed.layoutManager.glyphIndexForCharacter(at: 31), effectiveRange: nil)
        record("column: a table typed in takes the room of the window, the text after it keeps to the column",
               abs(typedRow.width - 10 - mono.table) < 1 && abs(typedText.width - 10 - mono.line) < 1, "row \(typedRow), text \(typedText)")
        let narrow = measure(editor(width: 600))
        record("column: a narrower window uses its whole width, the margins as before",
               narrow.left == Theme.textInset.width + 5 && narrow.right == narrow.left && narrow.table == narrow.line, "\(narrow)")
        Theme.use(.sans)
        defer { Theme.use(.mono) }
        let sans = measure(editor(width: 1100))
        let average = ("The quick brown fox jumps over the lazy dog, and reads a line of plain prose." as NSString)
            .size(withAttributes: [.font: Theme.font]).width / 77
        record("column: in System Sans, 80 of its average characters, centred",
               abs(sans.line / average - 80) < 0.3 && abs(sans.left - sans.right) <= 1 && sans.line < mono.line, "\(sans)")
        // View > Font on an open view: its column takes the new width.
        Theme.use(.mono)
        let open = editor(width: 1100)
        PlainEditorView.font = .systemSans
        let switched = measure(open).line
        PlainEditorView.font = .systemMono
        let back = measure(open).line
        record("column: a switch of font fits the column of an open view to it, and back",
               abs(switched - sans.line) < 0.5 && abs(back - mono.line) < 0.5, "sans \(switched), mono \(back)")
    }

    /// Space above an item that directly follows another item in the same list.
    private static func listRoom(_ face: String) {
        func heights(_ text: String, caret: Int? = nil) -> [CGFloat] { drawn(text, caret: caret).map(\.height) }
        let gap = Theme.itemSpace, line = Theme.lineHeight
        let tight = heights("- one\n- two\n- three " + String(repeating: "long enough to wrap ", count: 8) + "\n")
        record("\(face)list: an item right under another has 4 pt above it, its wrapped lines none",
               tight.count == 3 && tight[0] == line && tight[1] == line + gap && tight[2] > 2 * line
                && (tight[2] - gap).truncatingRemainder(dividingBy: line) == 0, "\(tight)")
        let loose = heights("1. one\n\n2. two\n")
        record("\(face)list: an item after a blank line gets no more room", loose == [line, line, line], "\(loose)")
        let nested = heights("- one\n  - inner\n- two\n")
        record("\(face)list: the first item of a list inside an item has none, the next item of the outer list has it",
               nested == [line, line, line + gap], "\(nested)")
        let other = heights("- one\n* other list\n> - a\n> - b\n")
        record("\(face)list: a list with another marker is another list; items in a quote have the room too",
               other == [line, line, line, line + gap], "\(other)")
        let tasks = "- [ ] one\n- [ ] two " + String(repeating: "long enough to wrap ", count: 8) + "\n- [x] three\n"
        let onTask = heights(tasks, caret: 12)
        record("\(face)list: tasks have the room, with the caret on one too",
               heights(tasks).count == 3 && heights(tasks)[1] > 2 * line && (heights(tasks)[1] - gap).truncatingRemainder(dividingBy: line) == 0
                && heights(tasks)[2] == line + gap && onTask.count == 3 && onTask[2] == line + gap
                && (onTask[1] - gap).truncatingRemainder(dividingBy: line) == 0, "\(heights(tasks)) / caret \(onTask)")
        // The caret leaves a task line: its paragraph is set again, with its room.
        let document = Document()
        try? document.load(Data(tasks.utf8), name: "check.md")
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        editor.textView.arm(caret: 12)
        editor.textView.arm(caret: 2)
        let left = Dump.lines(of: editor).map(\.height)
        record("\(face)list: a task line the caret left keeps its room", left.count == 3 && left[1] == heights(tasks)[1] && left[2] == line + gap,
               "\(left) vs \(heights(tasks))")
    }

    /// View > Bigger and Smaller. What is measured from the text follows its size.
    private static func sizes() {
        defer { PlainEditorView.fontSize = Theme.actualSize }
        let text = "# One\n\ntext\n\n- a\n- b\n\n| a | b |\n|---|---|\n| c | d |\n\n```\ncode\n```\n"
        let document = Document()
        try? document.load(Data(text.utf8), name: "check.md")
        let open = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 2400, height: 400))
        func lineWidth() -> CGFloat {
            open.layoutManager.ensureLayout(for: open.container)
            let index = (text as NSString).range(of: "text").location
            return open.layoutManager.lineFragmentRect(forGlyphAt: open.layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil).width
                - 2 * open.container.lineFragmentPadding
        }
        let atThirteen = Dump.lines(of: open).map(\.height)
        for (size, lineHeight) in [(CGFloat(11), CGFloat(17)), (24, 37), (13, 20)] {
            PlainEditorView.fontSize = size
            let lines = Dump.lines(of: open)
            let heights = lines.map(\.height)
            let pad = Theme.tableRowPadding
            let font = document.content.storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont
            record("size \(Int(size)): the lines of an open view are \(Int(lineHeight)) pt, a heading, an item, a table row and a fence line in step",
                   Theme.lineHeight == lineHeight && heights.count >= 14 && heights[2] == lineHeight
                    && heights[0] == Theme.scaled(16) + lineHeight + Theme.scaled(8) && heights[5] == lineHeight + Theme.scaled(4)
                    && heights[9] == lineHeight + 2 * pad && pad == Theme.scaled(5) && heights[11] == lineHeight
                    && heights[12] == lineHeight && font?.pointSize == size + Theme.scaled(8),
                   "\(heights), pad \(pad), heading font \(font?.pointSize ?? 0)")
            record("size \(Int(size)): the column is still 80 characters", abs(lineWidth() / Theme.advance - 80) < 0.3,
                   "\(lineWidth()) / \(Theme.advance)")
            let fresh = drawn(text).map(\.height)
            record("size \(Int(size)): a view made now draws the same", fresh == heights, "\(fresh) vs \(heights)")
            let rows = lines.filter { !$0.gridLines.isEmpty }
            record("size \(Int(size)): the table's grid is lined up", rows.count == 3 && rows.allSatisfy { $0.gridLines == rows[0].gridLines },
                   "\(rows.map(\.gridLines))")
        }
        record("size: back at 13, everything as it was", Dump.lines(of: open).map(\.height) == atThirteen && document.content.snapshot() == text,
               "\(Dump.lines(of: open).map(\.height)) vs \(atThirteen)")
    }

    /// Where a click ticks a task: around its box, never on the first letter of the task, nor on the line above or below.
    private static func taskBoxes(_ face: String) {
        let text = "- [ ] one\n- [x] two\n  - [ ] three\n1. [ ] four\n\n> - [ ] five\n> - [ ] six\n\nText\n"
        let others = text.replacingOccurrences(of: "[x]", with: "[-]").replacingOccurrences(of: "[ ]", with: "[x]").replacingOccurrences(of: "[-]", with: "[ ]")
        defer { PlainEditorView.fontSize = Theme.actualSize }
        for size in [11, Theme.actualSize, 24] {
            PlainEditorView.fontSize = size
            /// Each word, with the mark of its task, the box drawn over its brackets, where a click ticks it, its first letter and its line.
            func tasks(_ text: String) -> [(word: String, mark: Int, drawn: NSRect, hit: (mark: Int, rect: NSRect)?, first: CGFloat, line: NSRect, onLetter: Bool)] {
                let document = Document()
                guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return [] }
                let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 860, height: 600)), view = editor.textView
                let layout = editor.layoutManager, origin = view.textContainerOrigin
                layout.ensureLayout(for: editor.container)
                return ["one", "two", "three", "four", "five", "six"].map { word in
                    let letter = (text as NSString).range(of: "] " + word).location + 2, glyph = layout.glyphIndexForCharacter(at: letter)
                    let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: origin.y)
                    // Where the letter is: its bounds take in how far the letters of its font reach.
                    let first = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x + origin.x
                    let brackets = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: letter - 4, length: 3), actualCharacterRange: nil),
                                                       in: editor.container).offsetBy(dx: origin.x, dy: origin.y)
                    let side = Theme.scaled(12), drawn = NSRect(x: (brackets.midX - side / 2).rounded(), y: line.midY - side / 2, width: side, height: side)
                    return (word, letter - 3, drawn, view.taskBox(at: NSPoint(x: drawn.midX, y: drawn.midY)), first, line,
                            view.taskBox(at: NSPoint(x: first, y: line.midY)) != nil)
                }
            }
            let now = tasks(text), ticked = tasks(others)
            let wrong = now.filter { task in
                guard let hit = task.hit, hit.mark == task.mark else { return true }
                return !hit.rect.contains(task.drawn) || hit.rect.width < task.drawn.width + 4 || hit.rect.maxX >= task.first || task.onLetter
                    || hit.rect.minY < task.line.minY || hit.rect.maxY > task.line.maxY
            }
            record("\(face)task boxes at \(Int(size)) pt: a click on a box or just around it is its own, never on the first letter or another line",
                   now.count == 6 && wrong.isEmpty, "\(wrong)")
            let moved = zip(now, ticked).filter { $0.drawn != $1.drawn || $0.first != $1.first || $0.line != $1.line }
            record("\(face)task boxes at \(Int(size)) pt: a tick moves neither the box, the words nor the line", ticked.count == 6 && moved.isEmpty, "\(moved)")
        }
    }

    private static func copyButtons() {
        func copied(_ text: String) -> [String] { Styler.style(text).codeBlocks.map(\.copied) }
        for (name, text, expected) in [
            ("a fenced block: its code, without the fences and the last line ending",
             "Intro\n\n```swift\nlet x = 1\nprint(x)\n```\n\nAfter\n", ["let x = 1\nprint(x)"]),
            ("a block between tildes", "~~~\na\n~~~\n", ["a"]),
            ("a block in a quote: without the > of the quote", "> ```sh\n> ./build.sh\n>   two\n> ```\n", ["./build.sh\n  two"]),
            ("a block in a list item: without the indent of the item", "1. item\n\n   ```\n   in list\n     deeper\n   ```\n",
             ["in list\n  deeper"]),
            ("an indented block: without its four spaces", "Para\n\n    code one\n      code two\n", ["code one\n  code two"]),
            ("a block left open at the end of a text with no final line ending", "```\nopen\nend", ["open\nend"]),
            ("blank lines inside a block are kept, only the last line ending goes", "```\na\n\nb\n\n```\n", ["a\n\nb\n"]),
            ("Windows line endings: the code's lines, as the parser gives them, end with \\n", "```\r\na\r\nb\r\n```\r\n", ["a\nb"]),
            ("accents and emoji", "```\nDéjà vu 👍\n```\n", ["Déjà vu 👍"]),
            ("after front matter", "---\ntitle: x\n---\n\n```\nfm\n```\n", ["fm"]),
            ("after math, read a second time: the code as typed", "$x$ and **b**\n\n```\n$a$ **b**\n```\n", ["$a$ **b**"]),
            ("two blocks, in order", "```\none\n```\n\ntext\n\n```\ntwo\n```\n", ["one", "two"]),
            ("no block in a fenced-looking line of inline code", "Use ```x``` here\n", []),
        ] {
            let got = copied(text)
            record("copy button: \(name)", got == expected, "got \(got.map(\.debugDescription)) want \(expected.map(\.debugDescription))")
        }
        let emoji = "👍 é\n\n> ```\n> x\n> ```\n"
        let start = (emoji as NSString).range(of: "> ```").location
        let blocks = Styler.style(emoji).codeBlocks
        record("copy button: a block covers its lines from the start of its fence line, counted in UTF-16 units",
               blocks.map(\.range) == [NSRange(location: start, length: (emoji as NSString).length - start)], "\(blocks.map(\.range))")
        let empty = Styler.style("```\n```\n\n```\n  \n```\n").codeBlocks
        record("copy button: a block with nothing but blanks in it has none",
               empty.count == 2 && empty.allSatisfy { !$0.hasCode }, "\(empty.map(\.code.debugDescription))")

        // Where the button is: at the right end of the band, level with the first line of code.
        let text = "Intro\n\n```swift\nlet x = 1\n```\n\n    indented\n\n```\n```\n"
        let document = Document()
        guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        let view = editor.textView
        let layout = editor.layoutManager
        func lineRect(_ needle: String) -> NSRect {
            let glyph = layout.glyphIndexForCharacter(at: (text as NSString).range(of: needle).location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        }
        let codeBlocks = document.content.codeBlocks
        // Measured on a laid-out text, as drawing is.
        layout.ensureLayout(for: editor.container)
        let rects = codeBlocks.map { view.copyButtonRect(for: $0) }
        let bandRight = lineRect("let x").maxX - editor.container.lineFragmentPadding
        let code = lineRect("let x"), indented = lineRect("    indented")
        record("copy button: one for a fenced block, one for an indented block, none for an empty block",
               codeBlocks.count == 3 && rects[0] != nil && rects[1] != nil && rects[2] == nil, "\(rects)")
        if codeBlocks.count == 3, let fenced = rects[0], let plain = rects[1] {
            let fence = lineRect("```swift")
            record("copy button: on the fence line, level with it, at the right end of the band",
                   fenced.minY == fence.minY && fence.height == Theme.lineHeight && fenced.height == Theme.lineHeight
                    && fenced.maxX == bandRight - CopyButton.margin,
                   "button \(fenced) fence line \(fence) band ends at \(bandRight)")
            record("copy button: on the first line of an indented block", plain.minY == indented.minY, "button \(plain) line \(indented)")
            record("copy button: a point inside it finds its block, a point on the code does not",
                   view.copyButton(at: NSPoint(x: fenced.midX, y: fenced.midY)) == codeBlocks[0]
                    && view.copyButton(at: NSPoint(x: code.minX + 30, y: code.midY)) == nil
                    && view.copyButton(at: NSPoint(x: fenced.midX, y: fenced.maxY + 2)) == nil, "")
            view.arm(caret: (text as NSString).range(of: "```swift").location + 2)
            layout.ensureLayout(for: editor.container)
            let opening = lineRect("```swift")
            record("copy button: with the caret on the fence line, shown as typed, it is level with that line",
                   view.copyButtonRect(for: codeBlocks[0])?.minY == opening.minY && opening.height == Theme.lineHeight,
                   "button \(String(describing: view.copyButtonRect(for: codeBlocks[0]))) fence line \(opening)")
        }
        record("copy button: the text is unchanged", document.content.snapshot() == text, "")
    }

    /// Every element of the table, in a mono font.
    private static func elements() {
        // Headings
        expect("heading: marker hidden, text bold, 21 pt", "# Title\n", visible: "Title", runs: "bold+21pt:Title")
        expect("heading, caret on the line: marker shown dimmed", "# Title\n", caret: 3,
               visible: "# Title", runs: "21pt+dim:# ¦bold+21pt:Title")
        expect("heading level 6: the size of the text", "###### Six\n", visible: "Six", runs: "bold:Six")
        expect("heading with a closing run of #: hidden like the opening one", "# Title ###\n", visible: "Title", runs: "bold+21pt:Title")
        expect("heading with a closing run of #, caret on the line: both shown dimmed", "# Title ###\n", caret: 3,
               visible: "# Title ###", runs: "21pt+dim:# ¦bold+21pt:Title¦21pt+dim: ###")
        expect("a # stuck to the last word is text", "# Title#\n", visible: "Title#", runs: "bold+21pt:Title#")
        expect("an escaped closing # is text", "# Title \\###\n", visible: "Title \\###", runs: "bold+21pt:Title \\###")
        expect("a heading made of a closing run only keeps its markers, dimmed", "# ##\n\ntext\n", visible: "# ##", runs: "21pt+dim:# ##")
        expect("heading level 3: 15 pt", "### Three\n", visible: "Three", runs: "bold+15pt:Three")
        expect("heading level 4: the size of the text, bold", "#### Four\n", visible: "Four", runs: "bold:Four")
        expect("not a heading without a space", "#NoSpace\n", visible: "#NoSpace", runs: "plain:#NoSpace")
        expect("a marker alone on its line is dimmed, not hidden", "#\n\ntext\n", visible: "#", runs: "21pt+dim:#")
        expect("heading with code and a link, 17 pt", "## A `c` [l](u)\n", visible: "A c l",
               runs: "bold+17pt:A ¦bold+17pt+background:c¦bold+17pt: ¦bold+17pt+link+underline:l")
        expect("underlined heading: text bold, the size of level 1", "Title\n=====\n", visible: "Title", runs: "bold+21pt:Title")
        expect("underlined heading: the underline row a rule", "Title\n=====\n", line: 2, visible: "───", runs: "rule:───")
        expect("underlined heading with dashes: the size of level 2, a rule under it", "Sub\n---\n", line: 2, visible: "───", runs: "rule:───")
        expect("underlined heading with dashes: its text", "Sub\n---\n", visible: "Sub", runs: "bold+17pt:Sub")
        expect("underlined heading, caret on the underline row: shown dimmed", "Title\n=====\n", caret: 8, line: 2,
               visible: "=====", runs: "dim:=====")
        expect("an underlined heading over two lines: both of its size", "Two\nlines\n=====\n", line: 2, visible: "lines",
               runs: "bold+21pt:lines")
        expect("underlined heading, caret on the text: nothing to reveal", "Title\n=====\n", caret: 2,
               visible: "Title", runs: "bold+21pt:Title")

        // Bold, italic, strikethrough
        let inline = "a **b** *i* ~~s~~ ***bi*** __u__ _e_\n"
        expect("bold, italic, strikethrough: markers hidden", inline, visible: "a b i s bi u e",
               runs: "plain:a ¦bold:b¦plain: ¦italic:i¦plain: ¦strike:s¦plain: ¦bold+italic:bi¦plain: ¦bold:u¦plain: ¦italic:e")
        expect("bold, italic, strikethrough, caret on the line in plain text: markers hidden", inline, caret: 0,
               visible: "a b i s bi u e",
               runs: "plain:a ¦bold:b¦plain: ¦italic:i¦plain: ¦strike:s¦plain: ¦bold+italic:bi¦plain: ¦bold:u¦plain: ¦italic:e")
        expect("bold, italic, strikethrough, caret in the bold: only its markers, dimmed", inline, caret: 4,
               visible: "a **b** i s bi u e",
               runs: "plain:a ¦dim:**¦bold:b¦dim:**¦plain: ¦italic:i¦plain: ¦strike:s¦plain: ¦bold+italic:bi¦plain: ¦bold:u¦plain: ¦italic:e")
        expect("bold, italic, strikethrough, caret in the struck text: only its markers", inline, caret: 14,
               visible: "a b i ~~s~~ bi u e",
               runs: "plain:a ¦bold:b¦plain: ¦italic:i¦plain: ¦dim:~~¦strike:s¦dim:~~¦plain: ¦bold+italic:bi¦plain: ¦bold:u¦plain: ¦italic:e")
        expect("bold and italic in one, caret inside: both markers", inline, caret: 22,
               visible: "a b i s ***bi*** u e",
               runs: "plain:a ¦bold:b¦plain: ¦italic:i¦plain: ¦strike:s¦plain: ¦dim:***¦bold+italic:bi¦dim:***¦plain: ¦bold:u¦plain: ¦italic:e")
        expect("bold over two lines, first line", "a **b\nc** d\n", visible: "a b", runs: "plain:a ¦bold:b")
        expect("bold over two lines, second line", "a **b\nc** d\n", line: 2, visible: "c d", runs: "bold:c¦plain: d")
        expect("escaped stars stay as typed", "\\*not\\* italic\n", visible: "\\*not\\* italic", runs: "plain:\\*not\\* italic")

        // Inline code
        expect("inline code: backticks hidden, faint background", "x `code` y\n", visible: "x code y",
               runs: "plain:x ¦background:code¦plain: y")
        expect("inline code, caret in it", "x `code` y\n", caret: 3, visible: "x `code` y",
               runs: "plain:x ¦dim:`¦background:code¦dim:`¦plain: y")
        expect("no Markdown inside inline code", "`**no**` and ``a`b``\n", visible: "**no** and a`b",
               runs: "background:**no**¦plain: and ¦background:a`b")

        // Links, bare URLs, images
        let link = "see [text](https://e.com/a) now\n"
        expect("link: only the text, link colour, underlined", link, visible: "see text now",
               runs: "plain:see ¦link+underline:text¦plain: now")
        expect("link, caret in its text: its markers shown, its address folded", link, caret: 6, visible: "see [text](…) now",
               runs: "plain:see ¦dim:[¦link+underline:text¦dim:](¦dim:…)¦plain: now")
        expect("link, caret inside its parentheses: its address shown in full", link, caret: (link as NSString).range(of: "https").location,
               visible: "see [text](https://e.com/a) now", runs: "plain:see ¦dim:[¦link+underline:text¦dim:](https://e.com/a)¦plain: now")
        expect("link, caret right before its closing parenthesis: its address shown in full", link,
               caret: (link as NSString).range(of: ") now").location,
               visible: "see [text](https://e.com/a) now", runs: "plain:see ¦dim:[¦link+underline:text¦dim:](https://e.com/a)¦plain: now")
        expect("link, caret right after it: its address folded", link, caret: (link as NSString).range(of: " now").location,
               visible: "see [text](…) now", runs: "plain:see ¦dim:[¦link+underline:text¦dim:](¦dim:…)¦plain: now")
        expect("link with a title and bold text", "[**b**](u \"t\")\n", visible: "b", runs: "bold+link+underline:b")
        expect("reference links", "[ref][r] and [r]\n\n[r]: https://e.com\n", visible: "ref and r",
               runs: "link+underline:ref¦plain: and ¦link+underline:r")
        expect("reference definition: as typed, its URL in the link colour", "[ref][r] and [r]\n\n[r]: https://e.com\n",
               line: 3, visible: "[r]: https://e.com", runs: "plain:[r]: ¦link:https://e.com")
        expect("bare URL: as typed, link colour", "go https://e.com/x. Now\n", visible: "go https://e.com/x. Now",
               runs: "plain:go ¦link:https://e.com/x¦plain:. Now")
        expect("bare URL in brackets keeps its parenthesis rule", "(see https://e.com/a_(b))\n",
               visible: "(see https://e.com/a_(b))", runs: "plain:(see ¦link:https://e.com/a_(b)¦plain:)")
        expect("URL in angle brackets: as typed, link colour", "<https://e.com>\n", visible: "<https://e.com>",
               runs: "link:<https://e.com>")
        expect("image: only the alt, shown like a link", "an ![alt](a.png) here\n", visible: "an alt here",
               runs: "plain:an ¦link+underline:alt¦plain: here")
        expect("image, caret in its alt: its source folded", "an ![alt](a.png) here\n", caret: 6, visible: "an ![alt](…) here",
               runs: "plain:an ¦dim:![¦link+underline:alt¦dim:](¦dim:…)¦plain: here")
        expect("a link with no text is dimmed, not hidden", "[](https://e.com)\n", visible: "[](https://e.com)",
               runs: "dim:[](https://e.com)")

        // Lists and tasks: a bullet for - * +, a box for a task, numbers as typed.
        let list = "- one\n* two\n+ three\n1. four\n- [ ] open\n- [x] done\n"
        for (index, (visible, runs)) in [("• one", "bullet:•¦plain: one"), ("• two", "bullet:•¦plain: two"),
                                          ("• three", "bullet:•¦plain: three"), ("1. four", "plain:1. four"),
                                          ("☐ open", "box:☐¦plain: open"), ("☑ done", "box:☑¦plain: ¦secondary:done")].enumerated() {
            expect("list marker drawn as a bullet, task box as a box, number as typed: \(visible)", list, line: index + 1,
                   visible: visible, runs: runs)
        }
        expect("list item with bold and a link", "- item **b** [l](u)\n", visible: "• item b l",
               runs: "bullet:•¦plain: item ¦bold:b¦plain: ¦link+underline:l")

        // Quotes
        let quote = "> quoted **b** text\n> second line\n"
        expect("quote: marker drawn as a bar, text in the colour of the text", quote, visible: "┃ quoted b text",
               runs: "bar:┃¦plain: quoted ¦bold:b¦plain: text")
        expect("quote, caret on the line: its > as typed, the bold it is not in hidden", quote, caret: 4, visible: "> quoted b text",
               runs: "dim:>¦plain: quoted ¦bold:b¦plain: text")
        expect("quote, caret in the bold: its markers too", quote, caret: 12, visible: "> quoted **b** text",
               runs: "dim:>¦plain: quoted ¦dim:**¦bold:b¦dim:**¦plain: text")
        expect("quote, second line", quote, line: 2, visible: "┃ second line", runs: "bar:┃¦plain: second line")
        expect("quote in a quote", "> > deep\n", visible: "┃ ┃ deep", runs: "bar:┃¦plain: ¦bar:┃¦plain: deep")
        expect("quote in a quote, caret on the line: both markers as typed", "> > deep\n", caret: 5, visible: "> > deep",
               runs: "dim:>¦plain: ¦dim:>¦plain: deep")

        // Code fences
        let fence = "```swift\nlet x = **no** [l](u) https://e.com\n\n```\nafter **b**\n"
        expect("code fence: opening line not drawn", fence, visible: "", runs: "")
        expect("code fence, caret on the opening line: as typed, dimmed", fence, caret: 3, visible: "```swift",
               runs: "dim+codeblock:```swift")
        expect("code fence: content as typed, faint background, no Markdown", fence, line: 2,
               visible: "let x = **no** [l](u) https://e.com", runs: "codeblock:let x = **no** [l](u) https://e.com")
        expect("code fence: closing line not drawn", fence, line: 4, visible: "", runs: "")
        expect("code fence, caret on the closing line: as typed, dimmed", fence, caret: (fence as NSString).range(of: "\n```\n").location + 2,
               line: 4, visible: "```", runs: "dim+codeblock:```")
        expect("code fence: styling is back after it", fence, line: 5, visible: "after b", runs: "plain:after ¦bold:b")
        expect("code fence, caret inside: nothing changes", fence, caret: 12, line: 2,
               visible: "let x = **no** [l](u) https://e.com", runs: "codeblock:let x = **no** [l](u) https://e.com")
        expect("tilde fence", "~~~\ncode *x*\n~~~\n", line: 2, visible: "code *x*", runs: "codeblock:code *x*")
        expect("fence left open runs to the end", "```\n**a**\n", line: 2, visible: "**a**", runs: "codeblock:**a**")

        // Tables: drawn as a grid when they fit.
        let table = "| a | b |\n|---|---|\n| **c** | d |\n"
        expect("table: pipes drawn as lines, the header row bold", table, visible: "│ a │ b │",
               runs: "line:│¦bold: a ¦line:│¦bold: b ¦line:│")
        expect("table: the --- row drawn as a line, nothing of it as text", table, line: 2, visible: "", runs: "")
        expect("table: cell text styled", table, line: 3, visible: "│ c │ d │",
               runs: "line:│¦plain: ¦bold:c¦plain: ¦line:│¦plain: d ¦line:│")

        // Rules
        expect("rule: drawn as a thin line, its characters hidden", "text\n\n---\n\nmore\n", line: 3, visible: "───", runs: "rule:───")
        expect("rule, caret on the line: as typed, dimmed", "text\n\n---\n\nmore\n", caret: 7, line: 3, visible: "---", runs: "dim:---")
        expect("rule with stars", "text\n\n***\n", line: 3, visible: "───", runs: "rule:───")

        // Front matter
        let front = "---\ntitle: Plain\ntags: [a, b]\n---\n\n# Heading\n"
        for (index, expected) in ["---", "title: Plain", "tags: [a, b]", "---"].enumerated() {
            expect("front matter: dimmed, not bold, not read as Markdown: \(expected)", front, line: index + 1,
                   visible: expected, runs: "dim:\(expected)")
        }
        expect("front matter: Markdown starts after it", front, line: 6, visible: "Heading", runs: "bold+21pt:Heading")
        expect("front matter, caret inside: nothing changes", front, caret: 6, line: 2, visible: "title: Plain",
               runs: "dim:title: Plain")
        expect("a first line of dashes with no closing line is a rule", "---\n\ntext **b**\n", line: 3,
               visible: "text b", runs: "plain:text ¦bold:b")
        let spaced = "---\n\ntitle: **Plain**\n---\n\n# Heading\n"
        expect("front matter that starts with an empty line is front matter", spaced, line: 3,
               visible: "title: **Plain**", runs: "dim:title: **Plain**")
        expect("front matter that starts with an empty line: Markdown starts after it", spaced, line: 6,
               visible: "Heading", runs: "bold+21pt:Heading")

        // Raw HTML, footnotes, math
        expect("HTML block as typed", "<div align=\"center\">**x** https://e.com</div>\n",
               visible: "<div align=\"center\">**x** https://e.com</div>",
               runs: "plain:<div align=\"center\">**x** https://e.com</div>")
        expect("inline HTML as typed", "a <span>b</span> c\n", visible: "a <span>b</span> c", runs: "plain:a <span>b</span> c")
        expect("footnote as typed", "note[^1]\n\n[^1]: The note.\n", visible: "note[^1]", runs: "plain:note[^1]")
        expect("footnote text as typed", "note[^1]\n\n[^1]: The note.\n", line: 3, visible: "[^1]: The note.",
               runs: "plain:[^1]: The note.")
        expect("math as typed", "$x^2$ and $$y_1$$\n", visible: "$x^2$ and $$y_1$$", runs: "plain:$x^2$ and $$y_1$$")
        expect("math with Markdown in it stays as typed, the rest of the line is styled", "$a*b*c$ and *it*\n",
               visible: "$a*b*c$ and it", runs: "plain:$a*b*c$ and ¦italic:it")
        expect("math, caret on the line: still as typed", "$a*b*c$ and *it*\n", caret: 2,
               visible: "$a*b*c$ and it", runs: "plain:$a*b*c$ and ¦italic:it")
        expect("math, caret in the italic after it: its markers", "$a*b*c$ and *it*\n", caret: 14,
               visible: "$a*b*c$ and *it*", runs: "plain:$a*b*c$ and ¦dim:*¦italic:it¦dim:*")
        expect("math between $$ over several lines stays as typed", "$$\na*b*c = **d**\n$$\n\n*after*\n", line: 2,
               visible: "a*b*c = **d**", runs: "plain:a*b*c = **d**")
        expect("Markdown after the math is styled again", "$$\na*b*c = **d**\n$$\n\n*after*\n", line: 5,
               visible: "after", runs: "italic:after")
        expect("two prices are not math", "from $5 *to* $10 now\n", visible: "from $5 to $10 now",
               runs: "plain:from $5 ¦italic:to¦plain: $10 now")
        expect("an escaped dollar does not open math", "\\$a *b* $c\n", visible: "\\$a b $c", runs: "plain:\\$a ¦italic:b¦plain: $c")
        expect("math in a heading: as typed, and bold like the heading", "# E $a*b*c$\n", visible: "E $a*b*c$", runs: "bold+21pt:E $a*b*c$")
        expect("math inside bold: the bold stays outside it, the math is as typed", "**x $a*b*c$ y**\n",
               visible: "x $a*b*c$ y", runs: "bold:x ¦plain:$a*b*c$¦bold: y")
        expect("a dollar inside inline code is code", "`$a*b$` and *it*\n", visible: "$a*b$ and it",
               runs: "background:$a*b$¦plain: and ¦italic:it")
        let noted = "note[^1]\n\n[^1]: **bold** and [link](u) https://e.com\nsecond *line*\n\nafter *it* [l](u)\n"
        expect("the definition of a footnote stays as typed, Markdown and links included", noted, line: 3,
               visible: "[^1]: **bold** and [link](u) https://e.com", runs: "plain:[^1]: **bold** and [link](u) https://e.com")
        expect("the definition of a footnote runs to the end of its paragraph", noted, line: 4,
               visible: "second *line*", runs: "plain:second *line*")
        expect("Markdown after the footnote is styled again", noted, line: 6, visible: "after it l",
               runs: "plain:after ¦italic:it¦plain: ¦link+underline:l")
        let crowded = "[^1]: *note*\n# Heading\n- **item**\n"
        expect("a footnote definition ends where the next block starts: it is as typed", crowded,
               visible: "[^1]: *note*", runs: "plain:[^1]: *note*")
        expect("the heading right under a footnote definition is a heading", crowded, line: 2, visible: "Heading", runs: "bold+21pt:Heading")
        expect("the list item under that is styled", crowded, line: 3, visible: "• item", runs: "bullet:•¦plain: ¦bold:item")
        expect("a footnote definition with a row of = under it: as typed", "[^1]: note\n===\n\n*after*\n",
               visible: "[^1]: note", runs: "plain:[^1]: note")
        expect("a footnote definition that is only an address is as typed, not a link", "see[^1]\n\n[^1]: https://e.com\n", line: 3,
               visible: "[^1]: https://e.com", runs: "plain:[^1]: https://e.com")
        let long = "[^1]: note\n\n    second *paragraph*\n\nafter *it*\n\n    code *here*\n"
        expect("a footnote that goes on with an indented paragraph: that paragraph is as typed, not a code block", long, line: 3,
               visible: "    second *paragraph*", runs: "plain:    second *paragraph*")
        expect("the same when the first paragraph of the footnote has several words",
               "[^1]: a longer *note*\n\n\tsecond *paragraph*\n", line: 3,
               visible: "\tsecond *paragraph*", runs: "plain:\tsecond *paragraph*")
        expect("the text after the footnote is styled", long, line: 5, visible: "after it", runs: "plain:after ¦italic:it")
        expect("an indented block that follows no footnote is still code", long, line: 7,
               visible: "    code *here*", runs: "codeblock:    code *here*")
        expect("a star inside math does not pair with a star outside", "$a*b$ outside*\n",
               visible: "$a*b$ outside*", runs: "plain:$a*b$ outside*")
        expect("stars after math pair with each other", "$a*b$ x*y z*\n", visible: "$a*b$ xy z", runs: "plain:$a*b$ x¦italic:y z")
        expect("a star before math does not pair with a star inside", "*x $a* b$\n", visible: "*x $a* b$", runs: "plain:*x $a* b$")
        expect("math opens before code: the backtick in it is math, the code after it is code", "$a`b$ and `c`\n",
               visible: "$a`b$ and c", runs: "plain:$a`b$ and ¦background:c")
        expect("code opens before math: the dollar in it is code, the math after it is math", "`a $b` and $c*d*e$\n",
               visible: "a $b and $c*d*e$", runs: "background:a $b¦plain: and $c*d*e$")
        expect("a link around math is still a link, the math in it is as typed", "[a $x*y$ b](u)\n",
               visible: "a $x*y$ b", runs: "link+underline:a ¦plain:$x*y$¦link+underline: b")
        expect("a link whose text holds math with a bracket in it", "[a $x]y$ b](u) *c*\n",
               visible: "a $x]y$ b c", runs: "link+underline:a ¦plain:$x]y$¦link+underline: b¦plain: ¦italic:c")
        expect("what looks like a link inside math is math", "$[a](b)$ c\n", visible: "$[a](b)$ c", runs: "plain:$[a](b)$ c")
        let display = "$$\na\n- b*c*\n# d\n$$\n\n*after*\n"
        for (index, expected) in ["$$", "a", "- b*c*", "# d", "$$"].enumerated() {
            expect("math between $$, line \(index + 1): as typed, whatever the line looks like", display, line: index + 1,
                   visible: expected, runs: "plain:\(expected)")
        }
        expect("Markdown after math between $$ is styled", display, line: 7, visible: "after", runs: "italic:after")
        expect("math between $$ in a quote: the quote marker stays a marker", "> $$\n> a*b*c > d\n> $$\n", line: 2,
               visible: "> a*b*c > d", runs: "dim:>¦plain: a*b*c > d")
        expect("math inside one cell of a table is as typed", "| a | b |\n|---|---|\n| $x*y*z$ | *c* |\n", line: 3,
               visible: "│ $x*y*z$ │ c │", runs: "line:│¦plain: $x*y*z$ ¦line:│¦plain: ¦italic:c¦plain: ¦line:│")
        expect("math does not reach over the edge of a cell: a pipe ends the cell, as for the parser",
               "| a | b |\n|---|---|\n| $x | *y*$ |\n", line: 3,
               visible: "│ $x │ y$ │", runs: "line:│¦plain: $x ¦line:│¦plain: ¦italic:y¦plain:$ ¦line:│")
        let midLine = "a $$ b\n# Heading\n- **item** $$ c\n"
        expect("a $$ in the middle of a line does not reach into the next block: the heading stays a heading", midLine, line: 2,
               visible: "Heading", runs: "bold+21pt:Heading")
        expect("and the list item after it is styled", midLine, line: 3, visible: "• item $$ c", runs: "bullet:•¦plain: ¦bold:item¦plain: $$ c")
        let footnote = Document()
        try? footnote.load(Data(noted.utf8), name: "check.md")
        let inDefinition = (noted as NSString).range(of: "link](u) https")
        let afterIt = (noted as NSString).range(of: "[l](u)")
        record("nothing in the definition of a footnote opens on ⌘-click, a link after it does",
               footnote.content.link(at: inDefinition.location + 1) == nil
                && footnote.content.link(at: inDefinition.location + 12) == nil
                && footnote.content.link(at: afterIt.location + 1) == "u",
               "\(String(describing: footnote.content.link(at: inDefinition.location + 1))) "
                + "\(String(describing: footnote.content.link(at: inDefinition.location + 12))) "
                + "\(String(describing: footnote.content.link(at: afterIt.location + 1)))")

        // Accents and emoji: the parser counts bytes, the view counts UTF-16 units.
        // "otherfont" is the system's fallback font for a character the mono font does not have.
        expect("accents before bold", "Déjà vu : un mot **très important** ici.\n",
               visible: "Déjà vu : un mot très important ici.", runs: "plain:Déjà vu : un mot ¦bold:très important¦plain: ici.")
        expect("emoji before bold", "Next line with an emoji 👍 then **bold**.\n",
               visible: "Next line with an emoji 👍 then bold.", runs: "plain:Next line with an emoji ¦otherfont:👍¦plain: then ¦bold:bold¦plain:.")
        expect("accents stored as two characters", "Cafe\u{301} **de\u{301}ja\u{300}** vu\n",
               visible: "Cafe\u{301} de\u{301}ja\u{300} vu", runs: "plain:Cafe\u{301} ¦bold:de\u{301}ja\u{300}¦plain: vu")
        expect("wide characters and a link", "日本語 **太字** [リンク](u) 👩‍👩‍👧 `c`\n", visible: "日本語 太字 リンク 👩‍👩‍👧 c",
               runs: "otherfont:日本語¦plain: ¦bold+otherfont:太字¦plain: ¦otherfont+link+underline:リンク¦plain: ¦otherfont:👩‍👩‍👧¦plain: ¦background:c")
        expect("accents in front matter and after it", "---\nname: réunion\n---\n\nDéjà **vu**\n", line: 5,
               visible: "Déjà vu", runs: "plain:Déjà ¦bold:vu")
        expect("Windows line endings", "# T\r\n\r\n**b** x\r\n", line: 3, visible: "b x", runs: "bold:b¦plain: x")

        // Reveal
        let two = "**a** one\n\n**b** two\n"
        expect("on open nothing is revealed", two, visible: "a one", runs: "bold:a¦plain: one")
        expect("caret on line 3: line 1 stays hidden", two, caret: 13, visible: "a one", runs: "bold:a¦plain: one")
        expect("caret on line 3: line 3 is revealed", two, caret: 13, line: 3, visible: "**b** two",
               runs: "dim:**¦bold:b¦dim:**¦plain: two")
        expect("a selection inside one line reveals it", two, selection: NSRange(location: 13, length: 3), line: 3,
               visible: "**b** two", runs: "dim:**¦bold:b¦dim:**¦plain: two")
        expect("a selection over several lines reveals nothing, first line", two, selection: NSRange(location: 2, length: 14),
               visible: "a one", runs: "bold:a¦plain: one")
        expect("a selection over several lines reveals nothing, last line", two, selection: NSRange(location: 2, length: 14),
               line: 3, visible: "b two", runs: "bold:b¦plain: two")

        // On the caret's line, only the markers of the element the caret is in or next to.
        let mixed = "a **b** [text](https://e.com/a) `c` **d**\n"
        let at = { (piece: String) in (mixed as NSString).range(of: piece).location }
        expect("caret in a link: its markers, its address folded, nothing else of the line", mixed, caret: at("text") + 2,
               visible: "a b [text](…) c d",
               runs: "plain:a ¦bold:b¦plain: ¦dim:[¦link+underline:text¦dim:](¦dim:…)¦plain: ¦background:c¦plain: ¦bold:d")
        expect("caret in the address of a link: the same", mixed, caret: at("e.com"),
               visible: "a b [text](https://e.com/a) c d",
               runs: "plain:a ¦bold:b¦plain: ¦dim:[¦link+underline:text¦dim:](https://e.com/a)¦plain: ¦background:c¦plain: ¦bold:d")
        let between = "**a** mid **b**\n"
        expect("caret in plain text between two bold runs: no marker", between, caret: 7,
               visible: "a mid b", runs: "bold:a¦plain: mid ¦bold:b")
        expect("caret right after a bold run: its markers", between, caret: 5,
               visible: "**a** mid b", runs: "dim:**¦bold:a¦dim:**¦plain: mid ¦bold:b")
        expect("caret right before a bold run: its markers", between, caret: 10,
               visible: "a mid **b**", runs: "bold:a¦plain: mid ¦dim:**¦bold:b¦dim:**")
        expect("caret in a bold run: not the markers of an italic inside it", "**a *i* b** c\n", caret: 9,
               visible: "**a i b** c", runs: "dim:**¦bold:a ¦bold+italic:i¦bold: b¦dim:**¦plain: c")
        expect("a heading, caret in its text: its ## and nothing else", "## A `c` [l](u)\n", caret: 3,
               visible: "## A c l", runs: "17pt+dim:## ¦bold+17pt:A ¦bold+17pt+background:c¦bold+17pt: ¦bold+17pt+link+underline:l")
        expect("a list item, caret in its text: its - as typed, its bold hidden", "- a **b** c\n", caret: 2,
               visible: "- a b c", runs: "plain:- a ¦bold:b¦plain: c")
        expect("a selection inside one line: the markers of the elements it touches", between,
               selection: NSRange(location: 3, length: 7), visible: "**a** mid **b**",
               runs: "dim:**¦bold:a¦dim:**¦plain: mid ¦dim:**¦bold:b¦dim:**")
        expect("a table row, caret in its bold: its pipes and the bold's markers", "| **a** | b |\n|---|---|\n| c | d |\n", caret: 4,
               visible: "| **a** | b |", runs: "dim:|¦bold: ¦dim:**¦bold:a¦dim:**¦bold: ¦dim:|¦bold: b ¦dim:|")
        expect("a table row, caret in another cell: its pipes, the bold's markers hidden", "| **a** | b |\n|---|---|\n| c | d |\n", caret: 9,
               visible: "| a | b |", runs: "dim:|¦bold: a ¦dim:|¦bold: b ¦dim:|")
        tablesAndWraps()
    }

    static func run(_ arguments: [String]) -> Int32 {
        elements()
        caretReveal()
        calmReveal("")
        calmTables("")
        steadyTyping("")
        diagrams()

        pointing()
        copying()
        switching()
        switchingKeepsPlace()
        storing()
        shapes("")
        wrappedTables("")
        gridLifecycle()
        blocks("")
        copyButtons()
        taskBoxes("")
        column()
        listRoom("")
        sizes()
        // The other fonts: the system's, a family of every Mac, and a monospaced one, which is as System Mono.
        for face in [Theme.Face.sans, .serif, .rounded, .family("Georgia"), .family("Menlo")] {
            Theme.use(face)
            font = face.rawValue + ": "
            if Theme.isMono { elements() } else { words() }
            shapes("")
            wrappedTables("")
            blocks("")
            listRoom("")
            taskBoxes("")
            calmReveal("")
            calmTables("")
            steadyTyping("")
        }
        Theme.use(.mono)
        font = ""
        made()
        yaml()
        outline()
        notes()
        mentions()

        for name in failures { print("FAILED: \(name)") }
        tableMaking()
        tableEditing()
        formatting()
        returns()
        lists()
        commands()
        media()
        contents()
        // Last: once this process has made and played movies its timers fire some milliseconds
        // late, and a check that times an animation after them fails now and then (the markers'
        // slide did, 4 runs of 6).
        movies()
        print("STYLES: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }
}

/// Caret reveal. What moving the caret and typing do, with the markers of
/// the other elements of the line hidden. No window.
extension StyleChecks {
    static func caretReveal() {
        func editor(_ text: String) -> (Document, PlainEditorView)? {
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return nil }
            return (document, PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400)))
        }

        // ← and → step one source character, also next to the hidden markers of an element inside.
        let nested = "**a *i* b** c\n"
        if let (_, view) = editor(nested) {
            let text = view.textView
            text.arm(caret: 3)
            var steps = [text.selectedRange().location]
            for _ in 0..<3 {
                text.moveRight(nil)
                steps.append(text.selectedRange().location)
            }
            text.arm(caret: 8)
            for _ in 0..<3 {
                text.moveLeft(nil)
                steps.append(text.selectedRange().location)
            }
            record("caret reveal: ← and → step one source character by the hidden markers of an italic",
                   steps == [3, 4, 5, 6, 7, 6, 5], "\(steps)")
        }
        // → over an emoji in a comment as typed: one character, both its UTF-16 units.
        if let (_, view) = editor("a <!-- node: 👍x --> b\n") {
            view.textView.arm(caret: 13)
            var steps: [Int] = []
            for _ in 0..<3 {
                view.textView.moveRight(nil)
                steps.append(view.textView.selectedRange().location)
            }
            record("caret reveal: → in a comment steps over an emoji, then on", steps == [15, 16, 17], "\(steps)")
        }
        // A table in a quote: its first row starts after the `> `, and shows its pipes and the bold's markers.
        let quoted = "> | **a** | [l](https://e.com) |\n> |---|---|\n> | c | d |\n"
        let quotedRow = drawn(quoted, caret: (quoted as NSString).range(of: "a**").location).first
        record("caret reveal: the caret in the bold of the first row of a table in a quote shows its pipes and the bold's markers",
               quotedRow?.visible == "> | **a** | l |", "\(quotedRow?.visible ?? "no line") hidden \(quotedRow?.hiddenCount ?? -1)")
        if let (_, view) = editor("a\n**b** c\n") {
            view.textView.arm(caret: 1)
            view.textView.moveRight(nil)
            let moved = Dump.lines(of: view).dropFirst().first
            let pending = view.textView.isCalmPending
            view.textView.revealNow() // the caret has rested
            let line = Dump.lines(of: view).dropFirst().first
            record("caret reveal: → at the end of a line lands at the start of a next line that opens with bold, its markers shown once the caret rests",
                   view.textView.selectedRange().location == 2 && moved?.visible == "b c" && pending && line?.visible == "**b** c",
                   "caret \(view.textView.selectedRange().location), \(moved?.visible ?? "no line") then \(line?.visible ?? "no line")")
        }

        // Typed text shows styled at once (22 Dec 2026): no frame of the whole line as typed.
        if let (document, view) = editor("a **b** c\n") {
            let text = view.textView
            text.arm(caret: 9)
            text.insertText(" **x**", replacementRange: text.selectedRange())
            let styled = Dump.lines(of: view).first
            record("caret reveal: right after typing, the markers of what was typed, next to the caret, and no other",
                   styled?.visible == "a b c **x**" && runs(styled!) == "plain:a ¦bold:b¦plain: c ¦dim:**¦bold:x¦dim:**"
                    && document.content.snapshot() == "a **b** c **x**\n", styled.map(runs) ?? "no line")
        }
    }
}
