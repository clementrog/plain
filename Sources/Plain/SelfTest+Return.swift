import AppKit
import PlainKit

/// Return in quotes, lists and code blocks, through real keys. Each case
/// on one text: the caret put at the end of a line, then Return, the bytes checked, and one ⌘Z
/// takes it back. ⇧Return types a plain line ending; in YAML Return is plain.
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
}
