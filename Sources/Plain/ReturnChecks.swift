import Foundation
import PlainKit

/// Return in quotes, lists and code blocks. On the text only, no window:
/// each case gives a text with its caret `‸` (or a selection `«…»`), and the text and caret Return
/// must leave, byte for byte. Nil means a plain line ending.
extension StyleChecks {
    static func returns() {
        func marked(_ string: String) -> (text: String, selection: NSRange) {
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
        func expect(_ name: String, _ before: String, _ after: String?) {
            let (text, selection) = marked(before)
            let map = Styler.style(text)
            let change = ReturnEdit.change(selection: selection, text: text as NSString, styles: map.styles,
                                           codeBlocks: map.codeBlocks, tables: map.tables, body: map.body)
            guard let after else {
                record("return: \(name)", change == nil, "expected a plain line ending, got \(String(describing: change))")
                return
            }
            let (expected, caret) = marked(after)
            guard let change else { return record("return: \(name)", false, "expected a change, got none") }
            let result = (text as NSString).replacingCharacters(in: change.range, with: change.text)
            record("return: \(name)", result == expected && change.selection == caret,
                   "got \(result.debugDescription) selection \(change.selection), want \(expected.debugDescription) selection \(caret)")
        }

        // Quotes.
        expect("at the end of a quote line, the next one is quoted", "> one‸\n", "> one\n> ‸\n")
        expect("in a nested quote, the same depth", "> > one‸", "> > one\n> > ‸")
        expect("in the middle of a quote line, both halves are quoted", "> one‸ two\n", "> one\n> ‸ two\n")
        expect("a quote with no blank after >: the same", ">one‸", ">one\n>‸")
        expect("an empty quote line ends the quote", "> one\n> ‸\n> two\n", "> one\n‸\n> two\n")
        expect("an empty nested quote line steps out one level", "> > one\n> > ‸", "> > one\n> ‸")
        expect("a lone > ends the quote", "> one\n>‸", "> one\n‸")
        expect("a selection in a quote line is replaced", "> one «two» three", "> one \n> ‸ three")
        expect("at the start of a quote line, before its >: a plain line ending", "‸> one", nil)

        // Lists and tasks.
        expect("a bullet item gives the next bullet", "- one‸\n", "- one\n- ‸\n")
        expect("with * and +, the same marker", "* one‸\n+ two", "* one\n* ‸\n+ two")
        expect("a nested item keeps its indent", "- one\n  - two‸", "- one\n  - two\n  - ‸")
        expect("a numbered item gives the next number", "3. three‸", "3. three\n4. ‸")
        expect("with ), the same delimiter", "9) nine‸", "9) nine\n10) ‸")
        expect("the numbers below are not changed", "1. one‸\n2. two\n", "1. one\n2. ‸\n2. two\n")
        expect("a task gives an empty task", "- [ ] task‸", "- [ ] task\n- [ ] ‸")
        expect("a done task gives an empty task", "- [x] done‸", "- [x] done\n- [ ] ‸")
        expect("a numbered task gives the next one", "1. [X] done‸", "1. [X] done\n2. [ ] ‸")
        expect("in the middle of an item, it splits", "- one‸ two", "- one\n- ‸ two")
        expect("an empty item at the top ends the list", "- one\n- ‸", "- one\n‸")
        expect("an empty numbered item at the top ends the list", "1. one\n2. ‸\n", "1. one\n‸\n")
        expect("an empty task ends the list", "- [ ] one\n- [ ] ‸", "- [ ] one\n‸")
        expect("an empty nested item goes out one level", "- one\n  - two\n  - ‸", "- one\n  - two\n- ‸")
        expect("out of a list nested in a numbered one: the next number", "1. one\n   - two\n   - ‸", "1. one\n   - two\n2. ‸")
        expect("two levels deep, out one level only", "- a\n  - b\n    - c\n    - ‸", "- a\n  - b\n    - c\n  - ‸")
        expect("a nested item with no parent goes to no indent", "  - ‸", "- ‸")
        expect("in a quote, the item and the quote go on", "> - one‸", "> - one\n> - ‸")
        expect("an empty item in a quote ends the list, not the quote", "> - one\n> - ‸", "> - one\n> ‸")
        expect("a rule - - - is not an item", "- - -‸", nil)
        expect("a dash with no blank after it is text", "-one‸", nil)
        expect("a lone dash is not an empty item", "one\n-‸", nil)
        expect("bold at the start of a line is not an item", "**bold**‸", nil)
        expect("in the marker, a plain line ending", "‸- one", nil)
        expect("a plain line: a plain line ending", "one‸\ntwo", nil)
        expect("a heading: a plain line ending", "# Title‸", nil)

        // Code.
        expect("on a new opening fence: an empty line and the closing fence", "```swift‸", "```swift\n‸\n```")
        expect("~~~ fences give ~~~", "~~~‸\n", "~~~\n‸\n~~~\n")
        expect("a longer fence gives one as long", "````‸", "````\n‸\n````")
        expect("an indented fence gives an indented one", "- item\n\n  ```‸", "- item\n\n  ```\n  ‸\n  ```")
        expect("a fence in a quote gives a quoted one", "> ```‸", "> ```\n> ‸\n> ```")
        expect("on an opening fence that is closed: a plain line ending", "```‸\ncode\n```\n", nil)
        expect("on an opening fence, not at its end: no closing fence", "``‸`swift", nil)
        expect("in code, the leading blanks go on", "```\n    code‸\n```\n", "```\n    code\n    ‸\n```\n")
        expect("in code, no list continuation", "```\n- one‸\n```\n", nil)
        expect("in code, no quote continuation", "```\n> one‸\n```\n", nil)
        expect("in code in a quote, the quote goes on", "> ```\n>   code‸\n> ```\n", "> ```\n>   code\n>   ‸\n> ```\n")
        expect("in an indented code block, the indent goes on", "text\n\n    code‸\n", "text\n\n    code\n    ‸\n")

        // Elsewhere.
        expect("in front matter: a plain line ending", "---\nlist:\n  - one‸\n---\n\nText\n", nil)
        expect("in a table: a plain line ending", "| a | b |\n|---|---|\n| - c‸ | d |\n", nil)
        expect("in a table in a quote: a plain line ending", "> | a | b |\n> |---|---|\n> | c‸ | d |\n", nil)
        expect("on the first row of a table in a quote: a plain line ending", "> | a‸ | b |\n> |---|---|\n> | c | d |\n", nil)
        expect("a selection over two lines: a plain line ending", "- o«ne\n- tw»o", nil)
    }
}
