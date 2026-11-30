import AppKit
import PlainKit

/// Real keys and clicks in a conflict. The user edits two lines without saving. The agent
/// changes the same words and a third line. The third line merges. The user's two lines stay
/// tinted, with the agent's version below each in a box. Clicking "2 conflicts" in the title
/// goes from one to the next. Take the agent's lines, undo, then keep the user's lines using the
/// box. ⌘S with a conflict open asks once, with Cancel the default. With the conflicts decided,
/// ⌘S saves without asking. With one open again, "Keep Mine and Save" writes the user's lines.
///
/// The box shows a word diff. ↩ and ⌥↩ act on it only while it is active, after
/// going to it or a click on it. Typing, a click in the text or Esc give the keys back, and Return
/// then types a newline.
extension SelfTest {
    func testConflicts() async {
        let first = "# Plan\n\nShip on Monday.\n\nAsk the team.\n\nWrite the notes.\n"
        let url = write("conflicts/plan.md", first)
        guard let document = await open(url), let window = window(document), let controller = document.editorController else {
            return check("conflicts: opens", false)
        }
        guard await keysArrive(in: document, "conflicts") else { return }
        let view = textView(document)
        let nsFirst = first as NSString
        view.setSelectedRange(NSRange(location: nsFirst.range(of: "Monday").location, length: 0))
        await type("next ")
        view.setSelectedRange(NSRange(location: (document.content.string as NSString).range(of: "Write").location, length: 0))
        await type("Then ")
        let mine = document.content.snapshot()
        // The agent changes the same words as the user and a line the user left alone.
        let theirs = first.replacingOccurrences(of: "Monday", with: "Tuesday").replacingOccurrences(of: "Write", with: "Draft")
            .replacingOccurrences(of: "Ask the team.", with: "Ask the whole team.")
        rewrite(url, theirs, byRename: true)
        await until(4) { document.conflicts.count == 2 && self.editor(document).changeMarks.isCurrent }
        let merged = mine.replacingOccurrences(of: "Ask the team.", with: "Ask the whole team.")
        check("conflicts: the line he did not touch is merged, his two lines stay",
              document.content.string == merged && document.isDocumentEdited && text(url) == theirs, document.content.string.debugDescription)
        check("conflicts: the bar says 1 change, 2 conflicts", controller.titleView.summary == "1 change, 2 conflicts", controller.titleView.summary)
        func boxes() -> [(conflict: Conflict, box: NSRect)] { editor(document).conflictBoxes.boxes(in: view.visibleRect) }
        func line(_ word: String) -> NSRect {
            let range = (document.content.string as NSString).range(of: word)
            let glyph = editor(document).layoutManager.glyphIndexForCharacter(at: range.location)
            return editor(document).layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        }
        let shown = boxes()
        check("conflicts: a box under each of his lines, before the next line",
              shown.count == 2 && shown[0].box.minY >= line("next Monday").maxY && shown[0].box.maxY <= line("whole").minY
                && shown[1].box.minY >= line("Then Write").maxY, "\(shown.map(\.box))")
        check("conflicts: the boxes show the agent's lines", shown.map(\.conflict.theirs) == ["Ship on Tuesday.\n", "Draft the notes.\n"])

        // The conflicts in the title go to the next one; Edit > Previous Conflict back.
        let starts = document.conflicts.map(\.range.location)
        func clickConflicts() async {
            guard let rect = controller.titleView.conflictsRect else { return check("conflicts: the title shows them", false) }
            await click(at: controller.titleView.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), in: window)
        }
        await clickConflicts()
        let afterNext = view.selectedRange().location
        await clickConflicts()
        let afterSecond = view.selectedRange().location
        func previousConflict() async {
            if let edit = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Edit" })?.submenu,
               let index = edit.items.firstIndex(where: { $0.title == "Previous Conflict" }) {
                edit.update()
                edit.performActionForItem(at: index)
            }
            await drain()
        }
        await previousConflict()
        check("conflicts: a click on the conflicts in the title goes to the next one, round from the last; Edit > Previous Conflict to the one before",
              afterNext == starts[0] && afterSecond == starts[1] && view.selectedRange().location == starts[0],
              "\(afterNext) \(afterSecond) \(view.selectedRange().location) of \(starts)")

        // The box takes the keys until the user types, clicks in the text or presses Esc.
        let shownBoxes = editor(document).conflictBoxes
        let firstID = document.conflicts[0].id
        check("conflicts: going to a conflict makes its box take the keys", shownBoxes.active == firstID, "\(String(describing: shownBoxes.active))")
        await press("q")
        check("conflicts: a letter typed then goes to the text, and the box gives the keys back",
              shownBoxes.active == nil && document.content.string.contains("qShip on next Monday") && document.conflicts.count == 2,
              document.content.string.debugDescription)
        await press(.returnKey)
        check("conflicts: then Return types a newline, nothing is decided",
              document.content.string.contains("q\nShip on next Monday") && document.conflicts.count == 2, document.content.string.debugDescription)
        await press(.delete)
        await press(.delete)
        check("conflicts: deleted again, the text is as merged", document.content.string == merged, document.content.string.debugDescription)
        await clickConflicts()
        await previousConflict()
        check("conflicts: gone to again, the box takes the keys", shownBoxes.active == firstID)
        await press(.escape)
        await press(.returnKey)
        check("conflicts: after Esc, Return types a newline", shownBoxes.active == nil && document.content.string.contains("\nShip on next Monday")
              && document.content.string != merged && document.conflicts.count == 2, document.content.string.debugDescription)
        await press(.delete)
        // A click in the text gives the keys back too.
        func clickTitle(_ index: Int) async {
            guard let box = shownBoxes.boxes(in: view.visibleRect).dropFirst(index).first?.box else {
                return check("conflicts: box \(index) is on screen", false)
            }
            await click(at: view.convert(NSPoint(x: box.minX + 60, y: box.minY + 14), to: nil), in: window)
        }
        await clickTitle(0)
        check("conflicts: a click on a box makes it take the keys, and decides nothing",
              shownBoxes.active == firstID && document.content.string == merged && document.conflicts.count == 2)
        // One control has the keys at a time: the card of a change, or a box; ⌘A takes them from both.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        let cardTook = editor(document).changeMarks.cardActive && shownBoxes.active == nil
        await clickTitle(0)
        check("conflicts: ⌥⌘G gives the keys to the card of a change, not the box; a click on the box takes them back from the card",
              cardTook && shownBoxes.active == firstID && !editor(document).changeMarks.cardActive,
              "\(cardTook) \(String(describing: shownBoxes.active))")
        await press("a", [.command])
        check("conflicts: ⌘A takes the keys from the box", shownBoxes.active == nil)
        await clickTitle(0)
        let whole = line("whole")
        await click(at: view.convert(NSPoint(x: whole.maxX - 2, y: whole.midY), to: nil), in: window)
        check("conflicts: a click in the text gives the keys back", shownBoxes.active == nil)
        view.setSelectedRange(NSRange(location: NSMaxRange((document.content.string as NSString).range(of: "whole team.")), length: 0))
        await press(.returnKey)
        check("conflicts: then Return types a newline", document.content.string.contains("whole team.\n\n") && document.conflicts.count == 2,
              document.content.string.debugDescription)
        await press(.delete)
        check("conflicts: deleted again, the text is as merged", document.content.string == merged, document.content.string.debugDescription)
        // A change of the text through a menu (⌘Z here, ⌘V the same) gives the keys back too.
        view.breakUndoCoalescing()
        await press("w")
        await clickConflicts()
        await previousConflict()
        let goneTo = shownBoxes.active == firstID
        await press("z", [.command])
        check("conflicts: ⌘Z while the box has the keys changes the text and gives them back",
              goneTo && shownBoxes.active == nil && document.content.string == merged, document.content.string.debugDescription)
        let lineEnds = merged.filter(\.isNewline).count
        await press(.returnKey)
        check("conflicts: then Return types a newline", document.content.string.filter(\.isNewline).count == lineEnds + 1
              && document.conflicts.count == 2, document.content.string.debugDescription)
        await press(.delete)
        check("conflicts: deleted again, the text is as merged", document.content.string == merged, document.content.string.debugDescription)

        // In the box clicked, ⌥↩ takes the agent's lines and ↩ keeps the user's.
        let tookFirst = merged.replacingOccurrences(of: "Ship on next Monday.", with: "Ship on Tuesday.")
        await clickTitle(0)
        await press(.returnKey, [.option])
        await until(2) { self.editor(document).changeMarks.isCurrent }
        check("conflicts: ⌥↩ on the box takes the agent's line, one box left", document.content.string == tookFirst
              && document.conflicts.count == 1 && shownBoxes.active == nil, document.content.string.debugDescription)
        await press("z", [.command])
        await until(2) { self.editor(document).changeMarks.isCurrent }
        check("conflicts: ⌘Z after ⌥↩ puts his line and its box back", document.content.string == merged && document.conflicts.count == 2)
        await clickTitle(0)
        await press(.returnKey)
        check("conflicts: ↩ on the box keeps his line, its box goes", document.content.string == merged && document.conflicts.count == 1
              && document.conflicts[0].id != firstID, "\(document.conflicts)")
        await press("z", [.command])
        check("conflicts: ⌘Z after ↩ brings the box back", document.content.string == merged && document.conflicts.count == 2)

        func clickBox(_ index: Int, takeTheirs: Bool) async {
            guard let box = boxes().dropFirst(index).first?.box,
                  let button = editor(document).conflictBoxes.buttons(of: box).first(where: { $0.takeTheirs == takeTheirs })?.rect else {
                return check("conflicts: box \(index) is on screen", false)
            }
            await click(at: view.convert(NSPoint(x: button.midX, y: button.midY), to: nil), in: window)
        }

        // Take theirs on the first, ⌘Z, then Keep mine.
        await clickBox(0, takeTheirs: true)
        await until(2) { self.editor(document).changeMarks.isCurrent }
        let took = merged.replacingOccurrences(of: "Ship on next Monday.", with: "Ship on Tuesday.")
        check("conflicts: a click on Take theirs puts the agent's line in his, marked as the agent's, one box left",
              document.content.string == took && document.conflicts.count == 1 && controller.titleView.summary == "2 changes, 1 conflict",
              "\(document.content.string.debugDescription) \(controller.titleView.summary)")
        await press("z", [.command])
        await until(2) { self.editor(document).changeMarks.isCurrent }
        check("conflicts: ⌘Z puts his line and its box back", document.content.string == merged && document.conflicts.count == 2
              && controller.titleView.summary == "1 change, 2 conflicts", "\(document.content.string.debugDescription) \(controller.titleView.summary)")
        await clickBox(0, takeTheirs: false)
        check("conflicts: a click on Keep mine leaves his line, its box goes", document.content.string == merged
              && document.conflicts.count == 1 && boxes().count == 1 && controller.titleView.summary == "1 change, 1 conflict", controller.titleView.summary)

        // ⌘S with one open: one question, Cancel by default.
        await press("s", [.command])
        let question = await sheet(on: document)
        check("conflicts: ⌘S with one open asks one question", question.map { labels(in: $0).contains("still open") } == true
              && question.map { Set(buttons(in: $0).map(\.title).filter { !$0.isEmpty }) } == ["Cancel", "Keep Mine and Save"],
              question.map { "\(labels(in: $0)) \(buttons(in: $0).map(\.title))" } ?? "no sheet")
        if let question {
            check("conflicts: Cancel is the default answer", buttons(in: question).first { $0.keyEquivalent == "\r" }?.title == "Cancel")
            await press(.returnKey)
        }
        _ = await sheetGone(on: document)
        check("conflicts: Cancel writes nothing, the conflict stays open", text(url) == theirs && document.conflicts.count == 1
              && document.isDocumentEdited)

        // Decided: ⌘S asks nothing.
        await clickBox(0, takeTheirs: true)
        let decided = merged.replacingOccurrences(of: "Then Write the notes.", with: "Draft the notes.")
        check("conflicts: Take theirs on the last, the bar shows no conflict", document.content.string == decided
              && document.conflicts.isEmpty && !controller.titleView.summary.contains("conflict"), controller.titleView.summary)
        await press("s", [.command])
        let none = await sheet(on: document, timeout: 1)
        if none != nil { await press(.escape); _ = await sheetGone(on: document) }
        await until(2) { !document.isDocumentEdited }
        check("conflicts: decided, ⌘S writes without asking, exactly the tab's text",
              none == nil && !document.isDocumentEdited && bytes(url) == Array(document.content.string.utf8), text(url) ?? "nothing")

        // Open another conflict and keep the user's lines through the save dialog.
        view.setSelectedRange(NSRange(location: (document.content.string as NSString).range(of: "Tuesday").location, length: 0))
        await type("late ")
        let mineAgain = document.content.snapshot()
        let theirsAgain = decided.replacingOccurrences(of: "Tuesday", with: "Wednesday")
        rewrite(url, theirsAgain, byRename: false)
        await until(4) { document.conflicts.count == 1 }
        await press("s", [.command])
        if let again = await sheet(on: document) { _ = await clickButton("Keep Mine and Save", in: again) }
        _ = await sheetGone(on: document)
        await until(2) { !document.isDocumentEdited }
        check("conflicts: Keep Mine and Save writes his lines, and the conflict goes",
              text(url) == mineAgain && document.content.string == mineAgain && !document.isDocumentEdited && document.conflicts.isEmpty
                && boxes().isEmpty, "\(text(url).debugDescription) \(document.conflicts)")
        await closeAll()
    }
}
