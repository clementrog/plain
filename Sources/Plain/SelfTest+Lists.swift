import AppKit
import PlainKit

/// Tab, ⇧Tab and ⌫ in lists, through real keys. An item typed after Return,
/// moved in with Tab, back out with ⌫ at the start of its text and with ⇧Tab, each one ⌘Z; then
/// Return on the item Tab moved in goes out one level, and once more ends the list.
extension SelfTest {
    func testLists() async {
        let text = "Intro\n\n- one\n"
        let url = write("lists/lists.md", text)
        guard let document = await open(url) else {
            check("lists: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "lists") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func put(after needle: String) {
            view.setSelectedRange(NSRange(location: NSMaxRange((now() as NSString).range(of: needle)), length: 0))
        }
        func expect(_ name: String, _ want: String, caretAfter: String) {
            let wanted = NSMaxRange((want as NSString).range(of: caretAfter))
            check("lists: \(name)", now() == want && caret(document) == wanted,
                  "\(now().debugDescription) caret \(caret(document)), want \(want.debugDescription) caret \(wanted)")
        }
        let flat = "Intro\n\n- one\n- two\n"
        let nested = "Intro\n\n- one\n  - two\n"

        put(after: "- one")
        await drain()
        await press(.returnKey)
        await type("two")
        expect("Return then two: a second item", flat, caretAfter: "- two")
        await press(.tab)
        expect("Tab moves the item in", nested, caretAfter: "  - two")
        await press("z", [.command])
        check("lists: one ⌘Z takes the Tab back", now() == flat, now().debugDescription)

        await press(.tab)
        put(after: "  - ")
        await drain()
        await press(.delete)
        expect("⌫ at the start of the text moves it back out", flat, caretAfter: "one\n- ")
        await press("z", [.command])
        check("lists: one ⌘Z takes the ⌫ back", now() == nested, now().debugDescription)

        put(after: "  - two")
        await drain()
        await press(.backTab, [.shift])
        expect("⇧Tab moves it out", flat, caretAfter: "- two")
        await press("z", [.command])
        check("lists: one ⌘Z takes the ⇧Tab back", now() == nested, now().debugDescription)
        put(after: "  - two")
        await drain()
        await press(.backTab, [.shift])
        await press(.backTab, [.shift])
        expect("⇧Tab at the top does nothing", flat, caretAfter: "- two")
        check("lists: the text keeps the keys after ⇧Tab at the top", view.window?.firstResponder === view)

        put(after: "- one")
        await drain()
        await press(.tab)
        expect("Tab on the first item does nothing, no tab typed", flat, caretAfter: "- one")

        put(after: "- tw")
        await drain()
        await press(.delete)
        expect("⌫ in the middle of the text deletes a character", "Intro\n\n- one\n- to\n", caretAfter: "- t")
        await press("z", [.command])
        put(after: "one\n- ")
        await drain()
        await press(.delete)
        expect("⌫ at the start of a top item takes its marker", "Intro\n\n- one\ntwo\n", caretAfter: "one\n")
        await press("z", [.command])
        check("lists: one ⌘Z gives the marker back", now() == flat, now().debugDescription)

        // Return on the item Tab moved in: out one level, then the list ends.
        put(after: "- two")
        await drain()
        await press(.tab)
        await press(.returnKey)
        expect("Return after an indented item: the next one, indented", "Intro\n\n- one\n  - two\n  - \n", caretAfter: "two\n  - ")
        await press(.returnKey)
        expect("Return on the empty indented item: out one level", "Intro\n\n- one\n  - two\n- \n", caretAfter: "two\n- ")
        await press(.returnKey)
        expect("Return again ends the list", "Intro\n\n- one\n  - two\n\n", caretAfter: "two\n")
        check("lists: the file was never written", stamp(url) == before && bytes(url) == Array(text.utf8))
    }
}
