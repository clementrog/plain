import AppKit
import PlainKit

/// View > Font. Chosen from the menu, it draws every open tab in that font, and changes
/// nothing else: not the text, not the edited mark, not undo, not the line at the top, not the selection.
extension SelfTest {
    /// The View > Font menu and the place of an item in it.
    func fontItem(_ title: String) -> (menu: NSMenu, index: Int)? {
        guard let view = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
              let fonts = view.items.first(where: { $0.title == "Font" })?.submenu,
              let index = fonts.items.firstIndex(where: { $0.title == title }) else { return nil }
        return (fonts, index)
    }

    /// Chooses an item the way a click on it does: the menu validates it, then sends its action.
    func chooseFont(_ title: String) async -> Bool {
        guard let (menu, index) = fontItem(title) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        await drain()
        return true
    }

    /// Whether the menu shows the check mark on an item, as it would when opened.
    func isChecked(_ title: String) -> Bool {
        guard let (menu, index) = fontItem(title) else { return false }
        menu.update()
        return menu.items[index].state == .on
    }

    func family(_ document: Document, at needle: String) -> String? {
        let location = index(of: needle, in: document)
        guard location < document.content.storage.length else { return nil }
        return (document.content.storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.familyName
    }

    func testFont() async {
        // Long lines that wrap in the mono font and not in the sans one: the line at the top of the
        // window has a different height above it in each font.
        var text = "# Fonts\n\nA **bold** word, `code` and [a link](https://e.com).\n\n| Name | Value |\n|---|---|\n"
            + "| **Déjà** | `x` |\n| iiii | WWWWWW |\n\n```\nlet x = 1\n```\n\n"
        for line in 1...200 {
            if line == 20 {
                // A link whose address, shown, takes several rows: a line that wraps differently revealed.
                text += "Line 20 has [a link](https://example.com/" + String(repeating: "long/path/", count: 30) + ") in it.\n"
                continue
            }
            text += "Line \(line) holds enough words to run past the width of the window in the mono font, "
                + "and it fits on one line in sans.\n"
        }
        let first = write("font/first.md", text)
        let second = write("font/second.md", "Second **tab** with `code`.\n")
        guard let one = await open(first), let two = await open(second), let controller = one.editorController else {
            check("font: the files open", false)
            return
        }
        let storedBefore = UserDefaults.standard.object(forKey: Fonts.key) as? String
        check("font: a check run starts in System Mono, and the menu says so",
              Theme.face == .mono && isChecked("System Mono") && !isChecked("System Sans"))
        window(one)?.makeKeyAndOrderFront(nil)
        await drain()
        guard await keysArrive(in: one, "font") else { return }

        // Scrolled down, then a selection inside a line. The caret leaves the first line, whose markers
        // it showed, and that line's layout is dropped: the font switch is the first to ask where the
        // window is after that. The place is read before the selection, which does not scroll.
        controller.restore(EditorWindowController.Place(topLine: 40, offset: 0, caretLine: 0, caretColumn: 0))
        await drain()
        let before = controller.place()
        let line50 = index(of: "Line 50 holds", in: one)
        textView(one).setSelectedRange(NSRange(location: line50 + 5, length: 2))
        await drain()
        let selection = textView(one).selectedRange()

        let chose = await chooseFont("System Sans")
        let sans = Theme.sans.familyName, mono = Theme.mono.familyName
        check("font: View > Font > System Sans is there and can be chosen", chose)
        check("font: System Sans draws the text of every tab in the sans font",
              family(one, at: "word") == sans && family(one, at: "bold") == sans && family(one, at: "Line 3 ") == sans
                && family(two, at: "Second") == sans && family(two, at: "tab") == sans,
              "\(String(describing: family(one, at: "word"))) \(String(describing: family(two, at: "tab")))")
        check("font: code stays in the mono font", family(one, at: "code") == mono && family(one, at: "let x") == mono
                && family(two, at: "code") == mono)
        check("font: the menu marks System Sans", isChecked("System Sans") && !isChecked("System Mono"))
        check("font: no tab is marked as edited and there is nothing to undo",
              !one.isDocumentEdited && !two.isDocumentEdited && one.undoManager?.canUndo != true && two.undoManager?.canUndo != true)
        check("font: the text of every tab is unchanged", one.content.snapshot() == text
                && two.content.snapshot() == "Second **tab** with `code`.\n")
        let after = controller.place()
        check("font: the same line stays at the top of the window, and the selection is kept",
              after.topLine == before.topLine && abs(after.offset - before.offset) < 1 && textView(one).selectedRange() == selection,
              "top \(before.topLine) -> \(after.topLine), offset \(before.offset) -> \(after.offset), "
                + "selection \(selection) -> \(textView(one).selectedRange())")
        let rows = drawn(one).filter { !$0.edges.isEmpty }
        check("font: the table is lined up in the sans font",
              rows.count == 4 && rows.allSatisfy { $0.edges.count == 3 }
                && (0..<3).allSatisfy { column in rows.allSatisfy { abs($0.edges[column] - rows[0].edges[column]) < 0.3 } },
              rows.map { $0.edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }.joined(separator: " / "))

        // A tab opened now is in the sans font too, and so is a letter typed in it.
        let third = write("font/third.md", "Third **tab**.\n")
        if let three = await open(third) {
            check("font: a tab opened after the choice is in the sans font", family(three, at: "Third") == sans)
            textView(three).setSelectedRange(NSRange(location: 5, length: 0))
            if await keysArrive(in: three, "font, in System Sans") {
                await press("w")
                await pause(0.1)
                check("font: a letter typed in System Sans is drawn in the sans font",
                      three.content.snapshot() == "Thirdw **tab**.\n" && family(three, at: "dw") == sans,
                      "\(three.content.snapshot().debugDescription) \(String(describing: family(three, at: "dw")))")
                await press("z", [.command])
            }
        }

        // A selection over several lines, from above the window, that starts on a line with a hidden link.
        window(one)?.makeKeyAndOrderFront(nil)
        await drain()
        _ = await chooseFont("System Mono")
        controller.restore(EditorWindowController.Place(topLine: 40, offset: 0, caretLine: 0, caretColumn: 0))
        await drain()
        let spanTop = controller.place()
        let span = NSRange(location: index(of: "Line 20 has", in: one, offset: 3),
                           length: index(of: "Line 45 holds", in: one) - index(of: "Line 20 has", in: one, offset: 3))
        textView(one).setSelectedRange(span)
        await drain()
        check("font: a selection from above the window over several lines, one with a hidden link: set up",
              spanTop.topLine == 40 && textView(one).revealedLine == nil, "top \(spanTop.topLine)")
        _ = await chooseFont("System Sans")
        let spanAfter = controller.place()
        check("font: with that selection, System Sans keeps the same line at the top and the selection",
              spanAfter.topLine == spanTop.topLine && abs(spanAfter.offset - spanTop.offset) < 1 && textView(one).selectedRange() == span,
              "top \(spanTop.topLine) -> \(spanAfter.topLine), offset \(spanTop.offset) -> \(spanAfter.offset), "
                + "selection \(span) -> \(textView(one).selectedRange())")
        _ = await chooseFont("System Mono")
        let spanBack = controller.place()
        check("font: and back in System Mono too", spanBack.topLine == spanTop.topLine && textView(one).selectedRange() == span,
              "top \(spanTop.topLine) -> \(spanBack.topLine)")
        _ = await chooseFont("System Sans")

        let beforeBack = controller.place()
        check("font: View > Font > System Mono can be chosen", await chooseFont("System Mono"))
        check("font: System Mono draws every tab in the mono font again",
              family(one, at: "word") == mono && family(two, at: "Second") == mono && isChecked("System Mono") && !isChecked("System Sans"))
        let back = controller.place()
        check("font: back in System Mono, the same line at the top, nothing edited, the text unchanged",
              back.topLine == beforeBack.topLine && !one.isDocumentEdited && !two.isDocumentEdited
                && one.content.snapshot() == text, "top \(beforeBack.topLine) -> \(back.topLine)")
        check("font: a check run does not store the choice",
              UserDefaults.standard.object(forKey: Fonts.key) as? String == storedBefore)
        check("font: no file was written", self.text(first) == text && self.text(second) == "Second **tab** with `code`.\n"
                && self.text(third) == "Third **tab**.\n")
    }
}
