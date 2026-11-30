import AppKit
import PlainKit

/// The review bar starts closed and opens under the change in focus. Through real keys and clicks:
/// an agent's write gives two changes, with none in focus. ⌥⌘G opens the bar under the first,
/// at the column's left; the pointer over it
/// is an arrow. Typing closes the bar, so ⌫ and ↩ edit the text. Right after ⌥⌘G, ⌫ puts the
/// change back (⌘Z undoes it) and ↩ keeps one. Esc closes the bar. ⌥⌘Y clears every mark.
/// Clicking a change's bar in the margin opens it; clicking in the text closes it.
extension SelfTest {
    private func card(_ document: Document) -> ChangeCard? {
        editor(document).changeMarks.card.flatMap { $0.isHidden ? nil : $0 }
    }

    /// The pointer moved to a point of the bar, as a real move over it reaches the text view.
    private func pointer(over point: NSPoint, of card: ChangeCard, _ document: Document) -> NSCursor? {
        guard let window = window(document),
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: card.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return nil }
        textView(document).mouseMoved(with: event)
        return NSCursor.current
    }

    /// The middle of a character of the text, in the window.
    private func point(at character: Int, _ document: Document) -> NSPoint {
        let view = textView(document)
        guard let layout = view.layoutManager, let container = view.textContainer else { return .zero }
        let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: character, length: 1),
                                                                        actualCharacterRange: nil), in: container)
        return view.convert(NSPoint(x: rect.midX + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y), to: nil)
    }

    func testReview() async {
        let first = "# Plan\n\nWe ship to ten people on Monday.\n\nAsk the team.\n\nThe end.\n"
        let url = write("review/plan.md", first)
        guard let document = await open(url), let controller = document.editorController else { return check("review: opens", false) }
        guard await keysArrive(in: document, "review") else { return }
        let view = textView(document)
        let marks = editor(document).changeMarks
        let second = "# Plan\n\nWe ship to twenty people on Monday.\n\nAsk the whole team.\n\nThe end.\n"
        rewrite(url, second, byRename: true)
        await until(4) { document.content.string == second && marks.isCurrent && marks.hunks.count == 2 }
        check("review: an agent's write, two changes marked, none in focus, no bar",
              marks.hunks.count == 2 && marks.focusIndex == nil && card(document) == nil && !marks.cardActive,
              "\(marks.hunks.count) \(String(describing: marks.focusIndex)) \(card(document)?.position ?? "no card")")
        check("review: the title says +2 \u{2212}2, and the window's own title is hidden",
              controller.titleView.text == "+2 \u{2212}2" && window(document)?.titleVisibility == .hidden, controller.titleView.text)

        // ⌥⇧⌘G from the top opens the bar on the last change; ⌥⌘G on the first.
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await press(keyCode: 5, [.maskCommand, .maskAlternate, .maskShift])
        check("review: ⌥⇧⌘G from the top opens the bar on the last change", marks.focusIndex == 1 && card(document)?.position == "2 of 2",
              "\(String(describing: marks.focusIndex))")
        await press(.escape)
        check("review: Esc closes the bar, no change in focus", !marks.cardActive && marks.focusIndex == nil && card(document) == nil)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        let twenty = (second as NSString).range(of: "twenty").location
        check("review: ⌥⌘G opens the bar on the first change, with its keys",
              view.selectedRange().location == twenty && marks.cardActive && marks.focusIndex == 0 && card(document)?.active == true
                && card(document)?.position == "1 of 2" && card(document)?.title == "Changed on disk" && card(document)?.putBack == "Put back",
              "\(view.selectedRange()) \(card(document)?.position ?? "no card")")
        // Under the change's line, at the column's left, on screen.
        if let bar = card(document), let layout = view.layoutManager, let container = view.textContainer {
            let line = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: twenty), effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let left = view.textContainerOrigin.x + ConflictBoxes.columnLeft(container)
            check("review: the bar right under the change's line, at the column's left, on screen",
                  bar.frame.minY >= line.maxY && bar.frame.minY - line.maxY < 20 && abs(bar.frame.minX - left) <= 1
                    && view.visibleRect.contains(bar.frame), "bar \(bar.frame) line \(line) left \(left) visible \(view.visibleRect)")
            let arrow = pointer(over: NSPoint(x: 8, y: bar.bounds.midY), of: bar, document)
            let hand = pointer(over: NSPoint(x: bar.keepRow.midX, y: bar.keepRow.midY), of: bar, document)
            check("review: the pointer over the bar is an arrow, a pointing hand over Keep, never the I-beam",
                  arrow == .arrow && hand == .pointingHand, "\(String(describing: arrow)) \(String(describing: hand))")
            _ = pointer(over: NSPoint(x: 8, y: -40), of: bar, document)
        } else {
            check("review: the bar shows after ⌥⌘G", false)
        }
        await type("Q")
        check("review: typing closes the bar and types", !marks.cardActive && card(document) == nil
              && document.content.string == (second as NSString).replacingCharacters(in: NSRange(location: twenty, length: 0), with: "Q"),
              document.content.string.debugDescription)
        await press(.delete)
        check("review: typed, the keys are the text's: ⌫ deletes the letter, puts nothing back",
              document.content.string == second && !marks.cardActive, document.content.string.debugDescription)
        await press(.returnKey)
        check("review: ↩ while typing is a new line, not Keep", document.content.string == (second as NSString).replacingCharacters(
            in: NSRange(location: twenty, length: 0), with: "\n"), document.content.string.debugDescription)
        await press("z", [.command])
        await until(1) { document.content.string == second }
        await until(2) { marks.isCurrent && marks.hunks.count == 2 }

        // Put back, and its undo.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        await press(.delete)
        let putBack = second.replacingOccurrences(of: "twenty", with: "ten")
        await until(1) { marks.hunks.count == 1 }
        check("review: ⌫ on the card puts the old word back, one undo step, the focus moves on",
              document.content.string == putBack && document.undoManager?.undoActionName == "Put Back"
                && marks.hunks.count == 1 && card(document)?.position == "1 of 1",
              "\(document.content.string.debugDescription) \(document.undoManager?.undoActionName ?? "")")
        await press("z", [.command])
        await until(2) { marks.isCurrent && marks.hunks.count == 2 }
        check("review: ⌘Z after Put back brings the agent's word and its change back",
              document.content.string == second && marks.hunks.count == 2, document.content.string.debugDescription)

        // Esc gives the keys back.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        await press(.escape)
        let caret = view.selectedRange().location
        await press(.returnKey)
        check("review: after Esc, ↩ is the text's", !marks.cardActive && document.content.string == (second as NSString)
            .replacingCharacters(in: NSRange(location: caret, length: 0), with: "\n"), document.content.string.debugDescription)
        await press("z", [.command])
        await until(2) { document.content.string == second && marks.isCurrent }

        // Select All takes the keys from the card: ⌫ then deletes the selection.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        await press("a", [.command])
        await press(.delete)
        check("review: after ⌘A, ⌫ deletes the selected text, puts nothing back", document.content.string.isEmpty && !marks.cardActive,
              document.content.string.debugDescription)
        await press("z", [.command])
        await until(2) { document.content.string == second && marks.isCurrent && marks.hunks.count == 2 }

        // Keep: only that change is seen, the text stays.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        let kept = marks.focusIndex.map { marks.hunks[$0] }
        await press(.returnKey)
        await until(1) { marks.hunks.count == 1 }
        SeenStore.flush()
        let seen = document.seenPath.flatMap { SeenStore.read($0)?.seen }
        check("review: ↩ on the card keeps that one change: the text stays, one change left, remembered as seen",
              document.content.string == second && marks.hunks.count == 1 && kept.map { !marks.hunks.contains($0) } == true
                && seen.map { seen in kept.map { (second as NSString).substring(with: $0.range) }.map { seen.contains($0) } == true } == true,
              "\(marks.hunks.count) \(seen?.debugDescription ?? "nothing seen")")

        check("review: Keep leaves the tab not edited", !document.isDocumentEdited)
        await press("z", [.command])
        await until(1) { marks.hunks.count == 2 }
        check("review: ⌘Z after Keep brings the change back, the tab still not edited",
              marks.hunks.count == 2 && document.content.string == second && !document.isDocumentEdited, "\(marks.hunks.count)")
        await press("z", [.command, .shift])
        await until(1) { marks.hunks.count == 1 }

        // A paste takes the keys from the card: ⌫ after it deletes, puts nothing back.
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("P", forType: .string)
        await press("v", [.command])
        let pasted = document.content.string
        await press(.delete)
        check("review: after ⌘V, ⌫ deletes the pasted letter, not the change", !marks.cardActive && pasted.count == second.count + 1
              && document.content.string == second, document.content.string.debugDescription)

        // Keep all. With one tab, the name stays where it was as the counts go.
        let titleView = controller.titleView
        let nameBefore = titleView.convert(titleView.nameRect, to: nil)
        let countsBefore = titleView.countsRect.map { titleView.convert($0, to: nil) }
        await press(keyCode: 16, [.maskCommand, .maskAlternate])
        check("review: ⌥⌘Y clears every mark, the bar and the counts go",
              editor(document).changeCount == 0 && editor(document).baseline == nil && card(document) == nil && controller.titleView.text == "",
              controller.titleView.text)
        await drain()
        let nameAfter = titleView.convert(titleView.nameRect, to: nil)
        let buttons = window(document)?.standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil) }
        check("review: one line, the counts after the name on the line of the window's buttons; gone, the name has not moved",
              !controller.tabStrip.showsTabs && nameAfter == nameBefore
                && countsBefore.map { abs($0.midY - nameBefore.midY) < 1.5 && $0.minX >= nameBefore.maxX } == true
                && buttons.map { abs($0.midY - nameBefore.midY) < 2 } == true,
              "name \(nameBefore) then \(nameAfter), counts \(String(describing: countsBefore)), buttons \(String(describing: buttons))")

        // Another write, with a note.
        let third = second.replacingOccurrences(of: "Monday", with: "Friday").replacingOccurrences(of: "The end.", with: "The very end.<!-- note: check -->")
        rewrite(url, third, byRename: true)
        await until(4) { document.content.string == third && marks.isCurrent && marks.hunks.count == 2 }
        // A long name in a narrow title bar is cut in the middle: the counts stay in view.
        titleView.name = "spec-skill-video-release-implementation-review-with-a-long-name.md"
        titleView.maxWidth = 240
        check("review: a long name in a narrow title bar is cut, its counts stay in view",
              titleView.frame.width <= 240 && titleView.countsRect.map { $0.maxX <= 240 && $0.minX >= titleView.nameRect.maxX } == true,
              "title \(titleView.frame.width), counts \(String(describing: titleView.countsRect))")
        controller.synchronizeWindowTitleWithDocumentName()
        controller.layoutStrip()
        guard let window = window(document), let counts = controller.titleView.countsRect else {
            return check("review: the counts show in the title", false, controller.titleView.text)
        }
        // A click on a change's bar in the margin opens the bar on it; a click in the text closes it,
        // and lands where it was aimed.
        if let block = marks.blocks.first, let bar = marks.bar(of: block) {
            await click(at: view.convert(NSPoint(x: bar.midX, y: bar.midY), to: nil), in: window)
            check("review: a click on the first change's bar opens the bar on it", marks.cardActive && marks.focusIndex == 0 && card(document) != nil)
        }
        let ask = (third as NSString).range(of: "Ask").location + 1
        await click(at: point(at: ask, document), in: window)
        check("review: a click in the text closes the bar, the caret where clicked", !marks.cardActive && card(document) == nil
              && marks.focusIndex == nil && view.selectedRange().location <= ask + 1 && view.selectedRange().location >= ask - 1,
              "\(view.selectedRange()) \(marks.cardActive)")
        // A click on a change's bar in the margin opens the bar on it.
        if let block = marks.blocks.last, let bar = marks.bar(of: block) {
            await click(at: view.convert(NSPoint(x: bar.midX, y: bar.midY), to: nil), in: window)
            check("review: a click on a change's bar in the margin opens the bar on it",
                  marks.cardActive && marks.focusIndex == marks.hunks.count - 1 && card(document) != nil, "\(String(describing: marks.focusIndex))")
            // A click on a note's bubble closes the bar too: never a bar left showing without its keys.
            if let note = view.noteMarks.visibleMarks().first?.mark {
                await click(at: view.convert(NSPoint(x: note.midX, y: note.midY), to: nil), in: window)
                check("review: a click on a note's bubble closes the bar", !marks.cardActive && card(document) == nil)
                await press(.escape)
            } else {
                check("review: the note's bubble shows", false)
            }
        } else {
            check("review: a change's bar shows in the margin", false)
        }
        _ = counts
        await closeAll()
    }
}

/// The pointer updates even when it stays still and a review action moves or closes the bar. It
/// rests on the bar's Keep while a click on it keeps the change: the bar goes on to the next one,
/// lower down, and the pointer, now over the text, is the I-beam at once, without a move. Keep with
/// ↩ while the pointer rests on the bar's Keep closes it: the I-beam again. Moves are AppKit's own:
/// the pointer is put in place, and the move is posted to Plain, as the test Mac drops made-up
/// hardware events.
extension SelfTest {
    private func rest(at point: NSPoint, of view: NSView) async {
        guard let window = view.window, let screen = NSScreen.screens.first else { return }
        let inWindow = view.convert(point, to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: screen.frame.height - onScreen.y))
        postMouse(.mouseMoved, at: inWindow, in: window)
        await drain()
        await pause(0.2)
    }

    func testReviewPointer() async {
        let first = "# Plan\n\nWe ship to ten people on Monday.\n\nAsk the team.\n\nThe end.\n"
        let url = write("review-pointer/plan.md", first)
        guard let document = await open(url), let window = window(document) else { return check("review pointer: opens", false) }
        guard await keysArrive(in: document, "review pointer") else { return }
        let view = textView(document)
        let marks = editor(document).changeMarks
        let second = "# Plan\n\nWe ship to twenty people on Monday.\n\nAsk the whole team.\n\nThe end.\n"
        rewrite(url, second, byRename: true)
        await until(4) { document.content.string == second && marks.isCurrent && marks.hunks.count == 2 }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        guard let bar = marks.card, !bar.isHidden else { return check("review pointer: ⌥⌘G opens the bar", false) }
        let keep = NSPoint(x: bar.keepRow.midX, y: bar.keepRow.midY)
        // From the text above the bar, as a real move comes to it.
        await rest(at: NSPoint(x: keep.x, y: -20), of: bar)
        await rest(at: keep, of: bar)
        check("review pointer: a pointing hand over Keep", NSCursor.current == .pointingHand, "\(NSCursor.current)")
        let before = bar.frame, inWindow = bar.convert(keep, to: nil)
        await click(at: inWindow, in: window)
        await until(1) { NSCursor.current == .iBeam }
        check("review pointer: Keep clicked, the bar on the next change, the pointer over the text is the I-beam",
              marks.hunks.count == 1 && !bar.isHidden && bar.frame.minY > before.minY && !bar.frame.contains(view.convert(inWindow, from: nil))
                && NSCursor.current == .iBeam, "\(marks.hunks.count) \(bar.frame) \(NSCursor.current)")
        await rest(at: NSPoint(x: bar.keepRow.midX, y: bar.keepRow.midY), of: bar)
        check("review pointer: the hand again over Keep where the bar is now", NSCursor.current == .pointingHand, "\(NSCursor.current)")
        await press(.returnKey)
        await until(1) { NSCursor.current == .iBeam }
        check("review pointer: ↩ keeps the last change and closes the bar, the pointer is the I-beam",
              marks.hunks.isEmpty && marks.card?.isHidden != false && NSCursor.current == .iBeam, "\(marks.hunks.count) \(NSCursor.current)")
    }
}
