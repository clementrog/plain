import AppKit
import PlainKit

/// The Format shortcuts, through real keys. Each one on a copy in a temp folder, then one
/// ⌘Z takes it back. The digit shortcuts go by the key's place, so they are posted from key codes,
/// as a keyboard makes them. ⌘Return opens the link at the caret, with the opener replaced.
extension SelfTest {
    func testFormat() async {
        let text = "Intro word here.\n\nA [link](https://example.com/x) line.\n\n| a | bb |\n|---|---|\n| c | d |\n\nlast\n"
        let url = write("format/format.md", text)
        guard let document = await open(url) else {
            check("format: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "format") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func position(_ needle: String, _ offset: Int = 0) -> Int { (text as NSString).range(of: needle).location + offset }

        let board = NSPasteboard(name: NSPasteboard.Name("plain-selftest-\(UUID().uuidString)"))
        let linkBoard = EditorTextView.linkBoard
        EditorTextView.linkBoard = board
        var opened: [URL] = []
        let openExternally = LinkOpener.openExternally
        LinkOpener.openExternally = { opened.append($0) }
        defer {
            EditorTextView.linkBoard = linkBoard
            LinkOpener.openExternally = openExternally
            board.releaseGlobally()
        }

        enum Key { case letter(Character, NSEvent.ModifierFlags), code(CGKeyCode, CGEventFlags) }
        let command = CGEventFlags.maskCommand
        let word = NSRange(location: position("word"), length: 4)
        let intro = NSRange(location: position("Intro", 2), length: 0)
        let cases: [(name: String, select: NSRange, key: Key, after: String)] = [
            ("⌘B makes the selected word bold", word, .letter("b", [.command]), text.replacingOccurrences(of: "word", with: "**word**")),
            ("⌘I makes it italic", word, .letter("i", [.command]), text.replacingOccurrences(of: "word", with: "*word*")),
            ("⇧⌘X strikes it through", word, .code(7, [command, .maskShift]), text.replacingOccurrences(of: "word", with: "~~word~~")),
            ("⇧⌘C makes it code", word, .code(8, [command, .maskShift]), text.replacingOccurrences(of: "word", with: "`word`")),
            ("⇧⌘K makes it a link to the address copied", word, .code(40, [command, .maskShift]),
             text.replacingOccurrences(of: "word", with: "[word](https://e.com)")),
            ("⌥⌘2 makes the line a heading 2", intro, .code(19, [command, .maskAlternate]), "## " + text),
            ("⌥⌘0 on a plain line changes nothing", intro, .code(29, [command, .maskAlternate]), text),
            ("⇧⌘8 makes it a bulleted list", intro, .code(28, [command, .maskShift]), "- " + text),
            ("⇧⌘7 makes it a numbered list", intro, .code(26, [command, .maskShift]), "1. " + text),
            ("⇧⌘L makes it a task", intro, .code(37, [command, .maskShift]), "- [ ] " + text),
            ("⇧⌘9 makes it a quote", intro, .code(25, [command, .maskShift]), "> " + text),
            ("⌥⌘C puts the line in a code block", NSRange(location: position("last", 1), length: 0), .letter("c", [.command, .option]),
             text.replacingOccurrences(of: "\nlast\n", with: "\n```\nlast\n```\n")),
            ("⌥⌘L lines up the table", NSRange(location: position("| c", 3), length: 0), .letter("l", [.command, .option]),
             text.replacingOccurrences(of: "| a | bb |\n|---|---|\n| c | d |", with: "| a   | bb  |\n| --- | --- |\n| c   | d   |")),
        ]
        for entry in cases {
            board.clearContents()
            board.setString("https://e.com", forType: .string)
            view.setSelectedRange(entry.select)
            await drain()
            switch entry.key {
            case let .letter(character, modifiers): await press(character, modifiers)
            case let .code(code, flags): await press(keyCode: code, flags)
            }
            check("format: \(entry.name)", now() == entry.after, now().debugDescription)
            if now() != text {
                await press("z", [.command])
                check("format: \(entry.name), and one ⌘Z takes it back", now() == text, now().debugDescription)
            }
        }

        // Toggles: the same key again takes it off, and ⇧⌘U ticks a task.
        view.setSelectedRange(intro)
        await press(keyCode: 19, [command, .maskAlternate])
        await press(keyCode: 19, [command, .maskAlternate])
        check("format: ⌥⌘2 twice gives the line back", now() == text, now().debugDescription)
        await press(keyCode: 37, [command, .maskShift])
        await press(keyCode: 32, [command, .maskShift])
        check("format: ⇧⌘U ticks the task", now() == "- [x] " + text, now().debugDescription)
        await press("z", [.command])
        await press("z", [.command])
        check("format: and two ⌘Z take both back", now() == text, now().debugDescription)

        // ⌘Return on a link opens it, as a ⌘-click does, and changes nothing.
        view.setSelectedRange(NSRange(location: position("link]", 2), length: 0))
        await drain()
        post(characters: "\r", code: 36, [.command])
        await drain()
        check("format: ⌘Return opens the link at the caret", opened == [URL(string: "https://example.com/x")!], "\(opened)")
        check("format: ⌘Return leaves the text as it was", now() == text, now().debugDescription)

        check("format: the file was never written", stamp(url) == before && bytes(url) == Array(text.utf8))
    }
}
