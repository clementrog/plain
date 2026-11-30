import AppKit
import PlainKit
import Markdown

/// What the table commands do to the text. On the text only, no window: each
/// case gives a text and a caret, and the text and caret a command must leave, byte for byte.
/// The result must also be a table for the parser, with the columns and rows expected.
extension StyleChecks {
    /// The tables the parser sees, as `columns x rows under the header`, nested ones too.
    static func parsedTables(_ text: String) -> [String] {
        var found: [String] = []
        func walk(_ markup: Markup) {
            if let table = markup as? Markdown.Table { found.append("\(table.head.childCount)x\(table.body.childCount)") }
            for child in markup.children { walk(child) }
        }
        walk(Markdown.Document(parsing: text))
        return found
    }

    /// The text after a change.
    static func applied(_ change: TableEdit.Change, to text: String) -> String {
        guard let range = change.range else { return text }
        return (text as NSString).replacingCharacters(in: range, with: change.text)
    }

    /// `‸` marks the caret in `before` and `after`. With `after` nil, the command must do nothing.
    static func expectEdit(_ name: String, _ before: String, _ after: String?, tables: [String]? = nil,
                           _ command: (_ text: NSString, _ caret: Int, _ map: StyleMap) -> TableEdit.Change?) {
        func split(_ marked: String) -> (text: String, caret: Int) {
            let range = (marked as NSString).range(of: "‸")
            return ((marked as NSString).replacingCharacters(in: range, with: ""), range.location)
        }
        let (text, caret) = split(before)
        let map = Styler.style(text)
        let change = command(text as NSString, caret, map)
        guard let after else {
            record(name, change == nil, "expected nothing, got \(String(describing: change))")
            return
        }
        let (expected, expectedCaret) = split(after)
        guard let change else {
            record(name, false, "the command did nothing")
            return
        }
        let result = applied(change, to: text)
        let parsed = tables.map { $0 == parsedTables(result) } ?? true
        record(name, result == expected && change.caret == expectedCaret && parsed,
               "text \(result.debugDescription) caret \(change.caret), expected \(expected.debugDescription) caret \(expectedCaret)"
               + ", parsed \(parsedTables(result))")
    }

    static func slash(_ text: NSString, _ caret: Int, _ map: StyleMap) -> TableEdit.Change? {
        TableEdit.slashTable(selection: NSRange(location: caret, length: 0), text: text, styles: map.styles,
                             tables: map.tables, body: map.body)
    }

    static func insert(_ text: NSString, _ caret: Int, _ map: StyleMap) -> TableEdit.Change? {
        TableEdit.insertTable(selection: NSRange(location: caret, length: 0), text: text, styles: map.styles,
                              tables: map.tables, body: map.body)
    }

    static func tab(_ text: NSString, _ caret: Int, _ map: StyleMap) -> TableEdit.Change? {
        TableEdit.nextCell(forward: true, selection: NSRange(location: caret, length: 0), text: text, tables: map.tables)
    }

    static func backTab(_ text: NSString, _ caret: Int, _ map: StyleMap) -> TableEdit.Change? {
        TableEdit.nextCell(forward: false, selection: NSRange(location: caret, length: 0), text: text, tables: map.tables)
    }

    static func command(_ command: TableEdit.Command) -> (NSString, Int, StyleMap) -> TableEdit.Change? {
        { text, caret, map in TableEdit.edit(command, selection: NSRange(location: caret, length: 0), text: text, tables: map.tables) }
    }

    /// Adding and deleting rows and columns.
    static func tableEditing() {
        let below = command(.rowBelow), above = command(.rowAbove), right = command(.columnRight)
        let left = command(.columnLeft), deleteRow = command(.deleteRow), deleteColumn = command(.deleteColumn)

        // Rows.
        expectEdit("Add Row Below: under the caret's row, the caret in the same column",
                   "| A | B |\n|---|---|\n| c‸ | d |\n| e | f |\n", "| A | B |\n|---|---|\n| c | d |\n| ‸ |  |\n| e | f |\n",
                   tables: ["2x3"], below)
        expectEdit("Add Row Below: on the header, the first row", "| A | B‸ |\n|---|---|\n| c | d |\n",
                   "| A | B |\n|---|---|\n|  | ‸ |\n| c | d |\n", tables: ["2x2"], below)
        expectEdit("Add Row Below: on the --- row, the first row", "| A | B |\n|-‸--|---|\n| c | d |\n",
                   "| A | B |\n|---|---|\n| ‸ |  |\n| c | d |\n", tables: ["2x2"], below)
        expectEdit("Add Row Below: the last row, with no final newline", "| A | B |\n|---|---|\n| c | d‸ |",
                   "| A | B |\n|---|---|\n| c | d |\n|  | ‸ |", tables: ["2x2"], below)
        expectEdit("Add Row Above: over the caret's row", "| A | B |\n|---|---|\n| c | d |\n| e‸ | f |\n",
                   "| A | B |\n|---|---|\n| c | d |\n| ‸ |  |\n| e | f |\n", tables: ["2x3"], above)
        expectEdit("Add Row Above: over the first row, under the --- row", "| A | B |\n|---|---|\n| c | ‸d |\n",
                   "| A | B |\n|---|---|\n|  | ‸ |\n| c | d |\n", tables: ["2x2"], above)
        expectEdit("Add Row Above: off on the header", "| A‸ | B |\n|---|---|\n| c | d |\n", nil, above)
        expectEdit("Add Row Above: off on the --- row", "| A | B |\n|--‸-|---|\n| c | d |\n", nil, above)
        expectEdit("Delete Row: the row under it takes its place, the caret in the same column",
                   "| A | B |\n|---|---|\n| ‸c | d |\n| e | f |\n", "| A | B |\n|---|---|\n| e‸ | f |\n", tables: ["2x1"], deleteRow)
        expectEdit("Delete Row: the last row, the caret goes to the row before",
                   "| A | B |\n|---|---|\n| c | d |\n| e | ‸f |\n", "| A | B |\n|---|---|\n| c | d‸ |\n", tables: ["2x1"], deleteRow)
        expectEdit("Delete Row: the only row, the caret goes to the header", "| A | B |\n|---|---|\n| c‸ | d |\n",
                   "| A‸ | B |\n|---|---|\n", tables: ["2x0"], deleteRow)
        expectEdit("Delete Row: the last line of the text, with no final newline", "| A | B |\n|---|---|\n| c | d |\n| e‸ | f |",
                   "| A | B |\n|---|---|\n| c‸ | d |", tables: ["2x1"], deleteRow)
        expectEdit("Delete Row: off on the header", "| A‸ | B |\n|---|---|\n| c | d |\n", nil, deleteRow)
        expectEdit("Delete Row: off on the --- row", "| A | B |\n|---‸|---|\n| c | d |\n", nil, deleteRow)

        // Columns.
        expectEdit("Add Column Right: in every row, the --- row too, the caret in the new cell",
                   "| A | B |\n|---|---|\n| c‸ | d |\n| e | f |\n", "| A |  | B |\n|---|---|---|\n| c | ‸ | d |\n| e |  | f |\n",
                   tables: ["3x2"], right)
        expectEdit("Add Column Right: of the last column", "| A | B |\n|---|---|\n| c | d‸ |\n",
                   "| A | B |  |\n|---|---|---|\n| c | d | ‸ |\n", tables: ["3x1"], right)
        expectEdit("Add Column Left: of the first column", "| A | B |\n|---|---|\n| ‸c | d |\n| e | f |\n",
                   "|  | A | B |\n|---|---|---|\n| ‸ | c | d |\n|  | e | f |\n", tables: ["3x2"], left)
        expectEdit("Add Column Left: on the header", "| A | B‸ |\n|---|---|\n| c | d |\n",
                   "| A | ‸ | B |\n|---|---|---|\n| c |  | d |\n", tables: ["3x1"], left)
        expectEdit("Add Column Right: on the --- row, the caret after the new ---", "| A | B |\n|-‸--|---|\n| c | d |\n",
                   "| A |  | B |\n|---|---‸|---|\n| c |  | d |\n", tables: ["3x1"], right)
        expectEdit("Delete Column: the first, the caret in the one that takes its place",
                   "| A | B |\n|---|---|\n| c‸ | d |\n| e | f |\n", "| B |\n|---|\n| d‸ |\n| f |\n", tables: ["1x2"], deleteColumn)
        expectEdit("Delete Column: the last, the caret in the one before", "| A | B |\n|---|---|\n| c | d‸ |\n| e | f |\n",
                   "| A |\n|---|\n| c‸ |\n| e |\n", tables: ["1x2"], deleteColumn)
        expectEdit("Delete Column: off for the last column", "| A |\n|---|\n| c‸ |\n", nil, deleteColumn)

        // Rows without outer pipes keep that look but where a cell would be lost.
        expectEdit("no outer pipes: Add Row Below writes a row with them", "A | B\n--- | ---\nc‸ | d\n",
                   "A | B\n--- | ---\nc | d\n| ‸ |  |\n", tables: ["2x2"], below)
        expectEdit("no outer pipes: Add Column Right of the last, every row gets a closing pipe", "A | B\n--- | ---\nc | d‸\n",
                   "A | B|  |\n--- | ---|---|\nc | d| ‸ |\n", tables: ["3x1"], right)
        expectEdit("no outer pipes: Add Column Left of the first, every row gets an opening pipe", "A | B\n--- | ---\n‸c | d\n",
                   "|  |A | B\n|---|--- | ---\n| ‸ |c | d\n", tables: ["3x1"], left)
        expectEdit("no outer pipes: Add Column Right in the middle", "A | B | C\n--- | --- | ---\nc‸ | d | e\n",
                   "A |  | B | C\n--- |---| --- | ---\nc | ‸ | d | e\n", tables: ["4x1"], right)
        expectEdit("no outer pipes: Delete Column down to one keeps a pipe", "A | B\n--- | ---\nc | d‸\n",
                   "A |\n--- |\nc‸ |\n", tables: ["1x1"], deleteColumn)
        expectEdit("no outer pipes: Delete Column, the first, down to one, the rows get an opening pipe", "A | B\n--- | ---\nc‸ | d\n",
                   "| B\n| ---\n| d‸\n", tables: ["1x1"], deleteColumn)
        expectEdit("no outer pipes: Delete Column, the first, a cell that would start a heading or a list stays in its row",
                   "A‸ | # B\n--- | ---\nc | - d\ne | f\n", "| # B‸\n| ---\n| - d\n| f\n", tables: ["1x2"], deleteColumn)
        expectEdit("no outer pipes: Add Column Right after a cell that ends in a backslash", "A | B\\\n--- | ---\nc | d‸\n",
                   "A | B\\ |  |\n--- | ---|---|\nc | d| ‸ |\n", tables: ["3x1"], right)
        expectEdit("no outer pipes: Delete Column leaves a cell that ends in a backslash", "A | B\\\n--- | ---\nc‸ | d\n",
                   "| B\\\n| ---\n| d‸\n", tables: ["1x1"], deleteColumn)
        expectEdit("no outer pipes: Delete Column down to one, after a backslash", "A\\ | B\n--- | ---\nc | d‸\n",
                   "A\\ |\n--- |\nc‸ |\n", tables: ["1x1"], deleteColumn)

        for (name, before, act) in [("Add Column Right of the last", "A | B\n--- | ---\nc | d‸\n", right),
                                    ("Add Column Left of the first", "A | B\n--- | ---\n‸c | d\n", left),
                                    ("Delete Column down to one", "A | B\n--- | ---\nc | d‸\n", deleteColumn)] {
            let range = (before as NSString).range(of: "‸")
            let text = (before as NSString).replacingCharacters(in: range, with: "")
            let map = Styler.style(text)
            if let change = act(text as NSString, range.location, map) {
                let lines = drawn(applied(change, to: text))
                record("no outer pipes: after \(name), the table is still drawn as a grid",
                       lines.count >= 3 && lines[0].gridLines.count > 0 && lines[2].gridLines.count > 0,
                       lines.prefix(3).map(\.visible).joined(separator: " / "))
            } else {
                record("no outer pipes: after \(name), the table is still drawn as a grid", false, "the command did nothing")
            }
        }

        // In a quote, in a list item, with Windows line endings.
        expectEdit("in a quote: Add Row Below keeps the >", "> | A | B |\n> |---|---|\n> | c‸ | d |\n",
                   "> | A | B |\n> |---|---|\n> | c | d |\n> | ‸ |  |\n", tables: ["2x2"], below)
        expectEdit("in a quote: Add Column Right", "> | A | B |\n> |---|---|\n> | c‸ | d |\n",
                   "> | A |  | B |\n> |---|---|---|\n> | c | ‸ | d |\n", tables: ["3x1"], right)
        expectEdit("in a quote: Delete Row", "> | A | B |\n> |---|---|\n> | c | d |\n> | e‸ | f |\n",
                   "> | A | B |\n> |---|---|\n> | c‸ | d |\n", tables: ["2x1"], deleteRow)
        expectEdit("in a list item: Delete Row, the only one", "- item\n\n  | A | B |\n  |---|---|\n  | c‸ | d |\n",
                   "- item\n\n  | A‸ | B |\n  |---|---|\n", tables: ["2x0"], deleteRow)
        expectEdit("in a list item: Add Column Left keeps the indent", "- item\n\n  | A | B |\n  |---|---|\n  | c | ‸d |\n",
                   "- item\n\n  | A |  | B |\n  |---|---|---|\n  | c | ‸ | d |\n", tables: ["3x1"], left)
        expectEdit("Windows line endings: Add Row Above", "| A | B |\r\n|---|---|\r\n| c‸ | d |\r\n",
                   "| A | B |\r\n|---|---|\r\n| ‸ |  |\r\n| c | d |\r\n", tables: ["2x2"], above)
        expectEdit("Windows line endings: Add Column Right", "| A | B |\r\n|---|---|\r\n| c‸ | d |\r\n",
                   "| A |  | B |\r\n|---|---|---|\r\n| c | ‸ | d |\r\n", tables: ["3x1"], right)
        expectEdit("Windows line endings: Delete Row", "| A | B |\r\n|---|---|\r\n| c‸ | d |\r\n",
                   "| A‸ | B |\r\n|---|---|\r\n", tables: ["2x0"], deleteRow)

        // Escaped pipes, accents and emoji, short rows.
        expectEdit("an escaped pipe stays in its cell: Delete Column", "| a \\| x | B |\n|---|---|\n| c‸ | d |\n",
                   "| B |\n|---|\n| d‸ |\n", tables: ["1x1"], deleteColumn)
        expectEdit("an escaped pipe stays in its cell: Add Column Right", "| a ‸\\| x | B |\n|---|---|\n| c | d |\n",
                   "| a \\| x | ‸ | B |\n|---|---|---|\n| c |  | d |\n", tables: ["3x1"], right)
        expectEdit("accents and emoji: Add Column Left", "| é | 👍‸ |\n|---|---|\n| c | d |\n",
                   "| é | ‸ | 👍 |\n|---|---|---|\n| c |  | d |\n", tables: ["3x1"], left)
        expectEdit("a short row is left short when a column goes beyond its end", "| A | B‸ | C |\n|---|---|---|\n| c |\n",
                   "| A | B | ‸ | C |\n|---|---|---|---|\n| c |\n", tables: ["4x1"], right)
        expectEdit("a short row that loses its only cell keeps its pipes", "| A | B | C |\n|---|---|---|\n| c‸ |\n",
                   "| B | C |\n|---|---|\n|‸|\n", tables: ["2x1"], deleteColumn)
        expectEdit("a short row with a closing pipe that loses its only cell becomes one empty cell",
                   "| A‸ | B | C |\n|---|---|---|\nc |\n", "| B‸ | C |\n|---|---|\n||\n", tables: ["2x1"], deleteColumn)
        expectEdit("a short row with no pipe that loses its only cell becomes one empty cell",
                   "| A‸ | B |\n|---|---|\nc\n", "| B‸ |\n|---|\n||\n", tables: ["1x1"], deleteColumn)
        expectEdit("trailing blanks after the last pipe are kept", "| A | B |  \n|---|---|\n| c‸ | d |\n",
                   "| A |  | B |  \n|---|---|---|\n| c | ‸ | d |\n", tables: ["3x1"], right)

        // Off outside a table, and in a table in code.
        for command in TableEdit.Command.allCases {
            expectEdit("\(command): off outside a table", "Text‸\n\n| A | B |\n|---|---|\n", nil, Self.command(command))
            expectEdit("\(command): off in a table in code", "```\n| A | B |\n|---|---|\n| c‸ | d |\n```\n", nil, Self.command(command))
        }

        // The same through the text view, with no window: the menu's item, enabled or not.
        let document = Document()
        guard (try? document.load(Data("Intro\n\n| A | B |\n|---|---|\n| c | d |\n".utf8), name: "check.md")) != nil else { return }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        let view = editor.textView
        func item(_ command: TableEdit.Command) -> NSMenuItem {
            let item = NSMenuItem(title: "", action: #selector(EditorTextView.editTable(_:)), keyEquivalent: "")
            item.tag = command.rawValue
            return item
        }
        view.arm(caret: 2)
        record("text view: the commands are off outside a table",
               TableEdit.Command.allCases.allSatisfy { !view.validateMenuItem(item($0)) }, "")
        view.arm(caret: 9)
        record("text view: on the header, all but Add Row Above and Delete Row are on",
               TableEdit.Command.allCases.map { view.validateMenuItem(item($0)) } == [false, true, true, true, false, true], "")
        view.arm(caret: 30)
        view.editTable(item(.columnRight))
        record("text view: Add Column Right", document.content.snapshot() == "Intro\n\n| A |  | B |\n|---|---|---|\n| c |  | d |\n"
                && view.selectedRange() == NSRange(location: 40, length: 0), "\(document.content.snapshot().debugDescription) \(view.selectedRange())")
        view.editTable(item(.deleteColumn))
        record("text view: Delete Column takes it back", document.content.snapshot() == "Intro\n\n| A | B |\n|---|---|\n| c | d |\n"
                && document.content.grids.count == 1, document.content.snapshot().debugDescription)
    }

    static func tableMaking() {
        // An empty table, with the caret in its first cell; `>` and blanks before each row when asked.
        func empty(_ prefix: String = "", _ ending: String = "\n") -> String {
            [prefix + "| ‸ |  |  |", prefix + "|---|---|---|", prefix + "|  |  |  |", prefix + "|  |  |  |"].joined(separator: ending)
        }

        // `/table` then Return.
        expectEdit("/table: on a line of its own, between blank lines", "Intro\n\n/table‸\n\nEnd\n",
                   "Intro\n\n" + empty() + "\n\nEnd\n", tables: ["3x2"], slash)
        expectEdit("/table: between two lines of text, a blank line goes before and after", "Intro\n/table‸\nEnd\n",
                   "Intro\n\n" + empty() + "\n\nEnd\n", tables: ["3x2"], slash)
        expectEdit("/table: the last line, with no final newline", "Intro\n\n/table‸",
                   "Intro\n\n" + empty(), tables: ["3x2"], slash)
        expectEdit("/table: the first line of the text", "/table‸\nEnd\n", empty() + "\n\nEnd\n", tables: ["3x2"], slash)
        expectEdit("/table: blanks after it", "Intro\n\n/table  ‸\n", "Intro\n\n" + empty() + "\n", tables: ["3x2"], slash)
        expectEdit("/table: indented in a list item, the rows keep the indent", "- item\n\n  /table‸\n",
                   "- item\n\n" + empty("  ") + "\n", tables: ["3x2"], slash)
        expectEdit("/table: in a quote, the rows and the blank line keep the >", "> Quote\n> /table‸\n",
                   "> Quote\n>\n" + empty("> ") + "\n", tables: ["3x2"], slash)
        expectEdit("/table: Windows line endings", "Intro\r\n\r\n/table‸\r\nEnd\r\n",
                   "Intro\r\n\r\n" + empty("", "\r\n") + "\r\n\r\nEnd\r\n", tables: ["3x2"], slash)
        expectEdit("/table: accents and emoji before it count in UTF-16", "Déjà 👍\n\n/table‸\n",
                   "Déjà 👍\n\n" + empty() + "\n", tables: ["3x2"], slash)
        expectEdit("/table: four blanks after a paragraph line, the rows are not indented into code", "Intro\n    /table‸",
                   "Intro\n\n" + empty(), tables: ["3x2"], slash)
        expectEdit("/table: four blanks after a quoted paragraph line, the rows keep the >", "> Intro\n>     /table‸",
                   "> Intro\n>\n" + empty("> "), tables: ["3x2"], slash)
        expectEdit("/table: in a nested list item, four blanks is its indent and stays", "- a\n  - b\n\n    /table‸\n",
                   "- a\n  - b\n\n" + empty("    ") + "\n", tables: ["3x2"], slash)
        expectEdit("/table: nothing in a code block", "```\n/table‸\n```\n", nil, slash)
        expectEdit("/table: nothing in an indented code block", "Intro\n\n    /table‸\n", nil, slash)
        expectEdit("/table: nothing in front matter", "---\n/table‸\n---\nText\n", nil, slash)
        expectEdit("/table: nothing in an HTML block", "<div>\n/table‸\n</div>\n", nil, slash)
        expectEdit("/table: nothing when more text follows", "/table‸ now\n", nil, slash)
        expectEdit("/table: nothing with the caret before its end", "/ta‸ble\n", nil, slash)
        expectEdit("/table: nothing for /Table", "/Table‸\n", nil, slash)
        expectEdit("/table: nothing in a list item's text", "- /table‸\n", nil, slash)
        expectEdit("/table: nothing in inline code", "`/table`‸\n", nil, slash)

        // Table > Insert Table.
        expectEdit("Insert Table: on an empty line", "Intro\n\n‸\nEnd\n", "Intro\n\n" + empty() + "\n\nEnd\n", tables: ["3x2"], insert)
        expectEdit("Insert Table: below a line of text, after a blank line", "In‸tro\nEnd\n",
                   "Intro\n\n" + empty() + "\n\nEnd\n", tables: ["3x2"], insert)
        expectEdit("Insert Table: on the empty last line", "Intro\n‸", "Intro\n\n" + empty(), tables: ["3x2"], insert)
        expectEdit("Insert Table: in an empty text", "‸", empty(), tables: ["3x2"], insert)
        expectEdit("Insert Table: below a quote line, in the quote", "> Quo‸te\n", "> Quote\n>\n" + empty("> ") + "\n",
                   tables: ["3x2"], insert)
        expectEdit("Insert Table: below a list item", "- it‸em\n", "- item\n\n" + empty() + "\n", tables: ["3x2"], insert)
        expectEdit("Insert Table: on /table, as Return would", "/table‸\n", empty() + "\n", tables: ["3x2"], insert)
        expectEdit("Insert Table: after a code block at the end of the text", "```\nx\n```\n‸",
                   "```\nx\n```\n\n" + empty(), tables: ["3x2"], insert)
        expectEdit("Insert Table: below a line that ends in inline code", "Use `x`‸\n", "Use `x`\n\n" + empty() + "\n",
                   tables: ["3x2"], insert)
        expectEdit("Insert Table: below a lazy line indented four blanks, the rows are not code", "Intro\n    te‸xt\n",
                   "Intro\n    text\n\n" + empty() + "\n", tables: ["3x2"], insert)
        expectEdit("Insert Table: nothing on the empty last line after an opening fence", "```swift\n‸", nil, insert)
        expectEdit("Insert Table: nothing on the empty last line in an unclosed block", "```\ncode\n‸", nil, insert)
        expectEdit("Insert Table: nothing after a closed block and an opening fence", "```\na\n```\n```\n‸", nil, insert)
        expectEdit("Insert Table: nothing after a quoted block that ends with the quote and an opening fence",
                   "> ```\n> x\n```\n‸", nil, insert)
        expectEdit("Insert Table: nothing on a last line of blanks in an unfinished block", "```swift\n  ‸", nil, insert)
        expectEdit("Insert Table: nothing on a last line with a tab in an unfinished block", "```swift\n\t‸", nil, insert)
        expectEdit("Insert Table: nothing on a last line of > in an unfinished quoted block", "> ```\n> x\n>‸", nil, insert)
        expectEdit("Insert Table: on a last line of blanks after a closed block, the rows keep its indent", "```\nx\n```\n  ‸",
                   "```\nx\n```\n\n" + empty("  "), tables: ["3x2"], insert)
        expectEdit("Insert Table: after a quoted block closed in the quote", "> ```\n> x\n> ```\n‸",
                   "> ```\n> x\n> ```\n\n" + empty(), tables: ["3x2"], insert)
        expectEdit("Insert Table: after two closed blocks at the end of the text", "```\na\n```\n~~~\nb\n~~~\n‸",
                   "```\na\n```\n~~~\nb\n~~~\n\n" + empty(), tables: ["3x2"], insert)
        expectEdit("Insert Table: nothing in a table", "| a | b |\n|---|---|\n| c‸ | d |\n", nil, insert)
        expectEdit("Insert Table: nothing in code", "```\nco‸de\n```\n", nil, insert)
        expectEdit("Insert Table: nothing on an empty line in code", "```\na\n‸\nb\n```\n", nil, insert)
        expectEdit("Insert Table: nothing in front matter", "---\nti‸tle: x\n---\n", nil, insert)
        expectEdit("Insert Table: nothing on an empty line in front matter", "---\na: 1\n‸\nb: 2\n---\n", nil, insert)
        expectEdit("Insert Table: nothing in an HTML block", "<div>\nte‸xt\n</div>\n", nil, insert)

        // Tab and ⇧Tab.
        let table = "| a | b |\n|---|---|\n| c | d |\n"
        expectEdit("Tab: to the end of the next cell's text", "| ‸a | b |\n|---|---|\n| c | d |\n",
                   "| a | b‸ |\n|---|---|\n| c | d |\n", tab)
        expectEdit("Tab: from the last header cell, over the --- row", "| a | ‸b |\n|---|---|\n| c | d |\n",
                   "| a | b |\n|---|---|\n| c‸ | d |\n", tab)
        expectEdit("Tab: from the --- row, to the first row under it", "| a | b |\n|-‸--|---|\n| c | d |\n",
                   "| a | b |\n|---|---|\n| c‸ | d |\n", tab)
        expectEdit("Tab: in the last cell, a row is added, the caret in its first cell", "| a | b |\n|---|---|\n| c | d‸ |\n",
                   table + "| ‸ |  |\n", tables: ["2x2"], tab)
        expectEdit("Tab: on the last row, after its last pipe", "| a | b |\n|---|---|\n| c | d |‸\n",
                   table + "| ‸ |  |\n", tables: ["2x2"], tab)
        expectEdit("⇧Tab: to the end of the cell before", "| a | b |\n|---|---|\n| ‸c | d |\n",
                   "| a | b‸ |\n|---|---|\n| c | d |\n", backTab)
        expectEdit("⇧Tab: from the --- row, to the last header cell", "| a | b |\n|---|-‸--|\n| c | d |\n",
                   "| a | b‸ |\n|---|---|\n| c | d |\n", backTab)
        expectEdit("⇧Tab: in the first cell, the caret stays", "| a‸ | b |\n|---|---|\n", "| a‸ | b |\n|---|---|\n", backTab)
        expectEdit("Tab: rows without outer pipes", "a‸ | b\n--- | ---\nc | d\n", "a | b‸\n--- | ---\nc | d\n", tab)
        expectEdit("Tab: rows without outer pipes, from the last cell of the header", "a | b‸\n--- | ---\nc | d\n",
                   "a | b\n--- | ---\nc‸ | d\n", tab)
        expectEdit("Tab: rows without outer pipes, a new row has them", "a | b\n--- | ---\nc | d‸\n",
                   "a | b\n--- | ---\nc | d\n| ‸ |  |\n", tables: ["2x2"], tab)
        expectEdit("Tab: an escaped pipe is not a cell edge", "| a ‸\\| x | b |\n|---|---|\n", "| a \\| x | b‸ |\n|---|---|\n", tab)
        expectEdit("⇧Tab: accents and emoji count in UTF-16", "| é 👍 | ‸b |\n|---|---|\n", "| é 👍‸ | b |\n|---|---|\n", backTab)
        expectEdit("Tab: to an empty cell, after its first blank", "| ‸a |  |\n|---|---|\n", "| a | ‸ |\n|---|---|\n", tab)
        expectEdit("Tab: to a cell with no blank", "|‸a||\n|---|---|\n", "|a|‸|\n|---|---|\n", tab)
        expectEdit("Tab: in a quote, at the end of the text, a row is added in the quote",
                   "> | a | b |\n> |---|---|\n> | c | d‸ |", "> | a | b |\n> |---|---|\n> | c | d |\n> | ‸ |  |", tables: ["2x2"], tab)
        expectEdit("Tab: Windows line endings", "| a | b |\r\n|---|---|\r\n| c | d‸ |\r\n",
                   "| a | b |\r\n|---|---|\r\n| c | d |\r\n| ‸ |  |\r\n", tables: ["2x2"], tab)
        expectEdit("Tab: a new row has as many cells as the header", "| a | b | c |\n|---|---|---|\n| d‸ |\n",
                   "| a | b | c |\n|---|---|---|\n| d |\n| ‸ |  |  |\n", tables: ["3x2"], tab)
        expectEdit("Tab: in a table indented in a list item, a new row keeps the indent",
                   "- item\n\n  | a | b |\n  |---|---|\n  | c | d‸ |\n", "- item\n\n  | a | b |\n  |---|---|\n  | c | d |\n  | ‸ |  |\n",
                   tables: ["2x2"], tab)
        expectEdit("Tab: nothing outside a table", "Text‸\n\n" + table, nil, tab)
        expectEdit("Tab: nothing in a table in code", "```\n| a‸ | b |\n|---|---|\n```\n", nil, tab)
        expectEdit("⇧Tab: nothing outside a table", "Text‸\n", nil, backTab)
        let rows = TableEdit.nextCell(forward: true, selection: NSRange(location: 2, length: 20), text: table as NSString,
                                      tables: Styler.style(table).tables)
        record("Tab: nothing for a selection over two rows", rows == nil, String(describing: rows))

        // The same through the text view, with no window: Return, Tab and the menu's command.
        func viewed(_ marked: String, _ act: (EditorTextView) -> Void) -> (String, Int) {
            let range = (marked as NSString).range(of: "‸")
            let text = (marked as NSString).replacingCharacters(in: range, with: "")
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return ("", -1) }
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            editor.textView.arm(caret: range.location)
            act(editor.textView)
            return (document.content.snapshot(), editor.textView.selectedRange().location)
        }
        let returned = viewed("Intro\n\n/table‸\n") { $0.insertNewline(nil) }
        record("text view: /table then Return makes the table, the caret in its first cell",
               returned == ("Intro\n\n" + empty().replacingOccurrences(of: "‸", with: "") + "\n", 9), "\(returned)")
        let plainReturn = viewed("Intro‸\n") { $0.insertNewline(nil) }
        record("text view: Return elsewhere is a new line", plainReturn == ("Intro\n\n", 6), "\(plainReturn)")
        let tabbed = viewed("| a | b |\n|---|---|\n| c | d‸ |\n") { $0.insertTab(nil) }
        record("text view: Tab in the last cell adds a row", tabbed == (table + "|  |  |\n", 32), "\(tabbed)")
        let oneColumn = viewed("| a |\n|---|\nc‸\n") { $0.insertTab(nil) }
        record("text view: Tab in a row with no pipe, of a one-column table, adds a row", oneColumn == ("| a |\n|---|\nc\n|  |\n", 16),
               "\(oneColumn)")
        let shortRow = viewed("| a | b |\n|---|---|\nc‸\n") { $0.insertTab(nil) }
        record("text view: Tab in a short row with no pipe adds a row", shortRow == ("| a | b |\n|---|---|\nc\n|  |  |\n", 24),
               "\(shortRow)")
        // In a large text whose styling has not caught up with a key yet.
        let filler = String(repeating: "Plain prose to make the text large. ", count: 2900) + "\n\n"
        for (name, tail, expected, restyled) in [
            ("Tab on a row with no pipe styles the text first, and adds a row", "| a |\n|---|\nc", "| a |\n|---|\ncx\n|  |", true),
            ("Tab on a line of prose types a tab, and does not wait for the text to be styled", "Text", "Textx\t", false),
            ("Tab on prose with a pipe types a tab, and does not wait for the text to be styled", "Text | note", "Text | notex\t", false),
            ("Tab in code with pipes types a tab, and does not wait", "```\na | b\n|---|\n", "```\na | b\n|---|\nx\t", false),
        ] {
            let large = Document()
            guard (try? large.load(Data((filler + tail).utf8), name: "check.md")) != nil else { continue }
            let editor = PlainEditorView(content: large.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            let length = large.content.storage.length
            editor.textView.arm(caret: length)
            editor.textView.insertText("x", replacementRange: NSRange(location: length, length: 0))
            let pending = !large.content.isStyled, styledBefore = large.content.styledGeneration
            editor.textView.insertTab(nil)
            let didStyle = large.content.styledGeneration != styledBefore
            record("text view, large text, styling behind: \(name)", length > TextContent.immediateLimit && pending
                    && large.content.snapshot() == filler + expected && didStyle == restyled,
                   "length \(length) pending \(pending) restyled \(didStyle) tail "
                    + String(large.content.snapshot().suffix(20)).debugDescription)
        }
        let plainTab = viewed("Text‸\n") { $0.insertTab(nil) }
        record("text view: Tab outside a table types a tab", plainTab == ("Text\t\n", 5), "\(plainTab)")
        let menu = viewed("In‸tro\n") { $0.insertTable(nil) }
        record("text view: Insert Table below a line", menu.0 == "Intro\n\n" + empty().replacingOccurrences(of: "‸", with: "") + "\n"
                && menu.1 == 9, "\(menu)")
        let document = Document()
        if (try? document.load(Data("Intro\n\n/table\n".utf8), name: "check.md")) != nil {
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            editor.textView.arm(caret: 13)
            editor.textView.insertNewline(nil)
            editor.textView.arm(caret: 0)
            let lines = Dump.lines(of: editor)
            record("text view: the new table is styled at once, and drawn as a grid when the caret leaves",
                   document.content.isStyled && document.content.grids.count == 1 && lines.count > 3 && lines[2].visible == "│  │  │  │",
                   lines.prefix(4).map(\.visible).joined(separator: " / "))
        }
    }
}
