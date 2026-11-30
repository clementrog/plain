import AppKit
import PlainKit

/// View > Bigger (⌘+ and ⌘=), Smaller (⌘-),
/// and Actual Size (⌘0) change the size of the text of every tab, and nothing else: not the text, not
/// the edited mark, not undo, not the line at the top, not the selection. Clicks land where they did.
extension SelfTest {
    /// The View menu and the place of an item in it.
    func viewItem(_ title: String) -> (menu: NSMenu, index: Int)? {
        guard let view = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
              let index = view.items.firstIndex(where: { $0.title == title }) else { return nil }
        return (view, index)
    }

    /// Whether the menu has an item on, as it would show it when opened.
    func isEnabled(view title: String) -> Bool {
        guard let (menu, index) = viewItem(title) else { return false }
        menu.update()
        return menu.items[index].isEnabled
    }

    /// Chooses a View item the way a click on it does.
    func chooseView(_ title: String) async -> Bool {
        guard let (menu, index) = viewItem(title) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        await drain()
        return true
    }

    func pointSize(_ document: Document, at needle: String) -> CGFloat? {
        let location = index(of: needle, in: document)
        guard location < document.content.storage.length else { return nil }
        return (document.content.storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.pointSize
    }

    func testSize() async {
        var text = "# Sizes\n\nSome **bold** text and `code`.\n\n- [ ] first task\n- [ ] second task\n- third item\n\n"
            + "| Name | Value |\n|---|---|\n| a | b |\n\n"
        for line in 1...200 {
            text += "Line \(line) holds enough words to run past the width of the window at a larger size of the text.\n"
        }
        let first = write("size/first.md", text)
        let second = write("size/second.md", "Second **tab**.\n")
        guard let one = await open(first), let two = await open(second), let controller = one.editorController else {
            check("size: the files open", false)
            return
        }
        defer { PlainEditorView.fontSize = Theme.actualSize }
        let storedBefore = UserDefaults.standard.object(forKey: Fonts.sizeKey)
        check("size: a check run starts at 13 pt, View has Bigger, Smaller and Actual Size",
              Theme.fontSize == 13 && pointSize(one, at: "Some") == 13 && viewItem("Bigger") != nil && viewItem("Smaller") != nil
                && viewItem("Actual Size") != nil)
        window(one)?.makeKeyAndOrderFront(nil)
        await drain()
        guard await keysArrive(in: one, "size") else { return }

        // Scrolled down, with a selection inside a line.
        controller.restore(EditorWindowController.Place(topLine: 60, offset: 0, caretLine: 0, caretColumn: 0))
        let line70 = index(of: "Line 70 holds", in: one)
        textView(one).setSelectedRange(NSRange(location: line70 + 5, length: 2))
        await drain()
        // Laid out first: before that, the place read from the estimated layout can be a line or two off
        // (View > Font sees the same).
        editor(one).layoutManager.ensureLayout(for: editor(one).container)
        let before = controller.place()
        let selection = textView(one).selectedRange()

        check("size: View > Bigger can be chosen", await chooseView("Bigger"))
        check("size: Bigger draws every tab at 14 pt, a level 1 heading at 23",
              Theme.fontSize == 14 && pointSize(one, at: "Some") == 14 && pointSize(two, at: "Second") == 14 && pointSize(one, at: "Sizes") == 23,
              "\(pointSize(one, at: "Some") ?? 0) \(pointSize(two, at: "Second") ?? 0) \(pointSize(one, at: "Sizes") ?? 0)")
        let after = controller.place()
        check("size: the same line stays at the top, the selection is kept, nothing is edited or undoable",
              after.topLine == before.topLine && abs(after.offset - before.offset) < 1 && textView(one).selectedRange() == selection
                && !one.isDocumentEdited && !two.isDocumentEdited && one.undoManager?.canUndo != true && one.content.snapshot() == text,
              "top \(before.topLine)+\(before.offset) -> \(after.topLine)+\(after.offset), selection \(selection) -> \(textView(one).selectedRange())")

        // The keys, read by the character they type.
        await press("=", [.command])
        check("size: ⌘= is Bigger", Theme.fontSize == 15, "\(Theme.fontSize)")
        post(characters: "+", code: 24, [.command, .shift])
        await drain()
        check("size: ⌘+ is Bigger", Theme.fontSize == 16, "\(Theme.fontSize)")
        await press("-", [.command])
        check("size: ⌘- is Smaller", Theme.fontSize == 15, "\(Theme.fontSize)")
        await press("0", [.command])
        check("size: ⌘0 is Actual Size", Theme.fontSize == 13 && pointSize(one, at: "Some") == 13, "\(Theme.fontSize)")
        await press("=", [.command])
        post(characters: "à", code: 29, [.command])
        await drain()
        check("size: ⌘ on the key with 0 on it, à on a French keyboard, is Actual Size", Theme.fontSize == 13, "\(Theme.fontSize)")
        check("size: the text of every tab is unchanged and nothing is edited",
              one.content.snapshot() == text && two.content.snapshot() == "Second **tab**.\n" && !one.isDocumentEdited && !two.isDocumentEdited)

        // The ends: Smaller is off at 11, Bigger at 24.
        for _ in 0..<4 { await press("-", [.command]) }
        check("size: at 11 pt Smaller is off, Bigger on", Theme.fontSize == 11 && !isEnabled(view: "Smaller") && isEnabled(view: "Bigger"),
              "\(Theme.fontSize)")
        for _ in 0..<10 { await press("=", [.command]) }
        check("size: at 24 pt Bigger is off, Smaller on", Theme.fontSize == 24 && !isEnabled(view: "Bigger") && isEnabled(view: "Smaller"),
              "\(Theme.fontSize)")

        // A click right after a zoom lands on the character under it.
        _ = await chooseView("Actual Size")
        await press("=", [.command])
        await press("=", [.command])
        await press("=", [.command])
        await press("=", [.command])
        check("size: at 18 pt", Theme.fontSize == 18, "\(Theme.fontSize)")
        controller.restore(EditorWindowController.Place(topLine: 0, offset: 0, caretLine: 0, caretColumn: 0))
        await drain()
        let target = index(of: "bold** text", in: one, offset: 2)
        await click(on: target, in: one)
        check("size: at 18 pt a click inside a word puts the caret there", caret(one) == target, "caret \(caret(one)), wanted \(target)")
        let cell = index(of: "| b |", in: one, offset: 2)
        await click(on: cell, in: one)
        check("size: at 18 pt a click in a table cell puts the caret there", caret(one) == cell, "caret \(caret(one)), wanted \(cell)")

        // Room above a task that follows another, after the caret leaves its line.
        let secondTask = index(of: "second task", in: one, offset: 3)
        await click(on: secondTask, in: one)
        await click(on: index(of: "Some", in: one, offset: 1), in: one)
        let lines = drawn(one)
        let taskLine = lines.first { $0.visible.hasSuffix("second task") }
        check("size: at 18 pt, a task right under another keeps its room above once the caret leaves it",
              taskLine?.height == Theme.lineHeight + Theme.itemSpace && Theme.itemSpace == Theme.scaled(4),
              "\(taskLine?.height ?? 0) vs \(Theme.lineHeight) + \(Theme.itemSpace)")

        await press("0", [.command])
        check("size: back at 13 pt", Theme.fontSize == 13 && pointSize(two, at: "Second") == 13)
        check("size: a check run does not store the size", UserDefaults.standard.object(forKey: Fonts.sizeKey) as? NSObject == storedBefore as? NSObject)
        check("size: no file was written", self.text(first) == text && self.text(second) == "Second **tab**.\n")
    }
}
