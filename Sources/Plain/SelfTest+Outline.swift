import AppKit
import PlainKit

/// ⇧⌘O lists the headings to jump to one, and a ⌘-click on `plan.md:42`
/// opens it at that line. Through real keys and clicks.
extension SelfTest {
    /// A long report: front matter, then 30 parts of 12 lines, each with a heading, a heading under
    /// it and a code block that holds a `#` line.
    static let outlineText: String = {
        var text = "---\n# not: a heading\n---\n"
        for part in 1...30 {
            text += "# Part \(part)\n\nOne line.\nTwo lines.\n\n## Detail \(part)\n\n```sh\n# code \(part)\n```\n\nEnd.\n"
        }
        return text
    }()

    /// Where line `number`, from 1, starts in a text.
    private func start(ofLine number: Int, in text: String) -> Int {
        text.components(separatedBy: "\n").prefix(number - 1).reduce(0) { $0 + ($1 as NSString).length + 1 }
    }

    /// Where the line at the top of the window starts.
    func topLine(_ document: Document) -> Int {
        let view = textView(document)
        guard let layout = view.layoutManager, let container = view.textContainer else { return -1 }
        let point = NSPoint(x: 0, y: view.visibleRect.minY - view.textContainerOrigin.y + 1)
        let character = layout.characterIndexForGlyph(at: layout.glyphIndex(for: point, in: container))
        return (view.string as NSString).lineRange(for: NSRange(location: character, length: 0)).location
    }

    private var sections: Commands.Palette? {
        guard let shown = Commands.shown, shown.isShown, shown.inSections else { return nil }
        return shown
    }

    func testOutline() async {
        let text = Self.outlineText
        let url = write("outline/long.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("outline: opens", false)
            return
        }
        guard await keysArrive(in: document, "outline") else { return }
        let view = textView(document)
        let source = text as NSString

        // ⇧⌘O: the palette on its list of sections, every heading in order. None from the front matter or the code.
        await press(keyCode: 31, [.maskCommand, .maskShift])
        await until(2) { self.sections != nil }
        let expected = (1...30).flatMap { ["Part \($0)", "Detail \($0)"] }
        check("outline: ⇧⌘O shows the sections, in order, none from front matter or code",
              sections?.titles == expected, "\(sections?.titles.prefix(6) ?? [])")
        check("outline: a section under another names it at the right", sections?.titles.first == "Part 1"
              && { () -> Bool in
                  guard let list = sections else { return false }
                  list.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
                  defer { list.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
                  return list.selectedHint == "in Part 1"
              }(), "\(sections?.selectedHint ?? "none")")
        // It opens at the caret, beside its line, not over it.
        await pause(0.3)
        let caretOnScreen = window.convertToScreen(view.convert(editor(document).caretRect(), to: nil))
        let listFrame = sections?.panel?.frame ?? .zero
        check("outline: the list opens next to the caret, without covering its line",
              !listFrame.isEmpty && !listFrame.intersects(caretOnScreen)
                && (abs(listFrame.maxY - caretOnScreen.minY) < 40 || abs(listFrame.minY - caretOnScreen.maxY) < 40),
              "list \(listFrame) caret \(caretOnScreen)")

        // Typing filters and completes in grey; ⇥ takes the completion; ↓ moves; Return picks.
        await type("par")
        check("outline: typing completes the first section that starts with it, in grey", sections?.completion == "t 1",
              "\(sections?.completion ?? "none")")
        await press(.tab)
        check("outline: ⇥ takes the completion", sections?.field.stringValue == "Part 1" && sections?.titles.first == "Part 1",
              "\(sections?.field.stringValue ?? "none")")
        for _ in 0..<6 { await press(.delete) }
        await press(.delete)
        check("outline: ⌫ in an empty field comes back to the commands", Commands.shown?.isShown == true && sections == nil
              && Commands.shown?.headers.isEmpty == false, "\(Commands.shown?.headers ?? [])")
        // "go to " in the commands goes straight to the sections, the name typed there.
        await type("go to detail 1")
        check("outline: 'go to ' in ⌘K opens the sections with what follows",
              sections?.field.stringValue == "detail 1" && sections?.titles == ["Detail 1"] + (10...19).map { "Detail \($0)" },
              "\(sections?.field.stringValue ?? "none") \(sections?.titles ?? [])")
        await press(.down)
        check("outline: ↓ selects the next section", sections?.selectedTitle == "Detail 10", "\(sections?.selectedTitle ?? "none")")
        await press(.returnKey)
        await until(2) { Commands.shown == nil }
        let detail = source.range(of: "## Detail 10\n").location
        await until(2) { self.caret(document) == detail && self.topLine(document) == detail }
        check("outline: Return closes the list and puts the heading at the top, the caret at its start",
              Commands.shown == nil && caret(document) == detail && topLine(document) == detail && window.firstResponder === view,
              "caret \(caret(document)) top \(topLine(document)) want \(detail)")

        // A click on a row picks it.
        await press(keyCode: 31, [.maskCommand, .maskShift])
        let shownAgain = await until(2) { self.sections != nil }
        var clicked = "no list"
        if let list = sections, let panel = list.panel,
           let row = list.titles.firstIndex(of: "Part 25") {
            await pause(0.2)
            list.table.scrollRowToVisible(row)
            await drain()
            let rect = list.table.rect(ofRow: row)
            let point = list.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            clicked = "row \(row) at \(point) in \(panel.frame)"
            await click(at: point, in: panel)
        }
        let part = source.range(of: "# Part 25\n").location
        await until(2) { self.caret(document) == part && Commands.shown == nil && self.topLine(document) == part }
        check("outline: a click on a section jumps to it", Commands.shown == nil && caret(document) == part && topLine(document) == part,
              "shown again \(shownAgain), \(clicked), caret \(caret(document)) top \(topLine(document)) want \(part)")

        // Escape closes the list and leaves the caret where it was.
        await press(keyCode: 31, [.maskCommand, .maskShift])
        await until(2) { self.sections != nil }
        await press(.escape)
        await until(2) { Commands.shown == nil }
        check("outline: Escape closes the list, nothing moves", Commands.shown == nil && caret(document) == part)
        check("outline: no byte changed", document.content.snapshot() == text && !document.isDocumentEdited)

        // Off in YAML: a `#` comment is not a heading, and ⇧⌘O neither shows a list nor types.
        let yaml = write("outline/config.yaml", "# comment\nkey: 1\n")
        if let other = await open(yaml) {
            let item = NSMenuItem(title: "", action: #selector(EditorTextView.showHeadings(_:)), keyEquivalent: "")
            await press(keyCode: 31, [.maskCommand, .maskShift])
            await pause(0.3)
            check("outline: off in YAML", sections == nil && !textView(other).validateMenuItem(item)
                  && other.content.snapshot() == "# comment\nkey: 1\n", "shown \(sections != nil)")
        } else {
            check("outline: the YAML file opens", false)
        }
    }

    func testLineLinks() async {
        let text = Self.outlineText
        let long = write("lines/long.md", text)
        let lineCount = text.components(separatedBy: "\n").count - 1
        let links = "[to 42](long.md:42) [col](long.md:30:5) [anchor](long.md#L50) [past](long.md:99999) [plain](long.md)\n"
        let url = write("lines/main.md", links)
        guard let main = await open(url) else {
            check("line links: opens", false)
            return
        }
        guard await keysArrive(in: main, "line links") else { return }

        for (label, line) in [("to 42", 42), ("col", 30), ("anchor", 50), ("past", lineCount)] {
            window(main)?.makeKeyAndOrderFront(nil)
            await drain()
            await click(on: index(of: label, in: main, offset: 1), in: main, [.command])
            let start = start(ofLine: line, in: text)
            await until(3) {
                guard let doc = self.document(at: long), NSApp.keyWindow === self.window(doc) else { return false }
                return self.caret(doc) == start
            }
            guard let opened = document(at: long) else {
                check("line links: ⌘-click on [\(label)] opens long.md", false)
                continue
            }
            let atTop = line == lineCount
                ? textView(opened).visibleRect.contains(editor(opened).caretRect()) // the last line cannot go to the top
                : topLine(opened) == start
            check("line links: ⌘-click on [\(label)] opens long.md at line \(line), at the top, caret at its start",
                  documents.count == 2 && NSApp.keyWindow === window(opened) && caret(opened) == start && atTop,
                  "documents \(documents.count) caret \(caret(opened)) top \(topLine(opened)) want \(start)")
        }

        // A link without a line number selects the open tab without moving the caret.
        guard let opened = document(at: long) else { return }
        let before = caret(opened)
        window(main)?.makeKeyAndOrderFront(nil)
        await drain()
        await click(on: index(of: "plain", in: main, offset: 1), in: main, [.command])
        await until(3) { NSApp.keyWindow === self.window(opened) }
        check("line links: a link with no line selects the open tab and moves nothing",
              documents.count == 2 && NSApp.keyWindow === window(opened) && caret(opened) == before)
        check("line links: no byte changed", main.content.snapshot() == links && opened.content.snapshot() == text
              && !main.isDocumentEdited && !opened.isDocumentEdited)
    }
}
