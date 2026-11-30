import AppKit
import PlainKit

/// `/toc` writes a table of contents that follows the headings, its links
/// go to them, ⌃⌘S shows the contents card, ⌘K finds it with its levels. Through real keys and clicks.
extension SelfTest {
    /// A report with a title, three parts and two under the second, each long enough to scroll.
    static let contentsText: String = {
        let filler = (1...25).map { "Line \($0) of the part." }.joined(separator: "\n")
        return "# Plan\n\nIntro.\n\n\n\n## Goal\n\n\(filler)\n\n## Steps\n\n### Read the rows\n\n\(filler)\n\n"
            + "### Write the file\n\n\(filler)\n\n## Risks\n\n\(filler)\n\(filler)\n\(filler)\n"
    }()

    func testContents() async {
        let text = Self.contentsText
        let url = write("contents/plan.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("contents: opens", false)
            return
        }
        guard await keysArrive(in: document, "contents") else { return }
        let view = textView(document)
        let editor = editor(document)
        func now() -> String { document.content.snapshot() }
        let blank = index(of: "Intro.\n\n", in: document, offset: 8)

        // `/toc h1-h2`: one row, its levels at the right; Return writes the list; one ⌘Z gives the typing back.
        view.setSelectedRange(NSRange(location: blank, length: 0))
        await type("/toc h1-h2")
        let slash = editor.slash
        check("contents: /toc h1-h2 shows the table of contents alone", slash?.titles == ["Table of Contents"], "\(slash?.titles ?? [])")
        await press(.returnKey)
        let wide = "<!-- toc h1-h2 -->\n- [Plan](#plan)\n  - [Goal](#goal)\n  - [Steps](#steps)\n  - [Risks](#risks)\n"
        check("contents: Return writes the marker and the list, H1 and H2", now().contains("Intro.\n\n" + wide), now().prefix(200).debugDescription)
        await press("z", [.command])
        check("contents: one ⌘Z gives back what was typed", now() == (text as NSString).replacingCharacters(in: NSRange(location: blank, length: 0), with: "/toc h1-h2"),
              now().prefix(120).debugDescription)
        // The undo selects what it gave back: one ⌫ takes it.
        view.setSelectedRange(NSRange(location: blank, length: 10))
        await press(.delete)

        // `/toc` alone: the levels under the title, H2 and H3.
        await type("/toc")
        await press(.returnKey)
        let list = "<!-- toc h2-h3 -->\n- [Goal](#goal)\n- [Steps](#steps)\n  - [Read the rows](#read-the-rows)\n  - [Write the file](#write-the-file)\n- [Risks](#risks)\n"
        check("contents: /toc writes H2 and H3 under the title", now().contains("Intro.\n\n" + list), now().prefix(260).debugDescription)

        // The user renames a heading. The list waits until the caret leaves it, then updates.
        let steps = index(of: "## Steps", in: document, offset: 8)
        await click(on: steps - 1, in: document)
        view.setSelectedRange(NSRange(location: steps, length: 0))
        await type(" ahead")
        await pause(0.2)
        check("contents: while the caret is on the heading, the list waits", now().contains("- [Steps](#steps)") && now().contains("## Steps ahead"))
        await press(.down)
        await until(2) { now().contains("- [Steps ahead](#steps-ahead)") }
        check("contents: once the caret leaves the heading, the list follows", now().contains("- [Steps ahead](#steps-ahead)")
              && !now().contains("(#steps)"), now().prefix(260).debugDescription)

        // ⌘-click on a link of the list: its heading at the top, the caret at its start.
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        await drain()
        let risksLink = index(of: "[Risks](#risks)", in: document, offset: 1)
        await click(on: risksLink, in: document, [.command])
        let risks = index(of: "## Risks", in: document)
        await until(2) { self.caret(document) == risks && self.topLine(document) == risks }
        check("contents: ⌘-click on a link of the list goes to its heading", caret(document) == risks && topLine(document) == risks,
              "caret \(caret(document)) top \(topLine(document)) want \(risks)")

        // ⌃⌘S: the card, at the top right, the title left out, the section in view marked; a click goes there.
        await press("s", [.control, .command])
        await until(2) { editor.contentsCard?.isHidden == false }
        let card = editor.contentsCard
        check("contents: ⌃⌘S shows the card, the title left out", card?.isHidden == false
              && card?.titles == ["Goal", "Steps ahead", "Read the rows", "Write the file", "Risks"], "\(card?.titles ?? [])")
        check("contents: the card marks the section in view", card?.currentTitle == "Risks", card?.currentTitle ?? "none")
        if let card, card.superview != nil {
            let frame = card.convert(card.bounds, to: nil)
            check("contents: the card is at the top right of the text", frame.maxX > window.contentLayoutRect.maxX - 40
                  && frame.maxY > window.contentLayoutRect.maxY - 80, "\(frame) in \(window.contentLayoutRect)")
            let row = NSPoint(x: 60, y: ContentsCard.headerHeight + ContentsCard.rowHeight / 2 + 6)
            await click(at: card.convert(row, to: nil), in: window)
        }
        let goal = index(of: "## Goal", in: document)
        await until(2) { self.caret(document) == goal && self.topLine(document) == goal }
        check("contents: a click on a row of the card goes to its heading", caret(document) == goal && topLine(document) == goal,
              "caret \(caret(document)) top \(topLine(document)) want \(goal)")
        await until(1) { card?.currentTitle == "Goal" }
        check("contents: the card then marks that section", card?.currentTitle == "Goal", card?.currentTitle ?? "none")
        let menus = (NSApp.mainMenu?.items ?? []).compactMap { $0.submenu }
        let item = menus.flatMap { $0.items }.first { $0.action == #selector(EditorTextView.toggleContents(_:)) }
        if let item { _ = view.validateMenuItem(item) }
        check("contents: View says Hide Contents while the card shows", item?.title == "Hide Contents", item?.title ?? "no item")
        await press("s", [.control, .command])
        await until(2) { editor.contentsCard?.isHidden == true }
        check("contents: ⌃⌘S again hides it", editor.contentsCard?.isHidden == true)

        // ⌘K, toc h1: the table of contents at H1, its levels at the right.
        let end = (now() as NSString).length
        view.setSelectedRange(NSRange(location: end, length: 0))
        await type("\n\n")
        await press("k", [.command])
        await until(2) { Commands.shown?.isShown == true }
        await type("toc h1")
        check("contents: ⌘K, toc h1 finds the table of contents at H1", Commands.shown?.titles == ["Table of Contents"]
              && Commands.shown?.selectedHint == "H1", "\(Commands.shown?.titles ?? []) \(Commands.shown?.selectedHint ?? "none")")
        await press(.returnKey)
        await until(2) { Commands.shown == nil }
        check("contents: Return writes it at the caret", now().hasSuffix("\n\n<!-- toc h1 -->\n- [Plan](#plan)\n"), String(now().suffix(80)).debugDescription)
        check("contents: nothing was written to the file", self.text(url) == text)
        _ = window
    }
}
