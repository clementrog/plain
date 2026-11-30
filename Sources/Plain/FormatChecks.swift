import AppKit
import PlainKit

/// What the Format commands and Line Up Columns do to the text. On the text only, no
/// window: each case gives a text with its selection, and the text and selection a command must
/// leave, byte for byte. `‸` marks a caret, `«` and `»` a selection.
extension StyleChecks {
    static func marked(_ string: String) -> (text: String, selection: NSRange) {
        var text = string as NSString
        let caret = text.range(of: "‸")
        if caret.location != NSNotFound {
            return (text.replacingCharacters(in: caret, with: ""), NSRange(location: caret.location, length: 0))
        }
        let open = text.range(of: "«")
        text = text.replacingCharacters(in: open, with: "") as NSString
        let close = text.range(of: "»")
        text = text.replacingCharacters(in: close, with: "") as NSString
        return (text as String, NSRange(open.location..<close.location))
    }

    static func expectFormat(_ name: String, _ before: String, _ after: String?, clipboard: String? = nil,
                             _ command: FormatEdit.Command) {
        let (text, selection) = marked(before)
        let change = FormatEdit.edit(command, selection: selection, text: text as NSString, clipboard: clipboard,
                                     codeBlocks: Styler.style(text).codeBlocks)
        expectChange(name, change, text: text, after)
    }

    private static func expectChange(_ name: String, _ change: FormatEdit.Change?, text: String, _ after: String?) {
        guard let after else {
            record(name, change == nil, "expected nothing, got \(String(describing: change))")
            return
        }
        let (expected, selection) = marked(after)
        guard let change else {
            record(name, false, "expected a change, got none")
            return
        }
        let result = (text as NSString).replacingCharacters(in: change.range, with: change.text)
        record(name, result == expected && change.selection == selection,
               "got \(result.debugDescription) selection \(change.selection), want \(expected.debugDescription) selection \(selection)")
    }

    static func formatting() {
        // Markers around the selection.
        expectFormat("bold: a selected word gets ** around it, still selected", "a «word» b", "a **«word»** b", .bold)
        expectFormat("bold again: the ** around it go", "a **«word»** b", "a «word» b", .bold)
        expectFormat("bold on a selection that holds its **: they go", "a «**word**» b", "a «word» b", .bold)
        expectFormat("italic on a bold word: bold and italic", "a **«w»** b", "a ***«w»*** b", .italic)
        expectFormat("italic on a bold and italic word: bold stays", "a ***«w»*** b", "a **«w»** b", .italic)
        expectFormat("bold on a bold and italic word: italic stays", "***«w»***", "*«w»*", .bold)
        expectFormat("bold leaves the blanks at both ends outside", "a« word »b", "a **«word»** b", .bold)
        expectFormat("bold with no selection: a pair, the caret inside", "a ‸ b", "a **‸** b", .bold)
        expectFormat("bold in an empty pair: the pair goes", "a **‸** b", "a ‸ b", .bold)
        expectFormat("bold over two lines: each line gets its own", "«one\ntwo»\n", "**«one**\n**two»**\n", .bold)
        expectFormat("bold over two lines, a blank one between: left alone", "«one\n\ntwo»\n", "**«one**\n\n**two»**\n", .bold)
        expectFormat("italic twice over two lines: plain again", "*«one*\n*two»*\n", "«one\ntwo»\n", .italic)
        expectFormat("bold twice over two lines: plain again", "**«one**\n**two»**\n", "«one\ntwo»\n", .bold)
        expectFormat("code twice over two lines: plain again", "`«one`\n`two»`\n", "«one\ntwo»\n", .code)
        expectFormat("strikethrough", "«x»", "~~«x»~~", .strikethrough)
        expectFormat("code", "a «x» b", "a `«x»` b", .code)
        expectFormat("code again", "a `«x»` b", "a «x» b", .code)
        expectFormat("bold on a selection of blanks: nothing", "a«  »b", nil, .bold)
        expectFormat("bold keeps accents and emoji", "«été 👍»", "**«été 👍»**", .bold)

        // Links.
        expectFormat("link with nothing selected: an empty one, the caret where its text goes", "a ‸", "a [‸]()", .link)
        expectFormat("link with nothing selected and an address copied: it points there", "‸", "[‸](https://e.com)",
                     clipboard: "https://e.com", .link)
        expectFormat("link on a word: the caret between the parentheses", "«word»", "[word](‸)", .link)
        expectFormat("link on a word with an address copied: done, the caret after it", "«word»", "[word](https://e.com)‸",
                     clipboard: "  https://e.com\n", .link)
        expectFormat("link on a word with text copied that is no address: not used", "«word»", "[word](‸)",
                     clipboard: "hello there", .link)
        expectFormat("link on an address: a link to itself, its text selected", "«https://e.com/x»",
                     "[«https://e.com/x»](https://e.com/x)", .link)
        expectFormat("link on a whole link: its text again", "a «[w](u)» b", "a «w» b", .link)
        expectFormat("link over two lines: nothing", "«a\nb»", nil, .link)
        expectFormat("link on mailto: an address", "«mailto:a@b.c»", "[«mailto:a@b.c»](mailto:a@b.c)", .link)

        // Headings and Body Text.
        expectFormat("heading 2 on a line", "‸Title\n", "## ‸Title\n", .heading2)
        expectFormat("heading 2 on a heading 2: plain again", "## ‸Title\n", "‸Title\n", .heading2)
        expectFormat("heading 3 on a heading 1: level 3", "# ‸Title\n", "### ‸Title\n", .heading3)
        expectFormat("heading on a list item: the marker goes", "- ‸item\n", "# ‸item\n", .heading1)
        expectFormat("heading in a quote: after the >", "> ‸quote\n", "> # ‸quote\n", .heading1)
        expectFormat("heading 6", "‸six", "###### ‸six", .heading6)
        expectFormat("body text on a heading", "## ‸Title\n", "‸Title\n", .body)
        expectFormat("body text on a task", "- [ ] ‸t\n", "‸t\n", .body)
        expectFormat("body text on plain text: nothing", "‸t\n", nil, .body)
        expectFormat("heading with the caret at the start of the line: after the marker", "a\n‸b\n", "a\n## ‸b\n", .heading2)

        // Lists, tasks, quotes.
        expectFormat("bulleted list on two lines", "«a\nb»\n", "- «a\n- b»\n", .bulletList)
        expectFormat("bulleted list on a bulleted list: plain again", "- «a\n- b»\n", "«a\nb»\n", .bulletList)
        expectFormat("bulleted list keeps a blank line between", "«a\n\nb»\n", "- «a\n\n- b»\n", .bulletList)
        expectFormat("bulleted list on an empty text", "‸", "- ‸", .bulletList)
        expectFormat("bulleted list keeps the indent", "  ‸x\n", "  - ‸x\n", .bulletList)
        expectFormat("bulleted list on a * list: plain again", "* ‸x\n", "‸x\n", .bulletList)
        expectFormat("numbered list on a bulleted list: numbers", "«- a\n- b»\n", "«1. a\n2. b»\n", .numberedList)
        expectFormat("numbered list on a numbered list: plain again", "1. ‸a\n", "‸a\n", .numberedList)
        expectFormat("task on a line", "‸a\n", "- [ ] ‸a\n", .taskList)
        expectFormat("task on a list item", "- ‸a\n", "- [ ] ‸a\n", .taskList)
        expectFormat("task on a task: plain again", "- [ ] ‸a\n", "‸a\n", .taskList)
        expectFormat("tick a task", "- [ ] ‸a\n", "- [x] ‸a\n", .tickTask)
        expectFormat("untick a task", "- [x] ‸a\n", "- [ ] ‸a\n", .tickTask)
        expectFormat("tick with some ticked: all ticked", "«- [x] a\n- [ ] b»\n", "«- [x] a\n- [x] b»\n", .tickTask)
        expectFormat("tick on a line that is no task: nothing", "‸a\n", nil, .tickTask)
        expectFormat("tick in a quote", "> - [ ] ‸a\n", "> - [x] ‸a\n", .tickTask)
        expectFormat("quote on two lines", "«a\nb»\n", "> «a\n> b»\n", .quote)
        expectFormat("quote on a quote: plain again", "> «a\n> b»\n", "«a\nb»\n", .quote)
        expectFormat("lines with Windows line endings keep them", "«a\r\nb»\r\n", "- «a\r\n- b»\r\n", .bulletList)

        // Code blocks.
        expectFormat("code block on an empty line: a fence pair, the caret between", "‸\n", "```\n‸\n```\n", .codeBlock)
        expectFormat("code block around two lines", "«a\nb»\n", "```\n«a\nb»\n```\n", .codeBlock)
        expectFormat("code block on a block with its fences selected: they go", "«```\na\n```»\n", "«a\n»", .codeBlock)
        expectFormat("code block with Windows line endings", "«a\r\nb»\r\n", "```\r\n«a\r\nb»\r\n```\r\n", .codeBlock)
        expectFormat("code block on the last line with no line ending", "x\n‸y", "x\n```\n«y»\n```", .codeBlock)
        expectFormat("code block twice on the same selection: the fences go", "```\n«one»\n```\n", "«one\n»", .codeBlock)
        expectFormat("code block with the caret in a block: the fences go", "a\n```swift\nlet x‸ = 1\n```\nb\n",
                     "a\n«let x = 1\n»b\n", .codeBlock)
        expectFormat("code block on an unclosed block keeps a last line that only looks like a fence",
                     "«```swift\ncode\n```not a fence»\n", "«code\n```not a fence\n»", .codeBlock)
        expectFormat("code block with a longer closing fence", "~~~\n‸a\n~~~~\n", "«a\n»", .codeBlock)
        expectFormat("code block on an unclosed block keeps an indented fence-looking last line",
                     "«```swift\ncode\n    ```»\n", "«code\n    ```\n»", .codeBlock)
        expectFormat("code block on an indented block whose first line looks like a fence: it gets fences",
                     "a\n\n«    ```x\n    y»\n", "a\n\n```\n«    ```x\n    y»\n```\n", .codeBlock)

        // Line Up Columns.
        func lineUp(_ name: String, _ before: String, _ after: String?) {
            let (text, selection) = marked(before)
            let map = Styler.style(text)
            expectChange(name, FormatEdit.lineUp(selection: selection, text: text as NSString, tables: map.tables), text: text, after)
        }
        lineUp("line up: pipes under each other, the caret stays in its cell",
               "| a | bb |\n|---|---|\n| ccc‸ | d |\n", "| a   | bb  |\n| --- | --- |\n| ccc‸ | d   |\n")
        lineUp("line up keeps how columns are aligned, and adds outer pipes",
               "a|b\n:-|-:\n‸x|y\n", "| a   | b   |\n| :-- | --: |\n| x‸   | y   |\n")
        lineUp("line up a table already lined up: nothing", "| a   |\n| --- |\n| b‸   |\n", nil)
        lineUp("line up outside a table: nothing", "‸text\n\n| a |\n|---|\n", nil)
        lineUp("line up in a quote keeps the >",
               "> | a | b |\n> |---|---|\n> | c‸ | dddd |\n", "> | a   | b    |\n> | --- | ---- |\n> | c‸   | dddd |\n")
        lineUp("line up keeps an escaped pipe in its cell",
               "| a | b |\n|---|---|\n| `x\\|y`‸ | z |\n", "| a      | b   |\n| ------ | --- |\n| `x\\|y`‸ | z   |\n")
        lineUp("line up never adds a column: cells past the header's stay after them",
               "| a |\n|---|\n| b‸ | c |\n", "| a   |\n| --- |\n| b‸   | c |\n")

        // The list of shortcuts: every menu item with a key is in it, written as macOS writes it.
        record("shortcuts: keys are written as in menus",
               Shortcuts.keys(String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), [.command, .option]) == "⌥⌘↑"
                   && Shortcuts.keys("s", [.command, .shift]) == "⇧⌘S" && Shortcuts.keys("\r", [.command]) == "⌘Return"
                   && Shortcuts.keys("\u{8}", [.command, .option, .shift]) == "⌥⇧⌘⌫", "")
        let menu = MainActor.assumeIsolated { AppDelegate().buildMenu() }
        func keyed(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { $0.submenu.map(keyed) ?? ($0.keyEquivalent.isEmpty ? [] : [$0.title]) }
        }
        let listed = Shortcuts.sections(of: menu).flatMap { $0.rows.map(\.name) }
        record("shortcuts: every menu item with a key is in the list", keyed(menu).allSatisfy(listed.contains),
               "missing \(keyed(menu).filter { !listed.contains($0) })")
        record("shortcuts: the list has the Format menu and the keys in no menu",
               Shortcuts.sections(of: menu).map(\.title).contains("Format") && listed.contains("Bold")
                   && listed.contains("Keyboard Shortcuts") && Shortcuts.sections(of: menu).last == Shortcuts.elsewhere,
               "\(Shortcuts.sections(of: menu).map(\.title))")

        // A link made by ⇧⌘K is a link for the parser; a table lined up is the same table.
        let made = FormatEdit.edit(.link, selection: NSRange(location: 0, length: 4), text: "word", clipboard: "https://e.com")
        let linked = made.map { ("word" as NSString).replacingCharacters(in: $0.range, with: $0.text) } ?? ""
        record("a link made by ⇧⌘K is one link for the parser", Styler.style(linked).links.count == 1, linked)
    }
}
