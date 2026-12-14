import AppKit
import PlainKit

/// Tab, ⇧Tab and ⌫ in lists, through real keys. An item typed after Return,
/// moved in with Tab, back out with ⌫ at the start of its text and with ⇧Tab, each one ⌘Z; then
/// Return on the item Tab moved in goes out one level, and once more ends the list. Then a numbered
/// list: Tab and ⇧Tab on an item and on three selected ones count it again, Tab on a selection
/// whose first item cannot go moves nothing, a line deleted with ⌫ or ⌘X, a join by forward
/// delete and two pasted items count it again, each one ⌘Z, and 9 becomes 10 with its nested line.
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
        await testListNumbers()
    }

    private func testListNumbers() async {
        let text = "Steps\n\n1. one\n2. two\n3. three\n4. four\n5. five\n"
        let url = write("lists/numbers.md", text)
        guard let document = await open(url) else {
            check("lists numbers: opens", false)
            return
        }
        let before = stamp(url)
        guard await keysArrive(in: document, "lists numbers") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func select(_ needle: String, length: Bool = false) {
            let found = (now() as NSString).range(of: needle)
            view.setSelectedRange(length ? found : NSRange(location: NSMaxRange(found), length: 0))
        }
        func expect(_ name: String, _ want: String, selected: String, caret: Bool = false) {
            let found = (want as NSString).range(of: selected)
            let wanted = caret ? NSRange(location: NSMaxRange(found), length: 0) : found
            check("lists numbers: \(name)", now() == want && view.selectedRange() == wanted,
                  "\(now().debugDescription) selection \(view.selectedRange()), want \(want.debugDescription) selection \(wanted)")
        }
        func undo(_ name: String, _ want: String) async {
            await press("z", [.command])
            check("lists numbers: one ⌘Z takes back \(name)", now() == want, now().debugDescription)
        }
        let nested = "Steps\n\n1. one\n   1. two\n2. three\n3. four\n4. five\n"

        select("2. two")
        await drain()
        await press(.tab)
        expect("Tab on 2: in as 1, and 3, 4, 5 become 2, 3, 4", nested, selected: "   1. two", caret: true)
        await press(.backTab, [.shift])
        expect("⇧Tab: back out as 2, and the numbers as they were", text, selected: "2. two", caret: true)
        await undo("the ⇧Tab", nested)
        await undo("the Tab", text)

        let three = "Steps\n\n1. one\n   1. two\n   2. three\n   3. four\n2. five\n"
        select("two\n3. three\n4. four", length: true)
        await drain()
        await press(.tab)
        expect("Tab on three selected items: in together, 1 to 3, and 5 becomes 2", three, selected: "two\n   2. three\n   3. four")
        await press(.backTab, [.shift])
        expect("⇧Tab on the three: out together, the numbers as they were", text, selected: "two\n3. three\n4. four")
        await undo("the ⇧Tab on three", three)
        await undo("the Tab on three", text)

        select("one\n2. two", length: true)
        await drain()
        await press(.tab)
        expect("Tab on a selection from the first item: nothing moves, no tab typed", text, selected: "one\n2. two")

        // His other edits: a whole line deleted with ⌫ or cut, a join by forward delete, two items
        // pasted. The list counts by one again, and one ⌘Z gives the bytes before.
        let deleted = "Steps\n\n1. one\n2. two\n3. four\n4. five\n"
        select("3. three\n", length: true)
        await drain()
        await press(.delete)
        expect("⌫ on the whole line 3. three: 4, 5 become 3, 4", deleted, selected: "two\n", caret: true)
        await undo("the ⌫ and its numbers", text)
        let pasteboard = NSPasteboard.general.string(forType: .string)
        select("3. three\n", length: true)
        await drain()
        await press("x", [.command])
        expect("⌘X on the whole line 3. three: 4, 5 become 3, 4", deleted, selected: "two\n", caret: true)
        await undo("the ⌘X and its numbers", text)
        select("2. two")
        await drain()
        await press(keyCode: 117, [])
        expect("forward delete joins 2 and 3: 4, 5 become 3, 4", "Steps\n\n1. one\n2. two3. three\n3. four\n4. five\n",
               selected: "2. two", caret: true)
        await undo("the forward delete and its numbers", text)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("1. p\n2. q\n", forType: .string)
        select("two\n")
        await drain()
        await press("v", [.command])
        expect("⌘V of two items before 3: they take 3 and 4, the rest counts on",
               "Steps\n\n1. one\n2. two\n3. p\n4. q\n5. three\n6. four\n7. five\n", selected: "4. q\n", caret: true)
        await undo("the ⌘V and its numbers", text)
        NSPasteboard.general.clearContents()
        if let pasteboard { NSPasteboard.general.setString(pasteboard, forType: .string) }

        let nine = "8. eight\n   1. sub\n9. nine\n   nested\n"
        let nineURL = write("lists/nine.md", nine)
        guard let other = await open(nineURL) else {
            check("lists numbers: the second file opens", false)
            return
        }
        guard await keysArrive(in: other, "lists nine") else { return }
        let otherView = textView(other)
        otherView.setSelectedRange(NSRange(location: NSMaxRange((nine as NSString).range(of: "1. sub")), length: 0))
        await drain()
        await press(.backTab, [.shift])
        let ten = "8. eight\n9. sub\n10. nine\n    nested\n"
        check("lists numbers: ⇧Tab makes 9 into 10, its nested line moves with it", other.content.snapshot() == ten
              && otherView.selectedRange() == NSRange(location: NSMaxRange((ten as NSString).range(of: "9. sub")), length: 0),
              "\(other.content.snapshot().debugDescription) selection \(otherView.selectedRange())")
        await press("z", [.command])
        check("lists numbers: one ⌘Z takes back the ⇧Tab and the 10", other.content.snapshot() == nine, other.content.snapshot().debugDescription)
        check("lists numbers: the files were never written", stamp(url) == before && bytes(url) == Array(text.utf8)
              && bytes(nineURL) == Array(nine.utf8))
    }
}
