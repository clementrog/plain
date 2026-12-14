import AppKit
import PlainKit

/// The `/` menu and the ⌘K palette. What the filter finds, where `/` opens
/// the menu, and what each pick does to the text, byte for byte. On the text only, no window:
/// `‸` marks the caret; in the text before a pick, the `/` nearest before it starts what was typed.
extension StyleChecks {
    private static func caret(_ string: String) -> (text: String, caret: Int) {
        let text = string as NSString
        let at = text.range(of: "‸")
        return (text.replacingCharacters(in: at, with: ""), at.location)
    }

    private static func block(_ title: String) -> Commands.Block { Commands.blocks.first { $0.title == title }! }

    private static func found(_ query: String) -> [String] {
        Commands.blocks.filter { Commands.matches(query, title: $0.title, aliases: $0.aliases) }.map(\.title)
    }

    /// A pick of `title` with what is typed from the `/` to the caret, and the text and caret after.
    private static func expectSlash(_ name: String, _ before: String, _ title: String, _ after: String) {
        let (text, end) = caret(before)
        let source = text as NSString
        let anchor = source.range(of: "/", options: .backwards, range: NSRange(location: 0, length: end)).location
        let styled = Styler.style(text)
        guard let change = Commands.slash(block(title).action, anchor: anchor, end: end, text: source,
                                          styled: (styled.styles, styled.tables, styled.body)) else {
            return record("slash: \(name)", false, "no change")
        }
        let (expected, at) = caret(after)
        let result = source.replacingCharacters(in: change.range, with: change.text)
        record("slash: \(name)", result == expected && change.selection == NSRange(location: at, length: 0),
               "got \(result.debugDescription) caret \(change.selection), want \(expected.debugDescription) caret \(at)")
    }

    /// What `/table` alone on the line and Return make there: the table a Table pick must make too.
    private static func slashTable(_ before: String) -> String {
        let (text, end) = caret(before)
        let styled = Styler.style(text)
        guard let change = TableEdit.slashTable(selection: NSRange(location: end, length: 0), text: text as NSString,
                                                styles: styled.styles, tables: styled.tables, body: styled.body),
              let range = change.range else { return "none" }
        let result = (text as NSString).replacingCharacters(in: range, with: change.text) as NSString
        return result.replacingCharacters(in: NSRange(location: change.caret, length: 0), with: "‸")
    }

    static func commands() {
        // The filter: title words, then aliases.
        let all = Commands.blocks.map(\.title)
        record("slash: the menu lists the blocks in order", all == ["Text", "Heading 1", "Heading 2", "Heading 3", "Bulleted List",
                                                                  "Numbered List", "Task", "Quote", "Code Block", "Table", "Picture", "Movie",
                                                                  "Drawing", "Divider",
                                                                  "Table of Contents"], "\(all)")
        for (query, expected) in [("", all), ("h2", ["Heading 2"]), ("#", ["Heading 1", "Heading 2", "Heading 3"]),
                                  ("head", ["Heading 1", "Heading 2", "Heading 3"]), ("heading 3", ["Heading 3"]),
                                  ("todo", ["Task"]), ("ul", ["Bulleted List"]), ("ol", ["Numbered List"]),
                                  ("list", ["Bulleted List", "Numbered List"]), ("num l", ["Numbered List"]),
                                  ("hr", ["Divider"]), ("---", ["Divider"]), ("code", ["Code Block"]), ("TAB", ["Table", "Table of Contents"]),
                                  ("toc", ["Table of Contents"]), ("cont", ["Table of Contents"]),
                                  ("quo", ["Quote"]), ("zz", [])] {
            record("slash: '\(query)' finds \(expected)", found(query) == expected, "\(found(query))")
        }

        // Where `/` opens the menu: at the start of a line's content, after its indent, quote or list marker.
        for (text, opens) in [("/", true), ("  /", true), ("> /", true), ("> > /", true), ("- /", true), ("* /", true),
                              ("12. /", true), ("- [ ] /", true), ("> - [x] /", true), ("a\n/", true),
                              ("a /", false), ("a/", false), ("-/", false), ("- a /", false), ("# /", false), ("http:/", false)] {
            let index = (text as NSString).length - 1
            record("slash: \(text.debugDescription) \(opens ? "opens" : "does not open") the menu",
                   Commands.slashStarts(at: index, in: text as NSString) == opens, "")
        }

        // Headings, lists, tasks, quotes and Text change the line.
        expectSlash("/h1 on an empty line makes a heading 1", "a\n\n/h1‸\n\nb", "Heading 1", "a\n\n# ‸\n\nb")
        expectSlash("/h2 before text already there keeps it", "/h2‸Title", "Heading 2", "## ‸Title")
        expectSlash("/h1 in a list item makes it a heading", "- a\n- /h1‸", "Heading 1", "- a\n# ‸")
        expectSlash("/h2 in a quote keeps the quote", "> a\n> /h2‸", "Heading 2", "> a\n> ## ‸")
        expectSlash("/h1 with \\r\\n line endings", "a\r\n/h1‸\r\nb", "Heading 1", "a\r\n# ‸\r\nb")
        expectSlash("Bulleted List in a bulleted item leaves it a bullet", "- /bul‸", "Bulleted List", "- ‸")
        expectSlash("Numbered List in a bulleted item", "- /num‸", "Numbered List", "1. ‸")
        expectSlash("Task in a numbered item", "1. /todo‸", "Task", "- [ ] ‸")
        expectSlash("Task on an empty line", "/task‸", "Task", "- [ ] ‸")
        expectSlash("Quote on an empty line", "a\n/quote‸", "Quote", "a\n> ‸")
        expectSlash("Quote in a quote leaves it as it is", "> /quote‸", "Quote", "> ‸")
        expectSlash("Text takes a list marker off", "- /text‸", "Text", "‸")
        expectSlash("Text on a plain line only takes the /query", "/t‸", "Text", "‸")

        // Code Block and Divider take the line's place, or go under it when text is left on it.
        expectSlash("Code Block on an empty line: a fenced block, the caret inside", "a\n\n/code‸\n\nb", "Code Block", "a\n\n```\n‸\n```\n\nb")
        expectSlash("Code Block in a quote stays in the quote", "> /code‸", "Code Block", "> ```\n> ‸\n> ```")
        expectSlash("Code Block in an empty list item takes its place", "- /code‸", "Code Block", "```\n‸\n```")
        expectSlash("Code Block with \\r\\n", "a\r\n/code‸\r\n", "Code Block", "a\r\n```\r\n‸\r\n```\r\n")
        expectSlash("Code Block before text: the block goes under its line", "/code‸rest\nnext", "Code Block", "rest\n```\n‸\n```\nnext")
        expectSlash("Divider on an empty line: ***, the caret on a new line", "a\n\n/hr‸\nb", "Divider", "a\n\n***\n‸\nb")
        expectSlash("Divider at the end of the text", "a\r\n/---‸", "Divider", "a\r\n***\r\n‸")
        expectSlash("Divider before text: under its line, the caret stays", "Intro\n/div‸words", "Divider", "Intro\n‸words\n***")
        expectSlash("Divider in a quote", "> /hr‸", "Divider", "> ***\n> ‸")

        // Table: what `/table` and Return make, from any query and in a list item.
        for (label, before, table) in [("/tab on an empty line", "a\n\n/tab‸", "a\n\n/table‸"), ("/table itself", "/table‸", "/table‸"),
                                       ("in an empty list item", "- /grid‸", "/table‸"), ("in a quote", "> /ta‸", "> /table‸")] {
            let (text, end) = caret(before)
            let anchor = (text as NSString).range(of: "/", options: .backwards).location
            let styled = Styler.style(text)
            let change = Commands.slash(.table, anchor: anchor, end: end, text: text as NSString,
                                        styled: (styled.styles, styled.tables, styled.body))
            let result = change.map { change in
                ((text as NSString).replacingCharacters(in: change.range, with: change.text) as NSString)
                    .replacingCharacters(in: NSRange(location: change.selection.location, length: 0), with: "‸")
            } ?? "none"
            let expected = slashTable(table)
            record("slash: Table \(label) makes the table of /table and Return", result == expected && expected != "none",
                   "got \(result.debugDescription), want \(expected.debugDescription)")
        }
        expectSlash("Table before text: the table goes under it", "/tab‸word", "Table",
                    "word\n\n| ‸ |  |  |\n|---|---|---|\n|  |  |  |\n|  |  |  |")
        let fenced = "```\n/tab\n```\n" as NSString
        let styledCode = Styler.style(fenced as String)
        record("slash: no Table in code", Commands.slash(.table, anchor: 4, end: 8, text: fenced,
                                                          styled: (styledCode.styles, styledCode.tables, styledCode.body)) == nil, "")

        MainActor.assumeIsolated { palette() }
    }

    @MainActor private static func palette() {
        // The palette: every Format and Table command, its keys, Link on ⇧⌘K, run as the menu runs it.
        let titles = Commands.paletteItems.map(\.title)
        let link = Commands.paletteItems.first { $0.title == "Link" }
        record("palette: it holds the Format then the Table commands, not itself",
               titles.first == "Bold" && titles.contains("Heading 6") && titles.contains("Code Block") && titles.contains("Insert Table")
                   && titles.contains("Table of Contents") && titles.contains("Line Up Columns") && !titles.contains("Command…")
                   && Array(titles.suffix(5)) == ["Go to Section…", "Next Change", "Previous Change", "Show Contents", "Show Notes in Margin"], "\(titles)")
        record("palette: Link is on ⇧⌘K", link.map { Commands.keys($0.keyEquivalent, $0.keyEquivalentModifierMask) } == "⇧⌘K", "")
        let format = PlainEditorView.formatMenu()
        record("menu: Format > Command… is on ⌘K, first",
               format.items.first?.title == "Command…" && format.items.first?.keyEquivalent == "k"
                   && format.items.first?.keyEquivalentModifierMask == [.command], "\(format.items.first?.title ?? "")")

        @MainActor func palette(_ title: String, _ before: String, selection: NSRange? = nil) -> (String, NSRange, PlainEditorView) {
            let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
            let (text, at) = caret(before)
            editor.text = text
            editor.textView.setSelectedRange(selection ?? NSRange(location: at, length: 0))
            if let item = Commands.paletteItems.first(where: { $0.title == title }) { editor.textView.runCommand(item) }
            return (editor.text, editor.textView.selectedRange(), editor)
        }
        let (three, threeSelection, threeView) = palette("Heading 2", "one\ntwo\nthree\n‸", selection: NSRange(location: 1, length: 10))
        record("palette: Heading 2 on a selection over three lines makes each a heading 2, the selection kept on the text",
               three == "## one\n## two\n## three\n" && threeSelection == NSRange(location: 4, length: 16), "\(three.debugDescription) \(threeSelection)")
        threeView.textView.undoManager?.undo()
        record("palette: one undo gives the three lines back", threeView.text == "one\ntwo\nthree\n", threeView.text.debugDescription)
        let (line, lineSelection, _) = palette("Heading 2", "a\nmid‸dle\nb")
        record("palette: Heading 2 with no selection makes the caret's line one",
               line == "a\n## middle\nb" && lineSelection == NSRange(location: 8, length: 0), "\(line.debugDescription) \(lineSelection)")
        let (bold, boldSelection, _) = palette("Bold", "a ‸ b")
        record("palette: Bold with no selection does what ⌘B does", bold == "a **** b" && boldSelection == NSRange(location: 4, length: 0),
               "\(bold.debugDescription) \(boldSelection)")
        let (table, _, _) = palette("Add Row Below", "| a |\n|---|\n| b‸ |\n")
        record("palette: a Table command runs on the caret's table", table.hasPrefix("| a |\n|---|\n| b |\n|"), table.debugDescription)

        // The Agent row first, named after the writer, then Text, Blocks, Table.
        func agentTitle(_ writer: AgentCommand.Writer?) -> String? {
            Commands.commands([], agent: AgentCommand(writer: writer, keys: "⇧⌘D") {}).first?.title
        }
        record("palette: the Agent row says Claude, Codex, or Agent… when the writer is not known",
               agentTitle(.claude) == "Send My Edits to Claude" && agentTitle(.codex) == "Send My Edits to Codex"
                   && agentTitle(nil) == "Send My Edits to Agent…", "")
        let all = Commands.commands(Commands.paletteItems, agent: AgentCommand(writer: .claude, keys: "⇧⌘D") {})
        let margin = Commands.paletteItems.first { $0.title == "Show Notes in Margin" }
        record("palette: Show Notes in Margin is in View on ⌃⌘M",
               all.contains { $0.title == "Show Notes in Margin" && $0.section == .view }
                   && margin.map { Commands.keys($0.keyEquivalent, $0.keyEquivalentModifierMask) } == "⌃⌘M", "")
        let order = all.map(\.section).reduce(into: [Commands.Section]()) { if $0.last != $1 { $0.append($1) } }
        record("palette: Agent, then Text (Bold to Open Link), Blocks (headings to Insert Picture, Movie or Drawing…), Table, Navigate, View, each once",
               order == [.agent, .text, .blocks, .table, .navigate, .view]
                   && all.filter { $0.section == .blocks }.suffix(2).map(\.title) == ["Table of Contents", "Insert Picture, Movie or Drawing\u{2026}"] && all.filter { $0.section == .text }.map(\.title)
                   == ["Bold", "Italic", "Strikethrough", "Code", "Link", "Open Link"], "\(all.map(\.title))")
        record("palette: no Agent row when the host gives none", Commands.commands(Commands.paletteItems, agent: nil).first?.title == "Bold", "")
        // The Agent row's writer: the record's last write of this very file, not of one whose path starts the same.
        func write(_ path: String, _ agent: String, _ session: String) -> WriterRecord {
            WriterRecord(path: path, agent: agent, session: session, cwd: "/p", home: nil, rexSession: nil, rexBlock: nil, pid: nil,
                         time: 1, fingerprint: nil)
        }
        Writers.append([write("/p/row.md", "claude", "one"), write("/p/row.md", "claude", "two"), write("/p/row.md.bak", "codex", "three"),
                        write("/p/other.md", "codex", "four")])
        record("palette: the Agent row's writer is the last to write that file, not a file named like it",
               Document.lastWriter(of: "/p/row.md")?.session == "two" && Document.lastWriter(of: "/p/row.md.bak")?.agent == "codex"
                   && Document.lastWriter(of: "/p/none.md") == nil, "")
        record("palette: keys as caps, one per key, Return and Tab as signs",
               Commands.caps("⇧⌘O") == ["⇧", "⌘", "O"] && Commands.caps("⌘Return") == ["⌘", "\u{21B5}"] && Commands.caps("⌃⌘S") == ["⌃", "⌘", "S"]
                   && Commands.caps("Tab") == ["\u{21E5}"] && Commands.caps("") == [], "")
        let words = all.map(\.title) + Commands.blocks.flatMap { [$0.title, $0.marker] }
        record("palette and /: no middle dot in any text", !words.contains { $0.contains("\u{00B7}") }, "")
    }
}
