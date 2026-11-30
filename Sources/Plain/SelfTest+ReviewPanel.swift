import AppKit
import PlainKit

/// The review panel. An agent's write gives three blocks under two headings. A
/// click on the counts opens the panel on the right, beside the text, the keys in it; the pointer
/// over it is the arrow, even while the text has the keys. ↓ then Return keeps a block: the text
/// stays, one undo step. Delete puts one back, ⌘Z brings it back, the panel still open. Esc closes
/// it. Edit > Review Edits (⌥⌘R) opens it and closes it again; so does "Review Edits" in the ⌘K
/// palette. ⌥⌘Y keeps all and the panel closes by itself.
extension SelfTest {
    private func restPointer(at point: NSPoint, of view: NSView) async {
        guard let window = view.window, let screen = NSScreen.screens.first else { return }
        let inWindow = view.convert(point, to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: screen.frame.height - onScreen.y))
        postMouse(.mouseMoved, at: inWindow, in: window)
        await drain()
        await pause(0.2)
    }

    func testReviewPanel() async {
        let first = "# Plan\n\nWe ship to ten people on Monday.\n\nAsk the team.\n\n## Later\n\nThe end.\n"
        let url = write("review-panel/plan.md", first)
        guard let document = await open(url), let controller = document.editorController, let window = window(document)
        else { return check("review panel: opens", false) }
        guard await keysArrive(in: document, "review panel") else { return }
        let view = textView(document)
        let marks = editor(document).changeMarks
        let second = "# Plan\n\nWe ship to twenty people on Monday.\n\nAsk the whole team.\n\n## Later\n\nThe very end.\n"
        rewrite(url, second, byRename: true)
        await until(4) { document.content.string == second && marks.isCurrent && marks.blocks.count == 3 }
        controller.layoutStrip()
        await drain()
        guard let content = window.contentView as? EditorContent, let counts = controller.countsInWindow else {
            return check("review panel: the counts show in the title", false, controller.titleView.text)
        }

        // From the counts.
        await click(at: NSPoint(x: counts.midX, y: counts.midY), in: window)
        await pause(0.45)
        guard let panel = controller.reviewPanel else { return check("review panel: a click on the counts opens it", false) }
        await until(2) { panel.frame.width == ReviewPanel.width }
        let editorFrame = content.editor.frame
        check("review panel: a click on the counts opens it on the right, beside the text, 380 pt, the keys in it, the counts pressed",
              panel.frame.width == ReviewPanel.width && abs(panel.frame.minX - editorFrame.maxX) < 0.5
                && abs(panel.frame.maxX - content.bounds.width) < 0.5 && window.firstResponder === panel && controller.titleView.pressed,
              "panel \(panel.frame) text \(editorFrame) content \(content.bounds) responder \(String(describing: window.firstResponder))")
        check("review panel: three blocks, each heading once, the first selected, no bar under the text",
              panel.list.blockViews.count == 3 && panel.list.headingTitles == ["Plan", "Later"] && panel.selected == 0
                && marks.panelBlock == 0 && marks.card?.isHidden != false,
              "\(panel.list.blockViews.count) \(panel.list.headingTitles) \(panel.selected)")
        let firstBlock = panel.shown.first
        check("review panel: a block shows the old line with its old word, then the new line with its new word, the line number once",
              firstBlock?.line == 3 && firstBlock?.old.map(\.text) == ["We ship to ten people on Monday."]
                && firstBlock?.new.map(\.text) == ["We ship to twenty people on Monday."]
                && firstBlock.map { ($0.new[0].text as NSString).substring(with: $0.new[0].words[0]) } == "twenty"
                && firstBlock.map { ($0.old[0].text as NSString).substring(with: $0.old[0].words[0]) } == "ten",
              String(describing: firstBlock))

        // ⌃⌘S with the panel's keys: the contents card shows, in the text, left of the panel.
        await press("s", [.control, .command])
        await until(2) { editor(document).contentsCard?.isHidden == false }
        check("review panel: ⌃⌘S while the panel has the keys shows the contents card, the keys still the panel's",
              editor(document).contentsCard?.isHidden == false && window.firstResponder === panel)
        if let card = editor(document).contentsCard, !card.isHidden {
            let cardFrame = card.convert(card.bounds, to: nil), panelFrame = panel.convert(panel.bounds, to: nil)
            check("review panel: the contents card stays in the text, left of the panel, not under or over it",
                  cardFrame.maxX <= panelFrame.minX - 8 && cardFrame.minX >= 0, "card \(cardFrame) panel \(panelFrame)")
        } else {
            check("review panel: the contents card shows with the panel open", false)
        }
        await press("s", [.control, .command])
        await until(2) { editor(document).contentsCard?.isHidden != false }
        check("review panel: ⌃⌘S again hides it", editor(document).contentsCard?.isHidden != false && !PlainEditorView.showsContents)
        // ⇧⌘O with the panel's keys: Go to Section opens, for the text.
        await press(keyCode: 31, [.maskCommand, .maskShift])
        await until(2) { Commands.shown?.isShown == true }
        check("review panel: ⇧⌘O while the panel has the keys opens Go to Section", Commands.shown?.isShown == true)
        await press(.escape)
        await until(2) { Commands.shown?.isShown != true }
        panel.takeKeys()

        // The arrow over the panel, even while the text has the keys.
        window.makeFirstResponder(view)
        if let block = panel.list.blockViews.first {
            await restPointer(at: NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY), of: view)
            await restPointer(at: NSPoint(x: block.bounds.midX, y: 8), of: block)
            check("review panel: the pointer over the panel is the arrow, never the I-beam", NSCursor.current == .arrow, "\(NSCursor.current)")
            await click(at: block.convert(NSPoint(x: block.bounds.midX, y: 8), to: nil), in: window)
            check("review panel: a click on a block selects it and gives the panel the keys", window.firstResponder === panel && panel.selected == 0)
        }

        // ↓ then Return: that block is kept, the text stays.
        await press(.down)
        check("review panel: ↓ selects the next block, the text shows it as the change in focus",
              panel.selected == 1 && marks.panelBlock == 1 && panel.list.blockViews[1].selected, "\(panel.selected)")
        await press(.returnKey)
        await until(1) { marks.blocks.count == 2 }
        check("review panel: Return keeps the block: the text stays, one undo step, two blocks left, the next one selected",
              document.content.string == second && document.undoManager?.undoActionName == "Keep" && panel.shown.count == 2
                && panel.selected == 1 && panel.shown[1].new.first?.text == "The very end." && controller.reviewPanel === panel,
              "\(panel.shown.count) \(panel.selected) \(document.undoManager?.undoActionName ?? "")")
        check("review panel: Keep leaves the tab not edited", !document.isDocumentEdited)

        // Delete: put back, and ⌘Z.
        await press(.delete)
        let putBack = second.replacingOccurrences(of: "The very end.", with: "The end.")
        await until(1) { marks.blocks.count == 1 }
        check("review panel: Delete puts the block back, one undo step, one block left, the panel open",
              document.content.string == putBack && document.undoManager?.undoActionName == "Put Back" && panel.shown.count == 1
                && controller.reviewPanel === panel, "\(document.content.string.debugDescription) \(panel.shown.count)")
        await press("z", [.command])
        await until(2) { marks.isCurrent && marks.blocks.count == 2 }
        check("review panel: ⌘Z brings the agent's line back, the panel still open with it",
              document.content.string == second && panel.shown.count == 2 && controller.reviewPanel === panel,
              "\(document.content.string.debugDescription) \(panel.shown.count)")

        // A change the panel has not shown yet: an action then only shows it.
        let monday = (second as NSString).range(of: "Monday")
        editor(document).apply([(monday, "Friday")], undoName: "Merge")
        panel.act(keep: true)
        check("review panel: a change it has not shown yet: Return keeps nothing and shows it",
              document.undoManager?.undoActionName == "Merge" && marks.blocks.count == 2
                && panel.shown.first?.new.first?.text == "We ship to twenty people on Friday.",
              "\(document.undoManager?.undoActionName ?? "") \(marks.blocks.count) \(panel.shown.first?.new.first?.text ?? "none")")
        // The same from the text with ⌥⌘Y: Keep All keeps nothing and shows it.
        await drain()
        let friday = (document.content.string as NSString).range(of: "Friday")
        window.makeFirstResponder(view)
        editor(document).apply([(friday, "Sunday")], undoName: "Merge")
        document.markAsSeen(nil)
        check("review panel: ⌥⌘Y from the text with a change the panel has not shown: nothing kept, it shows it",
              editor(document).baseline != nil && marks.blocks.count == 2 && controller.reviewPanel === panel
                && panel.shown.first?.new.first?.text == "We ship to twenty people on Sunday.",
              "\(marks.blocks.count) \(panel.shown.first?.new.first?.text ?? "none")")
        // Both writes undone, one step each.
        document.undoManager?.undo()
        document.undoManager?.undo()
        await drain()
        await until(2) { marks.isCurrent && document.content.string == second && panel.shown.first?.new.first?.text == "We ship to twenty people on Monday." }
        check("review panel: undone, those changes go, the panel shows them gone", document.content.string == second && panel.shown.count == 2,
              "\(document.content.string.debugDescription) \(panel.shown.count)")

        // Esc.
        panel.takeKeys()
        await press(.escape)
        await pause(0.35)
        check("review panel: Esc closes it, the text takes the whole window and the keys again",
              controller.reviewPanel == nil && content.panel == nil && content.editor.frame.width == content.bounds.width
                && window.firstResponder === view && !controller.titleView.pressed, "\(content.editor.frame)")

        // Edit > Review Edits, ⌥⌘R, opens it and closes it again.
        let item = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Edit" }?.items.first { $0.title == "Review Edits" }
        check("review panel: Edit > Review Edits is there, on ⌥⌘R", item?.keyEquivalent == "r" && item?.keyEquivalentModifierMask == [.command, .option])
        await press(keyCode: 15, [.maskCommand, .maskAlternate])
        await pause(0.4)
        check("review panel: ⌥⌘R opens it", controller.reviewPanel != nil && window.firstResponder === controller.reviewPanel)
        await press("k", [.command])
        await until(2) { Commands.shown?.isShown == true }
        check("review panel: ⌘K while the panel has the keys opens the palette", Commands.shown?.isShown == true && controller.reviewPanel != nil)
        await press(.escape)
        await until(2) { Commands.shown?.isShown != true }
        await press(keyCode: 15, [.maskCommand, .maskAlternate])
        await pause(0.35)
        check("review panel: ⌥⌘R again closes it", controller.reviewPanel == nil && content.panel == nil)

        // The ⌘K palette.
        await press("k", [.command])
        await until(2) { Commands.shown?.isShown == true }
        check("review panel: the ⌘K palette has Review Edits, in the Agent section",
              Commands.shown?.titles.contains("Review Edits") == true, "\(Commands.shown?.titles.prefix(4) ?? [])")
        await type("review")
        check("review panel: typed, Review Edits is chosen", Commands.shown?.selectedTitle == "Review Edits", Commands.shown?.selectedTitle ?? "none")
        await press(.returnKey)
        await until(2) { controller.reviewPanel != nil }
        await pause(0.4)
        check("review panel: Return in the palette opens it", controller.reviewPanel != nil && content.panel != nil)

        // ⌥⌘Y keeps all, and the panel closes by itself.
        await press(keyCode: 16, [.maskCommand, .maskAlternate])
        await until(1) { controller.reviewPanel == nil }
        await pause(0.4)
        check("review panel: ⌥⌘Y keeps all, the page answers, the panel closes by itself and the counts go",
              editor(document).changeCount == 0 && controller.reviewPanel == nil && content.panel == nil && controller.titleView.text == ""
                && document.content.string == second && TextMotion.played > 0,
              "\(editor(document).changeCount) \(controller.titleView.text) \(TextMotion.played)")

        // A blank line added: a block of one empty line, drawn.
        let third = second.replacingOccurrences(of: "Ask the whole team.\n", with: "Ask the whole team.\n\n")
        rewrite(url, third, byRename: true)
        await until(4) { document.content.string == third && marks.isCurrent && marks.blocks.count == 1 }
        await press(keyCode: 15, [.maskCommand, .maskAlternate])
        await pause(0.4)
        controller.reviewPanel?.list.blockViews.forEach { $0.display() }
        check("review panel: a blank line added shows as a block of one empty line, drawn",
              controller.reviewPanel?.shown.first?.new.map(\.text) == [""] && controller.reviewPanel?.list.blockViews.count == 1,
              String(describing: controller.reviewPanel?.shown.first))
        await press(.escape)
        await pause(0.35)
        await closeAll()
    }
}
