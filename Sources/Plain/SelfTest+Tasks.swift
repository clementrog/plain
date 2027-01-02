import AppKit
import PlainKit

/// A click on a task's box, through real mouse events, ticks that task and nothing else: the caret, the
/// selection, what is revealed and the scroll stay.
extension SelfTest {
    func testTaskClicks() async {
        let list = "- [ ] open task\n  - [ ] nested task\n  - [X] nested done\n- [x] done task\n"
        let text = "# Title\n\nIntro **bold** line.\n\n" + list + "\n1. [ ] numbered task\n\n> - [ ] quoted task\n\n"
            + (1...90).map { "Line \($0) of the text.\n\n" }.joined() + "- [ ] far task\n- [ ] last task\n\nEnd.\n"
        let url = write("tasks/tasks.md", text)
        guard let document = await open(url), let window = window(document) else { return check("tasks: opens", false) }
        let view = textView(document), clip = editor(document).contentView
        func now() -> String { document.content.snapshot() }
        func with(_ old: String, _ new: String) -> String { text.replacingOccurrences(of: old, with: new) }
        /// In the box of a task, in the window: the left of its `]` is right of the middle of the box.
        func box(_ task: String) -> NSPoint { point(of: index(of: "] " + task, in: document), in: document, across: 0.1) }
        /// What a click on a box must leave as it was.
        func state() -> String {
            "selection \(view.selectedRanges.map(\.rangeValue)), revealed \(String(describing: view.revealedLine)), scroll \(clip.bounds.origin), "
                + "lines \(drawn(document).map { $0.visible.replacingOccurrences(of: "☑", with: "☐") }) \(point(of: index(of: "End.", in: document), in: document))"
        }

        // A file just opened: nothing is revealed until a click in the text, and a click on a box is none.
        await click(at: box("open task"), in: window)
        check("tasks: in a file just opened a click ticks, and shows no marker", now() == with("[ ] open", "[x] open") && view.revealedLine == nil,
              "\(now().prefix(60).debugDescription) revealed \(String(describing: view.revealedLine))")
        await press("z", [.command])
        check("tasks: one ⌘Z takes it back", now() == text && !document.isDocumentEdited, now().prefix(60).debugDescription)
        guard await keysArrive(in: document, "tasks") else { return }

        let bold = index(of: "bold", in: document)
        for (name, selection) in [("the caret in bold", NSRange(location: bold + 1, length: 0)), ("a word selected", NSRange(location: bold, length: 4)),
                                  ("the tasks selected", NSRange(location: index(of: "open task", in: document), length: 50))] {
            view.setSelectedRange(selection)
            await pause(EditorTextView.calmDelay + 0.3)
            let before = state()
            for (task, old) in [("open task", " "), ("nested task", " "), ("nested done", "X"), ("done task", "x"), ("numbered task", " "), ("quoted task", " ")] {
                let ticked = with("[\(old)] \(task)", old == " " ? "[x] \(task)" : "[ ] \(task)")
                await click(at: box(task), in: window)
                check("tasks: a click on the box of \"\(task)\" changes it alone, \(name)", now() == ticked && document.isDocumentEdited, now().prefix(200).debugDescription)
                check("tasks: and nothing else moves, \(name)", state() == before, "\(state()) was \(before)")
                await press("z", [.command])
                check("tasks: one ⌘Z gives \"\(task)\" back as it was, \(name)", now() == text && state() == before && !document.isDocumentEdited,
                      "\(now().prefix(200).debugDescription) \(state())")
            }
        }
        await press(keyCode: 6, [.maskCommand, .maskShift])
        check("tasks: ⇧⌘Z ticks it again", now() == with("[ ] quoted", "[x] quoted"), now().prefix(200).debugDescription)
        await press("z", [.command])

        // Two quick clicks tick, then untick. They select nothing.
        view.setSelectedRange(NSRange(location: bold + 1, length: 0))
        await pause(EditorTextView.calmDelay + 0.3)
        let before = state(), open = box("open task")
        var seen: [String] = []
        for count in 1...2 {
            postMouse(.leftMouseDown, at: open, in: window, clicks: count)
            postMouse(.leftMouseUp, at: open, in: window, clicks: count)
            await drain()
            seen.append(now())
        }
        check("tasks: two quick clicks tick, then untick, and select nothing", seen == [with("[ ] open", "[x] open"), text] && state() == before, state())

        // Released away from it, or on another box: nothing. With a key held, the click is the text's.
        for end in [point(of: index(of: "Intro", in: document), in: document), box("nested task")] {
            postMouse(.leftMouseDown, at: open, in: window)
            postMouse(.leftMouseDragged, at: end, in: window)
            postMouse(.leftMouseUp, at: end, in: window)
            await drain()
            check("tasks: pressed on a box and released away from it, nothing happens", now() == text && state() == before, state())
        }
        for held in [NSEvent.ModifierFlags.shift, .option, .command] {
            await click(at: open, in: window, held)
            check("tasks: with a key held, a click ticks nothing", now() == text, now().prefix(60).debugDescription)
        }
        await click(on: index(of: "pen task", in: document), in: document)
        check("tasks: a click on the first letter puts the caret there", now() == text && caret(document) == index(of: "pen task", in: document), "\(caret(document))")

        // A tick is a step of its own between what is typed before and after it.
        view.setSelectedRange(NSRange(location: index(of: "Intro", in: document), length: 0))
        await type("a")
        await click(at: box("done task"), in: window)
        await type("b")
        var steps = [now()]
        for _ in 0..<3 {
            await press("z", [.command])
            steps.append(now())
        }
        let typed = with("Intro", "aIntro"), unticked = typed.replacingOccurrences(of: "[x] done", with: "[ ] done")
        check("tasks: typing, a tick and typing are three steps of ⌘Z", steps == [unticked.replacingOccurrences(of: "aIntro", with: "abIntro"), unticked, typed, text],
              "\(steps.map { $0.prefix(140).debugDescription })")

        // The caret between the brackets: they show as typed, and are text.
        let inside = index(of: "[ ] open", in: document) + 1
        view.setSelectedRange(NSRange(location: inside, length: 0))
        await drain()
        await click(at: box("open task"), in: window)
        check("tasks: a click on a box shown as typed puts the caret there", now() == text && drawn(document)[4].visible == "[ ] open task"
                && abs(caret(document) - inside) <= 1, "\(drawn(document)[4].visible) caret \(caret(document))")

        // ⇧⌘U still ticks the caret's task, and only a task.
        view.setSelectedRange(NSRange(location: index(of: "nested task", in: document), length: 0))
        await press(keyCode: 32, [.maskCommand, .maskShift])
        check("tasks: ⇧⌘U ticks the caret's task, as before", now() == with("[ ] nested task", "[x] nested task"), now().prefix(100).debugDescription)
        await press("z", [.command])

        // The pointer is an arrow on a box, before and after the click, and the I-beam on the text.
        func move(to point: NSPoint) async {
            let onScreen = window.convertPoint(toScreen: point)
            CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - onScreen.y))
            postMouse(.mouseMoved, at: point, in: window)
            await drain()
            await pause(0.2)
        }
        let words = point(of: index(of: "open task", in: document, offset: 3), in: document)
        await move(to: words)
        let over = NSCursor.current
        await move(to: open)
        let onBox = NSCursor.current
        await click(at: open, in: window)
        await pause(0.2)
        let after = NSCursor.current
        await move(to: words)
        check("tasks: the pointer is an arrow on a box, and after a click on it, and the I-beam on the words",
              over == .iBeam && onBox == .arrow && after == .arrow && NSCursor.current == .iBeam, "\(over) \(onBox) \(after) \(NSCursor.current)")
        await press("s", [.command])
        await until(2) { self.text(url) == with("[ ] open", "[x] open") }
        check("tasks: ⌘S writes the tick, and only it", self.text(url) == with("[ ] open", "[x] open"))
        await click(at: open, in: window)

        // Scrolled down, the caret far above.
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.scrollRangeToVisible(NSRange(location: index(of: "End.", in: document), length: 4))
        await pause(EditorTextView.calmDelay + 0.3)
        let down = state()
        await click(at: box("far task"), in: window)
        check("tasks: scrolled down, a click ticks and nothing moves", now() == with("[ ] far", "[x] far") && state() == down && clip.bounds.minY > 500, "\(state()) was \(down)")
        await press("z", [.command])
        check("tasks: and one ⌘Z takes it back there", now() == text && state() == down, "\(state()) was \(down)")
        await click(at: box("far task"), in: window)
        view.scroll(.zero)
        await drain()
        await press("z", [.command])
        check("tasks: ⌘Z brings a tick out of sight into view", now() == text && clip.bounds.minY > 500 && view.selectedRange().location == 2, "\(clip.bounds)")

        // With the review bar of an agent's change open above it, the bar goes and the task stays under the pointer.
        await press("s", [.command])
        let agent = with("Intro", "New intro")
        rewrite(url, agent, byRename: true)
        let marks = editor(document).changeMarks
        await until(4) { document.content.string == agent && marks.isCurrent && marks.hunks.count == 1 }
        view.scroll(.zero)
        await press(keyCode: 5, [.maskCommand, .maskAlternate])
        await until(2) { marks.card?.isHidden == false }
        // At the very top there is nothing to scroll back: the text under the bar moves up, as with a click in it.
        view.scroll(NSPoint(x: 0, y: 60))
        await drain()
        let barOpen = marks.card?.isHidden == false, under = box("done task")
        await click(at: under, in: window)
        await pause(0.3)
        let there = box("done task")
        check("tasks: with a review bar open, a click ticks, the bar goes and the task stays where it is",
              barOpen && marks.card?.isHidden != false && document.content.snapshot() == agent.replacingOccurrences(of: "[x] done", with: "[ ] done")
                && abs(there.y - under.y) < 1, "bar \(barOpen) then \(marks.card?.isHidden == false), \(under) then \(there)")
        await press("z", [.command])

        // A text that cannot be edited.
        view.isEditable = false
        await click(at: box("open task"), in: window)
        check("tasks: where the text cannot be edited, a click changes nothing in it", document.content.snapshot() == agent)
        view.isEditable = true

        // In other fonts: one with letters of many widths, one that is monospaced, and at a large size.
        defer {
            Fonts.choose(.mono)
            Fonts.resize(to: Theme.actualSize)
        }
        for (face, size) in [(.sans, 13), (.family("Georgia"), 24), (.family("Menlo"), 18)] as [(Theme.Face, CGFloat)] {
            Fonts.choose(face)
            Fonts.resize(to: size)
            view.setSelectedRange(NSRange(location: index(of: "bold", in: document) + 1, length: 0))
            for task in ["open task", "nested task", "quoted task", "far task"] {
                view.scrollRangeToVisible(NSRange(location: index(of: task, in: document), length: 4))
                await pause(EditorTextView.calmDelay + 0.3)
                let before = state(), ticked = agent.replacingOccurrences(of: "[ ] \(task)", with: "[x] \(task)")
                await click(at: box(task), in: window)
                check("tasks: in \(face.name) at \(Int(size)) pt a click on the box of \"\(task)\" ticks it and nothing moves",
                      Theme.face == face && Theme.fontSize == size && now() == ticked && ticked != agent && state() == before, "\(state()) was \(before)")
                await press("z", [.command])
                check("tasks: in \(face.name) at \(Int(size)) pt one ⌘Z takes it back", now() == agent && state() == before, "\(state()) was \(before)")
            }
        }
    }
}
