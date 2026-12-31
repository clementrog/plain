import AppKit
import PlainKit

/// Tab, ⇧Tab and ⌫ in lists. On the text only, no window: each case gives a
/// text with its caret `‸` (or a selection `«…»`), a key, and the text and caret it must leave,
/// byte for byte. `plain`: the key does what it did before; `still`: nothing happens.
extension StyleChecks {
    static func lists() {
        enum Want { case plain, still, text(String) }
        func outcome(_ key: ListEdit.Key, _ text: String, _ selection: NSRange) -> ListEdit.Outcome {
            let map = Styler.style(text)
            return ListEdit.outcome(key, selection: selection, text: text as NSString, styles: map.styles,
                                    codeBlocks: map.codeBlocks, tables: map.tables, body: map.body)
        }
        func expect(_ name: String, _ key: ListEdit.Key, _ before: String, _ want: Want) {
            let (text, selection) = marked(before)
            let got = outcome(key, text, selection)
            switch want {
            case .plain: record("lists: \(name)", got == .plain, "expected the key as before, got \(got)")
            case .still: record("lists: \(name)", got == .still, "expected nothing, got \(got)")
            case .text(let after):
                let (expected, caret) = marked(after)
                guard case .change(let change) = got else { return record("lists: \(name)", false, "expected a change, got \(got)") }
                let result = (text as NSString).replacingCharacters(in: change.range, with: change.text)
                record("lists: \(name)", result == expected && change.selection == caret,
                       "got \(result.debugDescription) selection \(change.selection), want \(expected.debugDescription) selection \(caret)")
            }
        }

        // Tab.
        expect("Tab on a second item: in, under the first", .tab, "- one\n- two‸", .text("- one\n  - two‸"))
        expect("Tab with the caret in the middle of the text", .tab, "- one\n- tw‸o\n", .text("- one\n  - tw‸o\n"))
        expect("Tab with the caret in the marker", .tab, "- one\n‸- two", .text("- one\n  ‸- two"))
        expect("Tab with a selection in the item", .tab, "- one\n- «two»", .text("- one\n  - «two»"))
        expect("Tab on a first item: nothing", .tab, "- one‸\n- two", .still)
        expect("Tab on the first item under a paragraph: nothing", .tab, "Text\n- one‸", .still)
        expect("Tab under 1. : three spaces, and the numbers count again", .tab, "1. one\n2. two‸\n3. three",
               .text("1. one\n   1. two‸\n2. three"))
        expect("Tab on a task: the box does not count", .tab, "- [ ] one\n- [x] two‸", .text("- [ ] one\n  - [x] two‸"))
        expect("Tab in a quote", .tab, "> - a\n> - b‸", .text("> - a\n>   - b‸"))
        expect("Tab one level deeper", .tab, "- a\n  - b\n  - c‸", .text("- a\n  - b\n    - c‸"))
        expect("Tab on a first nested item: nothing", .tab, "- a\n  - b‸", .still)
        expect("Tab skips the children of the item above", .tab, "- a\n  - x\n    more\n- b‸", .text("- a\n  - x\n    more\n  - b‸"))
        expect("Tab over a blank line in a list", .tab, "- a\n\n- b‸", .text("- a\n\n  - b‸"))
        expect("Tab after a paragraph that ended the list: nothing", .tab, "- a\n\nText\n\n- b‸", .still)
        expect("Tab takes the children along", .tab, "- a\n- b‸\n  - c\n    text\n- d\n",
               .text("- a\n  - b‸\n    - c\n      text\n- d\n"))
        expect("the children stop at a blank line", .tab, "- a\n- b‸\n  - c\n\n  - e\n", .text("- a\n  - b‸\n    - c\n\n  - e\n"))
        expect("Tab takes a quote nested in the item along", .tab, "- a\n- b‸\n  > quote\n- c",
               .text("- a\n  - b‸\n    > quote\n- c"))
        expect("Tab past a quote nested in the item above", .tab, "- a\n  > quote\n- b‸", .text("- a\n  > quote\n  - b‸"))
        expect("Tab after a quote that ended the list: nothing", .tab, "- a\n> quote\n- b‸", .still)
        expect("Tab in a quote takes a deeper quote along", .tab, "> - a\n> - b‸\n>   > q", .text("> - a\n>   - b‸\n>     > q"))
        expect("Tab on an item whose children are indented with a tab", .tab, "- a\n- b‸\n\t- c", .text("- a\n  - b‸\n      - c"))
        expect("Tab with \\r\\n line endings", .tab, "- a\r\n- b‸\r\n  - c\r\n", .text("- a\r\n  - b‸\r\n    - c\r\n"))

        // ⇧Tab.
        expect("⇧Tab back out, with the children", .backtab, "- a\n  - b‸\n    - c\n- d", .text("- a\n- b‸\n  - c\n- d"))
        expect("⇧Tab to the parent's indent as typed", .backtab, "- a\n\t- b\n\t  - c‸", .text("- a\n\t- b\n\t- c‸"))
        expect("⇧Tab out of a list nested in a numbered one", .backtab, "1. one\n   - two‸", .text("1. one\n- two‸"))
        expect("⇧Tab with no parent: to no indent", .backtab, "  - a‸", .text("- a‸"))
        expect("⇧Tab at the top: nothing", .backtab, "- a\n- b‸", .still)
        expect("⇧Tab in a quote", .backtab, "> - a\n>   - b‸", .text("> - a\n> - b‸"))
        expect("⇧Tab takes a quote nested in the item along", .backtab, "- a\n  - b‸\n    > quote", .text("- a\n- b‸\n  > quote"))
        expect("⇧Tab cuts a tab in a child into spaces", .backtab, "- a\n  - b‸\n\t - c", .text("- a\n- b‸\n   - c"))

        // ⌫.
        expect("⌫ at the text start, indented: one level out", .deleteBackward, "- a\n  - ‸b", .text("- a\n- ‸b"))
        expect("⌫ at the text start, at the top: the marker goes", .deleteBackward, "- a\n- ‸b", .text("- a\n‸b"))
        expect("⌫ on an empty item at the top", .deleteBackward, "- a\n- ‸", .text("- a\n‸"))
        expect("⌫ on a numbered item at the top", .deleteBackward, "1. one\n2.  ‸two", .text("1. one\n‸two"))
        expect("⌫ in a task at the top: marker and box go", .deleteBackward, "- [ ] ‸task", .text("‸task"))
        expect("⌫ in an indented task", .deleteBackward, "- [ ] a\n  - [ ] ‸b", .text("- [ ] a\n- [ ] ‸b"))
        expect("⌫ in a quote: the > stays", .deleteBackward, "> - ‸a", .text("> ‸a"))
        expect("⌫ in an indented item in a quote", .deleteBackward, "> - a\n>   - ‸b", .text("> - a\n> - ‸b"))
        expect("⌫ in the middle of the text: as before", .deleteBackward, "- a‸b", .plain)
        expect("⌫ in the marker: as before", .deleteBackward, "-‸ a", .plain)
        expect("⌫ between the box and the marker: as before", .deleteBackward, "- ‸[ ] a", .plain)
        expect("⌫ with a selection: as before", .deleteBackward, "- «a»b", .plain)
        expect("⌫ on a plain line: as before", .deleteBackward, "a‸b", .plain)

        // Elsewhere.
        expect("Tab in code: as before", .tab, "```\n- a\n- b‸\n```\n", .plain)
        expect("⌫ in code: as before", .deleteBackward, "```\n- ‸a\n```\n", .plain)
        expect("Tab in a table: as before", .tab, "| a | b |\n|---|---|\n| - c‸ | d |\n", .plain)
        expect("Tab in front matter: as before", .tab, "---\nlist:\n  - one\n  - two‸\n---\n\nText\n", .plain)
        expect("Tab on a plain line: as before", .tab, "one\ntwo‸", .plain)
        expect("Tab on a rule: as before", .tab, "- a\n- - -‸", .plain)
        expect("Tab with a selection over two lines and a heading: as before", .tab, "- a\n- «b\n# c»", .plain)
        expect("Tab with a selection over an item and a paragraph: as before", .tab, "- a\n- «b\nText»", .plain)
        expect("Tab with a selection from a paragraph: as before", .tab, "Te«xt\n- b»", .plain)
        expect("Tab with a selection into code: as before", .tab, "- a\n- «b\n```\nx»\n```\n", .plain)

        // Numbers: the list counts by one again, whatever its numbers were.
        expect("Tab joins a numbered list under the item above: the next number", .tab, "1. a\n   1. x\n2. b‸\n3. c",
               .text("1. a\n   1. x\n   2. b‸\n2. c"))
        expect("Tab: a blank line does not end the list", .tab, "1. a\n2. b‸\n\n3. c", .text("1. a\n   1. b‸\n\n2. c"))
        expect("Tab: 1. 1. 1. counts by one", .tab, "1. a\n1. b‸\n1. c",
               .text("1. a\n   1. b‸\n2. c"))
        expect("Tab: 1, 2, 5 counts by one", .tab, "1. a\n2. b‸\n5. c", .text("1. a\n   1. b‸\n2. c"))
        expect("Tab: a list with ) is another list", .tab, "1. a\n2. b‸\n3) c", .text("1. a\n   1. b‸\n3) c"))
        expect("Tab: a quote of another depth ends the list", .tab, "1. a\n2. b‸\n> 3. q\n3. c", .text("1. a\n   1. b‸\n> 3. q\n3. c"))
        expect("Tab: code ends the list, its numbers stay", .tab, "1. a\n2. b‸\n```\n3. x\n```\n",
               .text("1. a\n   1. b‸\n```\n3. x\n```\n"))
        expect("Tab in a quote counts again", .tab, "> 1. a\n> 2. b‸\n> 3. c", .text("> 1. a\n>    1. b‸\n> 2. c"))
        expect("⇧Tab: the item joins the list out, the items it left start at 1", .backtab,
               "1. a\n   1. b\n   2. c‸\n   3. d\n2. e", .text("1. a\n   1. b\n2. c‸\n   1. d\n3. e"))
        expect("⌫ on an indented numbered item: out, and the numbers count", .deleteBackward, "1. a\n   1. ‸b\n2. c",
               .text("1. a\n2. ‸b\n3. c"))
        expect("⌫ on a first item at the top: the next one takes its number", .deleteBackward, "1. ‸a\n2. b\n3. c",
               .text("‸a\n1. b\n2. c"))
        expect("⌫ on a middle item at the top: the next one takes its number", .deleteBackward, "1. a\n2. ‸b\n3. c",
               .text("1. a\n‸b\n2. c"))
        expect("⇧Tab: 9 becomes 10, its nested line moves with it", .backtab, "8. a\n   1. b‸\n9. c\n   nested",
               .text("8. a\n9. b‸\n10. c\n    nested"))
        expect("⌫: 10 becomes 9, its nested line moves back", .deleteBackward, "9. ‸a\n10. b\n    x\n11. c",
               .text("‸a\n9. b\n   x\n10. c"))
        expect("⌫ on a bullet: the numbers are not touched", .deleteBackward, "- ‸a\n2. b", .text("‸a\n2. b"))
        expect("Tab on the first item of a list from 5 under a bullet: the rest stays from 5", .tab, "- p\n5. a‸\n6. b",
               .text("- p\n  1. a‸\n5. b"))

        // Several items.
        expect("Tab on three selected items: in together, counted", .tab, "1. a\n2. «b\n3. c\n4. d»\n5. e",
               .text("1. a\n   1. «b\n   2. c\n   3. d»\n2. e"))
        expect("⇧Tab on three selected items: out together", .backtab, "- a\n  - «b\n  - c\n  - d»\n- e",
               .text("- a\n- «b\n- c\n- d»\n- e"))
        expect("⇧Tab on three numbered items: out, counted", .backtab, "1. a\n   1. «b\n   2. c\n   3. d»\n2. e",
               .text("1. a\n2. «b\n3. c\n4. d»\n5. e"))
        expect("Tab on several in a list with a repeat: both lists count by one", .tab,
               "1. a\n2. «b\n2. c»\n3. d", .text("1. a\n   1. «b\n   2. c»\n2. d"))
        expect("⇧Tab on several in a 1. 1. 1. list: each list counts by one", .backtab,
               "1. a\n   1. «b\n   1. c»\n   1. d\n2. e", .text("1. a\n2. «b\n3. c»\n   1. d\n4. e"))
        expect("Tab on several over two lists: the list left counts by one past the moved ones", .tab,
               "1. a\n2. «b\n- separator\n1. c»\n1. d\n1. e", .text("1. a\n   1. «b\n   - separator\n   1. c»\n2. d\n3. e"))
        expect("Tab on several over two lists that count: both count again", .tab,
               "1. a\n2. «b\n- separator\n1. c»\n2. d", .text("1. a\n   1. «b\n   - separator\n   1. c»\n2. d"))
        expect("⇧Tab on several into a list with a repeat: it counts by one", .backtab,
               "1. a\n   1. «b\n   2. c»\n3. d", .text("1. a\n2. «b\n3. c»\n4. d"))
        expect("Tab on several into a list with a gap: it counts by one, the gap closed", .tab,
               "1. a\n   1. x\n   3. y\n2. «b\n3. c»\n4. d", .text("1. a\n   1. x\n   2. y\n   3. «b\n   4. c»\n2. d"))
        expect("⇧Tab on a bullet and a numbered item: the numbered one starts a list after the bullet", .backtab,
               "1. a\n   - «b\n   1. c»\n1. d", .text("1. a\n- «b\n1. c»\n2. d"))
        expect("Tab on a bullet and a numbered item: the list after the bullet is its own, the one above counts", .tab,
               "1. a\n   1. x\n   1. y\n- «b\n1. c»\n1. d", .text("1. a\n   1. x\n   2. y\n   - «b\n   1. c»\n2. d"))
        expect("Tab on a bullet between two numbered lists: they are one list now", .tab, "1. a\n2. b\n- note‸\n1. c\n2. d",
               .text("1. a\n2. b\n   - note‸\n3. c\n4. d"))
        expect("⇧Tab on a bullet nested in a numbered list: the part below counts on its own, from its first number", .backtab,
               "1. a\n2. b\n   - note‸\n3. c\n3. d", .text("1. a\n2. b\n- note‸\n3. c\n4. d"))
        expect("⌫ on an empty bullet between two numbered lists: they are one list now", .deleteBackward,
               "1. a\n2. b\n- ‸\n1. c\n2. d", .text("1. a\n2. b\n‸\n3. c\n4. d"))
        expect("⌫ at the start of a top item in 1. 1. 1. 1.: the items above count too", .deleteBackward,
               "1. a\n1. b\n1. ‸c\n1. d", .text("1. a\n2. b\n‸c\n1. d"))
        expect("Tab on several: the first cannot go, nothing moves", .tab, "- «a\n- b»", .still)
        expect("⇧Tab on several at no indent: nothing moves", .backtab, "- «a\n- b»", .still)
        expect("Tab on several: nested lines go along, nested items once", .tab, "- a\n- «b\n  - x\n- c»",
               .text("- a\n  - «b\n    - x\n  - c»"))
        expect("Tab on several over a blank line", .tab, "- a\n- «b\n\n- c»", .text("- a\n  - «b\n\n  - c»"))
        expect("Tab on several: a selection ending at a line start leaves that line", .tab, "- a\n«- b\n- c\n»- d",
               .text("- a\n  «- b\n  - c\n»- d"))
        expect("Tab on several in a quote", .tab, "> - a\n> - «b\n> - c»", .text("> - a\n>   - «b\n>   - c»"))

        // ⌘⌫. Nil: the key as on any Mac.
        func row(_ name: String, _ before: String, _ after: String?) {
            let (text, selection) = marked(before)
            let map = Styler.style(text)
            let change = ListEdit.rowDeletion(selection: selection, text: text as NSString, codeBlocks: map.codeBlocks,
                                              tables: map.tables, body: map.body)
            let got = change.map { ((text as NSString).replacingCharacters(in: $0.range, with: $0.text), $0.selection) }
            let want = after.map { marked($0) }
            record("lists: ⌘⌫ \(name)", got?.0 == want?.0 && got?.1 == want?.1, "got \(String(describing: got)), want \(String(describing: want))")
        }
        row("at the end of a task: the row goes", "- [x] a\n- [ ] b‸\n- [ ] c\n", "- [x] a‸\n- [ ] c\n")
        row("at the end of the last item", "- a\n- b‸", "- a‸")
        row("on the first line", "- a‸\n- b", "‸- b")
        row("on the only line", "- a‸", "‸")
        row("on an empty item", "- a\n- ‸\n- c", "- a‸\n- c")
        row("on a nested item: its own line only", "- a\n  - b‸\n    - c", "- a‸\n    - c")
        row("in a quote", "> - a\n> - b‸\n> - c", "> - a‸\n> - c")
        row("under a heading: the blank line stays", "# T\n\n- a‸\n- b", "# T\n‸\n- b")
        row("right under the front matter", "---\nt: 1\n---\n- a‸\n- b", "---\nt: 1\n---\n‸- b")
        row("with \\r\\n line endings", "- a\r\n- b‸\r\n- c\r\n", "- a‸\r\n- c\r\n")
        row("in the middle of an item: as before", "- a‸b\n- c", nil)
        row("with a selection: as before", "- «a»\n- c", nil)
        row("on a plain line: as before", "a\nb‸", nil)
        row("in code: as before", "```\n- a‸\n```\n", nil)
        do {
            // In the view: the numbers count again, and one ⌘Z gives the row back.
            let view = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            view.text = "1. a\n2. b\n3. c\n4. d\n"
            view.textView.setSelectedRange(NSRange(location: 9, length: 0))
            view.textView.deleteToBeginningOfLine(nil)
            let gone = view.text
            view.textView.undoManager?.undo()
            record("lists: ⌘⌫ on a numbered item: the list counts by one, one ⌘Z gives the row back",
                   gone == "1. a\n2. c\n3. d\n" && view.text == "1. a\n2. b\n3. c\n4. d\n", "\(gone.debugDescription) then \(view.text.debugDescription)")
        }

        // His other edits: the selection «…» replaced by `typed`, as deleting, cutting, pasting or
        // typing over it do; then the lists at its ends count by one. `after` without the count:
        // nothing to count.
        func edited(_ name: String, _ before: String, _ typed: String, _ after: String) {
            let (text, range) = marked(before)
            let pending = ListEdit.pending(range: range, replacement: typed, in: text as NSString)
            let made = (text as NSString).replacingCharacters(in: range, with: typed)
            let caret = NSRange(location: range.location + (typed as NSString).length, length: 0)
            var result = made
            if let pending {
                let map = Styler.style(made)
                if let change = ListEdit.counted(pending, selection: caret, text: made as NSString, codeBlocks: map.codeBlocks,
                                                 tables: map.tables, body: map.body) {
                    result = (made as NSString).replacingCharacters(in: change.range, with: change.text)
                }
            }
            record("lists: \(name)", result == after, "got \(result.debugDescription), want \(after.debugDescription)")
        }
        let five = "1. a\n2. b\n3. c\n4. d\n5. e"
        edited("his case: the whole line 3. c deleted", "1. a\n2. b\n«3. c\n»4. d\n5. e", "", "1. a\n2. b\n3. d\n4. e")
        edited("two lines deleted", "1. a\n«2. b\n3. c\n»4. d\n5. e", "", "1. a\n2. d\n3. e")
        edited("a line deleted from its end to the end of the next", "1. a\n2. b«\n3. c»\n4. d\n5. e", "",
               "1. a\n2. b\n3. d\n4. e")
        edited("⌫ or forward delete joins two items", "1. a\n2. b«\n»3. c\n4. d\n5. e", "", "1. a\n2. b3. c\n3. d\n4. e")
        edited("two items pasted in the middle", "1. a\n2. b\n«»3. c\n4. d\n5. e", "1. p\n2. q\n",
               "1. a\n2. b\n3. p\n4. q\n5. c\n6. d\n7. e")
        edited("one item pasted at the end of an item", "1. a\n2. b«»\n3. c", "\n9. p", "1. a\n2. b\n3. p\n4. c")
        edited("typing over a selection across items", "1. a\n2. «b\n3. c»\n4. d\n5. e", "x", "1. a\n2. x\n3. d\n4. e")
        edited("two lists joined by deleting what stood between", "1. a\n2. b\n\n«Text\n\n»1. c\n2. d", "",
               "1. a\n2. b\n\n3. c\n4. d")
        edited("a list from 5 stays from 5", "5. a\n«6. b\n»7. c\n8. d", "", "5. a\n6. c\n7. d")
        edited("the first item deleted: the next takes its number", "«1. a\n»2. b\n3. c", "", "1. b\n2. c")
        edited("the first item of a list from 5 deleted", "«5. a\n»6. b\n7. c", "", "5. b\n6. c")
        edited("the first items deleted from a paragraph above", "Te«xt\n\n1. a\n2. b\n»3. c\n4. d", "", "Te3. c\n1. d")
        edited("1. 1. 1. with a line deleted", "1. a\n«1. b\n»1. c\n1. d", "", "1. a\n2. c\n3. d")
        edited("a gap above the edit is closed", "1. a\n4. b\n«5. c\n»6. d", "", "1. a\n2. b\n3. d")
        edited("a nested list counts on its own", "1. a\n   1. x\n«   2. y\n»   3. z\n2. b", "",
               "1. a\n   1. x\n   2. z\n2. b")
        edited("an item deleted with its nested lines", "1. a\n«2. b\n   1. x\n»3. c\n4. d", "", "1. a\n2. c\n3. d")
        edited("9 becomes 10 after a paste, its nested line moves", "8. a«»\n9. b\n   nested", "\n8. p",
               "8. a\n9. p\n10. b\n    nested")
        edited("in a quote", "> 1. a\n«> 2. b\n»> 3. c", "", "> 1. a\n> 2. c")
        edited("with \\r\\n line endings", "1. a\r\n«2. b\r\n»3. c\r\n", "", "1. a\r\n2. c\r\n")
        edited("the marker taken by a selection: the item below takes its number", "1. a\n2. b\n«3. »c\n4. d", "",
               "1. a\n2. b\nc\n3. d")
        edited("the last item deleted: nothing else changes", "1. a\n2. b«\n3. c»", "", "1. a\n2. b")
        edited("a line deleted in a fence indented by one space: the code stays", "1. a\n ```\n1. x\n«2. y\n»3. z\n ```\n", "",
               "1. a\n ```\n1. x\n3. z\n ```\n")
        edited("a line deleted in a fence in an item: the code stays", "1. a\n   ```\n   1. x\n«   2. y\n»   3. z\n   ```\n2. b", "",
               "1. a\n   ```\n   1. x\n   3. z\n   ```\n2. b")
        edited("a bullet list: nothing", "- a\n«- b\n»- c", "", "- a\n- c")
        edited("the last item cut: the list above counts by one", "1. a\n1. b\n«1. c\n»", "", "1. a\n2. b\n")
        edited("the marker taken in the middle of 1. 1. 1. 1.: the list above counts too", "1. a\n1. b\n«1. »c\n1. d", "",
               "1. a\n2. b\nc\n1. d")
        edited("a quoted first item deleted, its > left: the next takes its number", "> «1. a\n> »2. b\n> 3. c", "",
               "> 1. b\n> 2. c")
        edited("a pasted item with no line end", "1. a\n«- »b\n2. c", "7. ", "1. a\n2. b\n3. c")
        edited("three items pasted into an empty file, no line end after", "«»", "1. a\n2. b\n3. c", "1. a\n2. b\n3. c")
        edited("a list from 3 pasted into an empty file stays from 3", "«»", "3. a\n3. b\n", "3. a\n4. b\n")
        edited("a separate list pasted after a list keeps its own numbers", "1. a\n2. b«»", "\n\nNext\n\n1. c\n2. d",
               "1. a\n2. b\n\nNext\n\n1. c\n2. d")
        edited("two items pasted before the first of a list from 5: it stays from 5", "«»5. a\n6. b", "1. p\n2. q\n",
               "5. p\n6. q\n7. a\n8. b")
        do {
            // ⇧⌘7 on a bullet between numbered items.
            let (text, selection) = marked("1. a\n- b‸\n2. c\n3. d")
            let made = FormatEdit.edit(.numberedList, selection: selection, text: text as NSString, clipboard: nil,
                                       codeBlocks: Styler.style(text).codeBlocks)
            var result = text
            if let made, let pending = ListEdit.pending(range: made.range, replacement: made.text, in: text as NSString) {
                result = (text as NSString).replacingCharacters(in: made.range, with: made.text)
                let map = Styler.style(result)
                if let change = ListEdit.counted(pending, selection: made.selection, text: result as NSString,
                                                 codeBlocks: map.codeBlocks, tables: map.tables, body: map.body) {
                    result = (result as NSString).replacingCharacters(in: change.range, with: change.text)
                }
            }
            record("lists: ⇧⌘7 on a bullet between numbered items: the list counts by one", result == "1. a\n2. b\n3. c\n4. d",
                   result.debugDescription)
        }
        record("lists: typing a letter in an item reads nothing", ListEdit.pending(range: NSRange(location: 4, length: 0),
               replacement: "x", in: five as NSString) == nil, "a pending count")
        record("lists: ⌫ on a digit of a marker reads nothing", ListEdit.pending(range: NSRange(location: 5, length: 1),
               replacement: "", in: five as NSString) == nil, "a pending count")
        record("lists: typing a digit in a marker reads nothing", ListEdit.pending(range: NSRange(location: 5, length: 0),
               replacement: "1", in: five as NSString) == nil, "a pending count")

        // Return on an item Tab moved in goes out one level.
        let (text, caret) = marked("- one\n- ‸")
        if case .change(let tab) = outcome(.tab, text, caret) {
            let tabbed = (text as NSString).replacingCharacters(in: tab.range, with: tab.text)
            let map = Styler.style(tabbed)
            let back = ReturnEdit.change(selection: tab.selection, text: tabbed as NSString, styles: map.styles,
                                         codeBlocks: map.codeBlocks, tables: map.tables, body: map.body)
            let result = back.map { (tabbed as NSString).replacingCharacters(in: $0.range, with: $0.text) }
            record("lists: Return on an empty item Tab moved in goes out one level", tabbed == "- one\n  - " && result == "- one\n- ",
                   "\(tabbed.debugDescription) then \(String(describing: result))")
        } else {
            record("lists: Return on an empty item Tab moved in goes out one level", false, "Tab made no change")
        }
    }
}
