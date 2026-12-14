import AppKit
import PlainKit

/// Return in quotes, lists and code blocks, through real keys. Each case
/// on one text: the caret put at the end of a line, then Return, the bytes checked, and one ⌘Z
/// takes it back. ⇧Return types a plain line ending; in YAML Return is plain. In a numbered list,
/// Return counts the items below again, Return twice in the middle leaves the numbers as they were,
/// a list with a gap counts by one again, and 9 becoming 10 moves its nested line.
extension SelfTest {
    func testReturn() async {
        let text = "> quote\n\n- item\n\n```swift\n\nPlain line\n"
        let url = write("return/return.md", text)
        guard let document = await open(url) else {
            check("return: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "return") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func atEnd(of needle: String) {
            let found = (now() as NSString).range(of: needle)
            view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
        }

        let cases: [(name: String, after: String, shift: Bool, want: String, caretAfter: String)] = [
            ("in a quote, the next line is quoted", "> quote", false, text.replacingOccurrences(of: "> quote\n", with: "> quote\n> \n"), "> quote\n> "),
            ("in a list, the next item", "- item", false, text.replacingOccurrences(of: "- item\n", with: "- item\n- \n"), "- item\n- "),
            ("on a new fence, the closing fence", "```swift", false,
             text.replacingOccurrences(of: "```swift\n", with: "```swift\n\n```\n"), "```swift\n"),
            ("on a plain line, a plain line ending", "Plain line", false, text + "\n", "Plain line\n"),
            ("⇧Return in a list: a plain line ending", "- item", true, text.replacingOccurrences(of: "- item\n", with: "- item\n\n"), "- item\n"),
        ]
        for entry in cases {
            atEnd(of: entry.after)
            await drain()
            if entry.shift { await press(.returnKey, [.shift]) } else { await press(.returnKey) }
            let caretWanted = NSMaxRange((entry.want as NSString).range(of: entry.caretAfter))
            check("return: \(entry.name)", now() == entry.want && caret(document) == caretWanted,
                  "\(now().debugDescription) caret \(caret(document)), want caret \(caretWanted)")
            if now() != text {
                await press("z", [.command])
                check("return: \(entry.name), and one ⌘Z takes it back", now() == text, now().debugDescription)
            }
        }

        // Typed through: an item, Return, a second item, Return twice: the list ends.
        atEnd(of: "- item")
        await drain()
        await press(.returnKey)
        await type("two")
        await press(.returnKey)
        await press(.returnKey)
        check("return: Return on an empty item ends the list", now() == text.replacingOccurrences(of: "- item\n", with: "- item\n- two\n\n"),
              now().debugDescription)

        // ⌃Return: a plain line ending too, never U+2028.
        atEnd(of: "> quote")
        await drain()
        await press(.returnKey, [.control])
        check("return: ⌃Return types a plain line ending", now().hasPrefix("> quote\n\n") && !now().contains("\u{2028}"),
              now().debugDescription)
        check("return: the file was never written", stamp(url) == before && bytes(url) == Array(text.utf8))
        await testReturnNumbers()

        // YAML: Return on a list item is a plain line ending.
        let yaml = "list:\n  - one\n"
        guard let config = await open(write("return/config.yml", yaml)) else {
            check("return: the YAML file opens", false)
            return
        }
        guard await keysArrive(in: config, "return yaml") else { return }
        textView(config).setSelectedRange(NSRange(location: ("list:\n  - one" as NSString).length, length: 0))
        await drain()
        await press(.returnKey)
        check("return: in YAML, Return on a list item is a plain line ending",
              config.content.snapshot() == "list:\n  - one\n\n", config.content.snapshot().debugDescription)
    }

    private func testReturnNumbers() async {
        let text = "1. a\n2. b\n3. c\n4. d\n5. e\n\nNext\n\n8. h\n9. i\n   nested\n"
        let url = write("return/numbers.md", text)
        guard let document = await open(url) else {
            check("return numbers: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "return numbers") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func expect(_ name: String, _ want: String, caretAfter: String) {
            let wanted = NSMaxRange((want as NSString).range(of: caretAfter))
            check("return numbers: \(name)", now() == want && caret(document) == wanted,
                  "\(now().debugDescription) caret \(caret(document)), want \(want.debugDescription) caret \(wanted)")
        }
        let added = "1. a\n2. b\n3. \n4. c\n5. d\n6. e\n\nNext\n\n8. h\n9. i\n   nested\n"
        let ended = "1. a\n2. b\n\n3. c\n4. d\n5. e\n\nNext\n\n8. h\n9. i\n   nested\n"
        view.setSelectedRange(NSRange(location: NSMaxRange((text as NSString).range(of: "2. b")), length: 0))
        await drain()
        await press(.returnKey)
        expect("Return after 2. b gives 3., and 3, 4, 5 become 4, 5, 6", added, caretAfter: "b\n3. ")
        await press(.returnKey)
        expect("Return again in the middle: an empty line, the numbers as they were", ended, caretAfter: "b\n")
        await press("z", [.command])
        check("return numbers: one ⌘Z takes back the second Return", now() == added, now().debugDescription)
        await press("z", [.command])
        check("return numbers: one ⌘Z takes back the first Return", now() == text, now().debugDescription)

        let ten = "1. a\n2. b\n3. c\n4. d\n5. e\n\nNext\n\n8. h\n9. \n10. i\n    nested\n"
        view.setSelectedRange(NSRange(location: NSMaxRange((text as NSString).range(of: "8. h")), length: 0))
        await drain()
        await press(.returnKey)
        expect("Return after 8. h: 9 becomes 10, its nested line moves with it", ten, caretAfter: "h\n9. ")
        await press("z", [.command])
        check("return numbers: one ⌘Z takes back the Return and the 10", now() == text, now().debugDescription)
        check("return numbers: the file was never written", stamp(url) == before && bytes(url) == Array(text.utf8))

        // His case: a list with a gap counts by one after Return.
        let gap = "1. a\n2. b\n4. c\n5. d\n"
        let gapURL = write("return/gap.md", gap)
        if let other = await open(gapURL), await keysArrive(in: other, "return gap") {
            let otherView = textView(other)
            otherView.setSelectedRange(NSRange(location: NSMaxRange((gap as NSString).range(of: "4. c")), length: 0))
            await drain()
            await press(.returnKey)
            let counted = "1. a\n2. b\n3. c\n4. \n5. d\n"
            check("return numbers: Return at the end of 4. in 1, 2, 4, 5 gives 1 to 5, the caret on the new 4.",
                  other.content.snapshot() == counted
                    && otherView.selectedRange() == NSRange(location: NSMaxRange((counted as NSString).range(of: "c\n4. ")), length: 0),
                  "\(other.content.snapshot().debugDescription) selection \(otherView.selectedRange())")
            await press("z", [.command])
            check("return numbers: one ⌘Z takes back the Return and its numbers", other.content.snapshot() == gap,
                  other.content.snapshot().debugDescription)
            check("return numbers: the gap file was never written", bytes(gapURL) == Array(gap.utf8))
        } else {
            check("return numbers: the gap file opens", false)
        }
    }
}
