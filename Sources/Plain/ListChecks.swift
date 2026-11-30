import Foundation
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
        expect("Tab under 1. : three spaces", .tab, "1. one\n2. two‸\n3. three", .text("1. one\n   2. two‸\n3. three"))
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
        expect("Tab with a selection over two lines: as before", .tab, "- a\n- «b\n- c»", .plain)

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
