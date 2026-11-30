import AppKit
import PlainKit

/// `@` at the start of a word lists the Markdown files near the document,
/// typing narrows the list, Return or a click writes a link to the file picked. Through real keys and clicks.
extension SelfTest {
    private func mention(_ document: Document) -> Mention? { editor(document).mention }

    func testMention() async {
        // A git repository: the file typed in, a file open in another tab, two more, and a YAML file.
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("mention/repo/.git"), withIntermediateDirectories: true)
        let fixture = "---\nowner: x\n---\nSome `code here` and text.\n\n```\nblock\n```\n\n"
        let url = write("mention/repo/docs/plan.md", fixture)
        let other = write("mention/repo/other.md", "# Other one\n")
        let spec = write("mention/repo/SPEC.md", "Intro\n\n# The spec\n")
        write("mention/repo/notes/my ideas.md", "# Ideas\n")
        let yaml = write("mention/repo/config.yml", "key: 1\n")
        guard await open(other) != nil, let document = await open(url), let tab = window(document) else {
            check("mention: opens", false)
            return
        }
        guard await keysArrive(in: document, "mention") else { return }
        let view = textView(document)
        func caretAtEnd() {
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        }

        // `@` at the start of a line: the list, under the `@`, the open tab first. The keyboard stays in the text.
        caretAtEnd()
        await type("@")
        await until(2) { self.mention(document)?.paths.count == 3 }
        let at = (view.string as NSString).length - 1
        let list = mention(document)?.list
        check("mention: @ opens the list, the file open in another tab first, then the others, newest first",
              mention(document)?.paths == ["other.md", "notes/my ideas.md", "SPEC.md"] && list?.panel.isVisible == true,
              "\(mention(document)?.paths ?? []) visible \(list?.panel.isVisible ?? false)")
        check("mention: the keyboard stays in the text", NSApp.keyWindow === tab && tab.firstResponder === view,
              "key \(String(describing: NSApp.keyWindow)) responder \(String(describing: tab.firstResponder))")
        if let panel = list?.panel, let layout = view.layoutManager {
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at), effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let onScreen = tab.convertToScreen(view.convert(line, to: nil))
            check("mention: the list sits just under the line of the @, without covering it",
                  !panel.frame.intersects(onScreen.insetBy(dx: 0, dy: 1)) && abs(panel.frame.maxY - onScreen.minY) < 8,
                  "list \(panel.frame) line \(onScreen)")
        }

        // Typing narrows it, loosely; ↓ and ↑ move; Return writes the link, one undo step.
        await type("my id")
        await until(2) { self.mention(document)?.paths == ["notes/my ideas.md"] }
        check("mention: typing narrows the list", mention(document)?.paths == ["notes/my ideas.md"], "\(mention(document)?.paths ?? [])")
        await press(.returnKey)
        let linked = fixture + "[Ideas](../notes/my%20ideas.md)"
        check("mention: Return writes a link to the file, its heading as the text, the caret after it",
              view.string == linked && mention(document) == nil && caret(document) == (linked as NSString).length,
              view.string.debugDescription)
        await press("z", [.command])
        check("mention: one ⌘Z takes the link back to what was typed", view.string == fixture + "@my id", view.string.debugDescription)
        check("mention: undoing does not open the list again", mention(document) == nil)
        // Undo selects what it put back, as everywhere on the Mac: the caret goes after it.
        caretAtEnd()

        // Escape closes it and leaves what was typed; arrows move in it.
        await type(" @")
        await until(2) { self.mention(document)?.paths.count == 3 }
        await press(.down)
        let second = mention(document)?.selectedPath
        await press(.down)
        await press(.up)
        check("mention: ↓ and ↑ move in the list", second == "notes/my ideas.md" && mention(document)?.selectedPath == "notes/my ideas.md",
              "\(second ?? "none") then \(mention(document)?.selectedPath ?? "none")")
        await type("sp")
        await press(.escape)
        check("mention: Escape closes the list and leaves the @ and the typing as text",
              mention(document) == nil && view.string == fixture + "@my id @sp" && list?.panel.isVisible == false,
              view.string.debugDescription)
        await type("x")
        check("mention: typing on after Escape does not open it again", mention(document) == nil)

        // A click on a row picks it, and a ⌘-click on the new link opens the file.
        await type(" @")
        await until(2) { self.mention(document)?.paths.count == 3 }
        if let shown = mention(document), let row = shown.paths.firstIndex(of: "SPEC.md") {
            let table = shown.list.table
            let rect = table.rect(ofRow: row)
            await click(at: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), in: shown.list.panel)
        }
        let clicked = fixture + "@my id @spx [The spec](../SPEC.md)"
        check("mention: a click on a row writes its link", view.string == clicked && mention(document) == nil, view.string.debugDescription)
        await click(on: index(of: "The spec", in: document, offset: 2), in: document, [.command])
        await until(3) { self.document(at: spec).map { NSApp.keyWindow === self.window($0) } == true }
        check("mention: ⌘-click on the link opens the file", self.document(at: spec).map { NSApp.keyWindow === window($0) } == true,
              "key \(NSApp.keyWindow?.title ?? "none")")
        tab.makeKeyAndOrderFront(nil)
        await until(2) { NSApp.keyWindow === tab }

        // `@` typed before a word: → moves past what was typed, the list closes, and the word is never replaced.
        caretAtEnd()
        await type(" See README later")
        let word = (view.string as NSString).range(of: "README later").location
        view.setSelectedRange(NSRange(location: word, length: 0))
        await type("@")
        let opened = await until(2) { self.mention(document) != nil }
        await press(.right)
        check("mention: → past what was typed after @ closes the list", opened && mention(document) == nil,
              "opened \(opened), still open \(mention(document) != nil)")
        await press(.returnKey)
        check("mention: Return then types a line break, the word after the @ is left as it was",
              view.string.hasSuffix(" See @R\nEADME later"), view.string.debugDescription)

        // Not inside a word, not in code, not in front matter.
        caretAtEnd()
        let before = view.string
        view.breakUndoCoalescing()
        await type(" name@mail")
        check("mention: an @ inside a word (an address) is text", mention(document) == nil)
        for (label, needle) in [("inline code", "here`"), ("a code block", "block"), ("front matter", "x\n---")] {
            let place = (view.string as NSString).range(of: needle).location
            view.setSelectedRange(NSRange(location: place, length: 0))
            view.breakUndoCoalescing()
            await type("@")
            check("mention: no list in \(label)", mention(document) == nil)
            await press("z", [.command])
        }
        check("mention: the text is as typed", view.string == before + " name@mail", view.string.debugDescription)

        // A file over 100 KB is styled off the main thread: the list opens once that is done.
        let big = write("mention/repo/big.md", String(repeating: "A line of text that fills the file.\n", count: 3_000))
        if let large = await open(big) {
            textView(large).setSelectedRange(NSRange(location: (textView(large).string as NSString).length, length: 0))
            await type("@")
            await until(3) { self.mention(large) != nil }
            check("mention: in a file over 100 KB the list opens too", mention(large) != nil)
            await press(.escape)
        }

        // Not in YAML; in a file never saved, the list says there is nothing to mention yet.
        if let config = await open(yaml) {
            await type("@")
            check("mention: no list in a YAML file", mention(config) == nil)
        }
        await press("n", [.command])
        if let untitled = documents.first(where: { $0.fileURL == nil }) {
            await until(2) { NSApp.keyWindow === self.window(untitled) }
            await type("@")
            check("mention: a file never saved says there is nothing to mention yet",
                  mention(untitled) != nil && mention(untitled)?.paths == [] && mention(untitled)?.list.panel.isVisible == true)
            await press(.returnKey)
            check("mention: there, Return types a line break", mention(untitled) == nil && textView(untitled).string == "@\n",
                  textView(untitled).string.debugDescription)
            // Once it has a file, as after Save As, the view knows it: @ lists the files near it.
            let saved = folder.appendingPathComponent("mention/repo/docs/saved.md")
            untitled.fileURL = saved
            check("mention: a tab given a file passes it to the view", editor(untitled).documentURL == saved,
                  "\(editor(untitled).documentURL?.path ?? "nil")")
        } else {
            check("mention: ⌘N opens an untitled tab", false)
        }
    }
}
