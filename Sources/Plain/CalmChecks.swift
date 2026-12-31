import AppKit
import PlainKit

/// No layout shift when markers show ("Calm"). Where the characters of the
/// text are drawn before and after the caret moves; when inline markers show, and how they open.
/// No window: the waits run the main run loop.
extension StyleChecks {
    static func calmReveal(_ face: String) {
        func editor(_ text: String, width: CGFloat = 860) -> (Document, PlainEditorView)? {
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return nil }
            return (document, PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 600)))
        }
        /// Where each drawn character of the text is: its line's left edge plus its place on it,
        /// and its baseline. Hidden characters are left out.
        func places(_ view: PlainEditorView, skipping: (Int) -> Bool = { _ in false }) -> [Int: NSPoint] {
            let layout = view.layoutManager
            layout.ensureLayout(for: view.container)
            let hidden = Dump.hiddenCharacters(layout)
            let text = view.content.storage.string as NSString
            var found: [Int: NSPoint] = [:]
            for index in 0..<text.length where !hidden.contains(index) && !skipping(index) {
                let unit = text.character(at: index)
                guard unit != 10, unit != 13, unit != 32 else { continue }
                let glyph = layout.glyphIndexForCharacter(at: index)
                let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let point = layout.location(forGlyphAt: glyph)
                found[index] = NSPoint(x: rect.minX + point.x, y: rect.minY + point.y)
            }
            return found
        }
        /// The characters drawn in both, at another place in the second.
        func moved(_ a: [Int: NSPoint], _ b: [Int: NSPoint]) -> [Int] {
            a.keys.filter { key in b[key].map { abs($0.x - a[key]!.x) > 0.01 || abs($0.y - a[key]!.y) > 0.01 } ?? false }.sorted()
        }
        func describe(_ moved: [Int], _ a: [Int: NSPoint], _ b: [Int: NSPoint]) -> String {
            moved.prefix(3).map { String(format: "%d: (%.2f, %.2f) → (%.2f, %.2f)", $0, a[$0]!.x, a[$0]!.y, b[$0]!.x, b[$0]!.y) }
                .joined(separator: ", ")
        }
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        // 1. A heading's markers hang in the margin: the title stays where it is.
        for (name, text, needle) in [("level 2", "Intro\n\n## Title of the part\n\nAfter\n", "## "),
                                     ("level 1", "Intro\n\n# Big title\n\nAfter\n", "# "),
                                     ("level 4", "Intro\n\n#### Small title\n\nAfter\n", "#### "),
                                     ("indented", "Intro\n\n  ## Indented title\n\nAfter\n", "## ")] {
            guard let (_, view) = editor(text) else { continue }
            let source = text as NSString
            let marks = source.range(of: needle)
            view.textView.arm(caret: 0)
            let off = places(view)
            view.textView.arm(caret: NSMaxRange(marks) + 2)
            let on = places(view)
            let line = Dump.lines(of: view)[2]
            let shift = moved(off, on)
            let markX = on[marks.location]?.x ?? .greatestFiniteMagnitude, titleX = on[NSMaxRange(marks)]?.x ?? 0
            record("\(face)calm: the caret on the \(name) heading moves no character of the text, its markers shown left of the title",
                   shift.isEmpty && line.visible.trimmingCharacters(in: .whitespaces).hasPrefix(needle) && markX < titleX && off[NSMaxRange(marks)]?.x == titleX
                    && !off.isEmpty,
                   "visible \(line.visible.debugDescription), moved \(describe(shift, off, on))")
        }
        // A window too narrow for a margin: the heading line shows its markers, with the title after them.
        if let (_, view) = editor("Intro\n\n## Title\n", width: 300) {
            view.textView.arm(caret: 0)
            let off = places(view)
            view.textView.arm(caret: 12)
            let on = places(view)
            let title = ("Intro\n\n## Title\n" as NSString).range(of: "Title").location
            record("\(face)calm: with no margin for them, a heading's markers push the title right, as before",
                   Dump.lines(of: view)[2].visible == "## Title" && (on[title]?.x ?? 0) > (off[title]?.x ?? 0),
                   "title at \(off[title]?.x ?? -1) then \(on[title]?.x ?? -1)")
        }

        // 2. A fence line keeps its height when revealed, so the code and the text below it do not move.
        let fenced = "Intro\n\n```swift\nlet x = 1\n```\n\nAfter **b**\n"
        if let (_, view) = editor(fenced) {
            let source = fenced as NSString
            let opening = source.range(of: "```swift").location, closing = source.range(of: "```\n\nAfter").location
            let onFences: (Int) -> Bool = { index in
                let line = source.lineRange(for: NSRange(location: index, length: 0))
                return line.location == opening || line.location == closing
            }
            view.textView.arm(caret: 0)
            let off = places(view, skipping: onFences)
            let heights = Dump.lines(of: view).map(\.height)
            for (where_, caret) in [("opening", opening + 3), ("closing", closing + 1)] {
                view.textView.arm(caret: caret)
                let on = places(view, skipping: onFences)
                let shift = moved(off, on)
                let lines = Dump.lines(of: view)
                record("\(face)calm: the caret on the \(where_) fence line moves no character of the text, the line as typed",
                       shift.isEmpty && lines.map(\.height) == heights && heights[2] == Theme.lineHeight
                        && lines[where_ == "opening" ? 2 : 4].visible == (where_ == "opening" ? "```swift" : "```"),
                       "moved \(describe(shift, off, on)), heights \(heights) then \(lines.map(\.height))")
            }
            view.textView.arm(caret: 0)
            let layout = view.layoutManager
            let label = layout.fenceLabel(at: opening)
            let button = view.content.codeBlocks.first.flatMap { view.textView.copyButtonRect(for: $0) }
            let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: opening), effectiveRange: nil)
            let origin = view.textView.textContainerOrigin
            record("\(face)calm: a hidden fence line draws its language dimmed, at the right of the band, left of the copy button",
                   label?.text == "swift" && Dump.lines(of: view)[2].visible == "" && button.map { label!.rect.maxX + origin.x <= $0.minX } == true
                    && label.map { $0.rect.minX > fragment.midX && $0.rect.minY >= fragment.minY && $0.rect.maxY <= fragment.maxY + 1 } == true
                    && layout.fenceLabel(at: closing) == nil,
                   "label \(String(describing: label)) button \(String(describing: button)) line \(fragment)")
        }

        // A long fence line in a narrow window stays one line, shown as typed or not.
        let long = "Intro\n\n```jsx title=\"/src/components/HelloCodeTitle.js\" showLineNumbers\nlet x = 1\n```\n\nAfter\n"
        if let (_, view) = editor(long, width: 420) {
            let source = long as NSString
            let opening = source.range(of: "```jsx").location
            let onFence: (Int) -> Bool = { NSLocationInRange($0, source.lineRange(for: NSRange(location: opening, length: 0))) }
            view.textView.arm(caret: 0)
            let off = places(view, skipping: onFence)
            let heights = Dump.lines(of: view).map(\.height)
            view.textView.arm(caret: opening + 3)
            let on = places(view, skipping: onFence)
            let shift = moved(off, on)
            let lines = Dump.lines(of: view)
            record("\(face)calm: a fence line too long for a narrow window stays one line with the caret on it, nothing moves",
                   shift.isEmpty && lines.map(\.height) == heights && heights[2] == Theme.lineHeight && lines[2].starts.count <= 1,
                   "moved \(describe(shift, off, on)), heights \(heights) then \(lines.map(\.height))")
        }

        // 3. Calm: arrowing along a line with bold, code and a link moves nothing, one source character per press.
        let line = "a **bold** `c` and [link](https://e.com/x) end\n"
        if let (_, view) = editor(line) {
            let text = view.textView
            let source = line as NSString
            text.arm(caret: 0)
            let start = places(view)
            var steps: [Int] = [0]
            var shifted: [Int] = []
            var pendingSeen = false
            for _ in 0..<(source.length - 1) {
                text.moveRight(nil)
                steps.append(text.selectedRange().location)
                pendingSeen = pendingSeen || text.isCalmPending
                shifted += moved(start, places(view))
            }
            record("\(face)calm: → along a line with bold, code and a link moves no character, one source character per press",
                   shifted.isEmpty && steps == Array(0..<source.length) && pendingSeen,
                   "steps \(steps), moved \(Set(shifted).sorted().prefix(5))")
            steps = [text.selectedRange().location]
            for _ in 0..<(source.length - 1) {
                text.moveLeft(nil)
                steps.append(text.selectedRange().location)
                shifted += moved(start, places(view))
            }
            record("\(face)calm: ← back along it moves no character either, one source character per press",
                   shifted.isEmpty && steps == Array((0..<source.length).reversed()), "steps \(steps), moved \(Set(shifted).sorted().prefix(5))")

            // A rest on the bold shows its markers; leaving it hides them at once.
            let bold = source.range(of: "bold").location
            text.setSelectedRange(NSRange(location: bold + 2, length: 0))
            let waiting = Dump.lines(of: view)[0].visible
            spin(0.2)
            let early = Dump.lines(of: view)[0].visible
            spin(EditorTextView.calmDelay)
            text.stopSlide()
            let rested = Dump.lines(of: view)[0].visible
            text.setSelectedRange(NSRange(location: bold - 3, length: 0))
            let left = Dump.lines(of: view)[0].visible
            record("\(face)calm: the bold's markers show only once the caret rests on it, and hide at once when it leaves",
                   waiting == "a bold c and link end" && early == waiting && rested == "a **bold** c and link end"
                    && left == "a bold c and link end",
                   "\(waiting) / \(early) / \(rested) / \(left)")

            // They open over about 160 ms, their room growing from none, unless Reduce Motion is on.
            text.setSelectedRange(NSRange(location: bold + 2, length: 0))
            let after = source.range(of: " `c`").location
            let closed = places(view)[after + 2]?.x ?? 0
            spin(EditorTextView.calmDelay + 0.05)
            let sliding = !text.typesetting.opening.isEmpty
            let middle = places(view)[after + 2]?.x ?? 0
            // What one frame costs: the line laid out again.
            let clock = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<10 {
                view.layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: source.length), actualCharacterRange: nil)
                view.layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: source.length))
            }
            let frame = Double(DispatchTime.now().uptimeNanoseconds - clock) / 10 / 1_000_000
            spin(0.3)
            let open = places(view)[after + 2]?.x ?? 0
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            print(String(format: "SPEED \(face)calm slide: one frame lays the line out in %.2f ms", frame))
            record("\(face)calm: the markers slide open, the text after them moving a part of the way, then all of it; a frame lays out in under 4 ms",
                   reduce ? !sliding && open > closed : sliding && middle > closed && middle < open && text.typesetting.opening.isEmpty && frame < 4,
                   String(format: "x %.1f → %.1f → %.1f, frame %.2f ms, reduce motion %@", closed, middle, open, frame, reduce ? "on" : "off"))
            record("\(face)calm: the slide changed no byte", view.content.snapshot() == line, "")

            // Next to a note nothing opens: it stays its mark, and the text after it where it is.
            if let (_, noted) = editor("We ship on Friday<!-- note: \"Friday\": Monday --> at last\n") {
                let text = noted.textView, end = (noted.text as NSString).range(of: " at last").location
                text.arm(caret: 2)
                let at = places(noted)[end + 2]?.x ?? 0
                text.setSelectedRange(NSRange(location: end, length: 0))
                var moves: Set<CGFloat> = [], opened = false
                for _ in 0..<12 {
                    spin(EditorTextView.calmDelay / 6)
                    opened = opened || !text.typesetting.opening.isEmpty
                    moves.insert(places(noted)[end + 2]?.x ?? 0)
                }
                record("\(face)calm: the caret resting next to a note opens nothing", !opened && moves == [at] && at > 0
                           && Dump.lines(of: noted)[0].visible == "We ship on Friday✎ at last", "opened \(opened), x \(at) → \(moves)")
            }

            // A selection inside one line waits too.
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.setSelectedRange(NSRange(location: bold, length: 2))
            let selecting = Dump.lines(of: view)[0].visible
            record("\(face)calm: a selection inside the bold waits for the rest too", text.isCalmPending && selecting == "a bold c and link end",
                   selecting)
        }

        // 5. Task lines: the box stays drawn on the caret's line and nothing moves; with the
        // caret inside the box, its `[ ]` shows as typed, dimmed, in the room the box takes.
        let tasks = "Intro\n\n- [ ] open task\n- [x] done task\n* [ ] star task\n+ [X] plus task\n1. [ ] numbered task\n"
            + "- a\n  - [ ] nested task\n\n> - [ ] quoted task\n\n- [ ] long " + String(repeating: "words that wrap ", count: 12) + "\n\nAfter\n"
        if let (_, view) = editor(tasks) {
            let text = view.textView
            let source = tasks as NSString
            text.arm(caret: 0)
            let off = places(view)
            let heights = Dump.lines(of: view).map(\.height)
            var number = 0
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length), options: .byLines) { line, range, _, _ in
                number += 1
                guard let line, line.contains("] ") else { return }
                let open = range.location + (line as NSString).range(of: "[").location, close = open + 2
                let textStart = close + 2
                for (where_, caret) in [("on its text", textStart + 2), ("after its box", close + 1), ("before its [", open),
                                        ("inside its box", open + 1), ("before its ]", close)] {
                    text.arm(caret: caret)
                    let on = places(view)
                    let shift = moved(off, on)
                    let lines = Dump.lines(of: view)
                    let visible = lines[number - 1].visible
                    let inside = caret > open && caret <= close
                    let typed = source.substring(with: NSRange(location: open, length: 3))
                    let shows = inside ? visible.contains(typed) && !visible.contains("☐") && !visible.contains("☑")
                        : (visible.contains("☐") || visible.contains("☑")) && !visible.contains("[")
                    record("\(face)calm: the caret \(where_) on \(line.prefix(16).debugDescription) moves no character, "
                           + (inside ? "the box shown as typed" : "the box still drawn"),
                           shift.isEmpty && shows && lines.map(\.height) == heights,
                           "visible \(visible.debugDescription), moved \(describe(shift, off, on))")
                }
            }
            // ← from the text of a task, through its box, to the start of its line: one source character
            // per press, nothing moves.
            let start = source.range(of: "- [ ] open").location
            text.arm(caret: start + 6)
            var steps = [text.selectedRange().location]
            var shifted: [Int] = []
            for _ in 0..<6 {
                text.moveLeft(nil)
                steps.append(text.selectedRange().location)
                shifted += moved(off, places(view))
            }
            for _ in 0..<6 {
                text.moveRight(nil)
                steps.append(text.selectedRange().location)
                shifted += moved(off, places(view))
            }
            record("\(face)calm: ← and → through a task's box, one source character per press, no character moving",
                   shifted.isEmpty && steps == Array((start...start + 6).reversed()) + Array(start + 1...start + 6),
                   "steps \(steps), moved \(Set(shifted).sorted().prefix(5))")
            record("\(face)calm: the caret on task lines changed no byte", view.content.snapshot() == tasks, "")
        }

        // 4. A link's address is folded until the caret goes inside its parentheses; → and ← step through it.
        let linked = "see [text](https://e.com/a) now\n"
        if let (_, view) = editor(linked) {
            let text = view.textView
            let source = linked as NSString
            let open = source.range(of: "(").location, close = source.range(of: ")").location
            text.arm(caret: source.range(of: "text").location + 2)
            var seen: [String] = []
            var steps: [Int] = []
            for _ in 0..<5 {
                text.moveRight(nil)
                steps.append(text.selectedRange().location)
                seen.append(Dump.lines(of: view)[0].visible)
            }
            record("\(face)calm: → into a link's parentheses shows its address in full at once, then steps through it",
                   steps == Array(open - 2...open + 2) && seen[2] == "see [text](…) now" && seen[3] == "see [text](https://e.com/a) now"
                    && !text.isCalmPending,
                   "steps \(steps) \(seen)")
            text.arm(caret: close + 1)
            let folded = Dump.lines(of: view)[0].visible
            text.moveLeft(nil)
            let inside = (text.selectedRange().location, Dump.lines(of: view)[0].visible)
            text.moveLeft(nil)
            record("\(face)calm: ← from after a link into its parentheses shows the address, one character per press",
                   folded == "see [text](…) now" && inside.0 == close && inside.1 == "see [text](https://e.com/a) now"
                    && text.selectedRange().location == close - 1,
                   "\(folded), then \(inside), then \(text.selectedRange().location)")
        }
    }
}

/// Tables while a cell is edited (8 Dec 2026): typing does not move the column lines on every key,
/// the caret in a row shows what it shows on any line, a selection in a cell stays in the cell.
/// In an offscreen window that is never shown: its view takes the keys and clicks it is sent.
extension StyleChecks {
    static func calmTables(_ face: String) {
        func editor(_ text: String, width: CGFloat = 900) -> (Document, PlainEditorView, NSWindow)? {
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return nil }
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 500))
            let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = editor
            window.makeFirstResponder(editor.textView)
            editor.layoutManager.ensureLayout(for: editor.container)
            return (document, editor, window)
        }
        func verticals(_ view: PlainEditorView) -> [CGFloat] {
            view.layoutManager.ensureLayout(for: view.container)
            return view.content.grids.first.map { view.layoutManager.lines(of: $0).verticals } ?? []
        }
        func show(_ lines: [CGFloat]) -> String { lines.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        func type(_ view: PlainEditorView, _ key: String) {
            view.textView.insertText(key, replacementRange: view.textView.selectedRange())
            view.content.restyleNow()
        }
        func delete(_ view: PlainEditorView) {
            view.textView.deleteBackward(nil)
            view.content.restyleNow()
        }
        /// Every row's pipes on the grid's lines: the outer ones at its edges, the others in the middle.
        func onGrid(_ view: PlainEditorView) -> Bool {
            let lines = Dump.lines(of: view).filter { !$0.gridLines.isEmpty }
            guard let first = lines.first else { return false }
            return lines.allSatisfy { line in
                line.gridLines == first.gridLines && line.edges.enumerated().allSatisfy { index, edge in
                    let at = index == 0 ? edge : index == line.edges.count - 1 ? edge + Theme.advance : edge + Theme.advance / 2
                    return first.gridLines.contains { abs($0 - at) < 0.3 }
                }
            }
        }
        /// A click as the mouse makes it, its button already up: the view's own tracking ends at once.
        /// No mouse event left from before; a drag to the same point comes first, so the selection
        /// ends where the click is whatever the view read in between.
        func click(_ view: PlainEditorView, at character: Int, count: Int = 1) {
            let layout = view.layoutManager, text = view.textView
            let glyph = layout.glyphIndexForCharacter(at: character)
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.container)
            let inView = NSPoint(x: rect.midX + text.textContainerOrigin.x, y: rect.midY + text.textContainerOrigin.y)
            let point = text.convert(inView, to: nil)
            guard let window = text.window else { return }
            for clicks in 1...count {
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                       pressure: type == .leftMouseUp ? 0 : 1)
                }
                guard let down = event(.leftMouseDown), let drag = event(.leftMouseDragged), let up = event(.leftMouseUp) else { return }
                while NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], until: nil, inMode: .default, dequeue: true) != nil {}
                NSApp.postEvent(up, atStart: true)
                NSApp.postEvent(drag, atStart: true)
                text.mouseDown(with: down)
            }
        }

        // 1. A table that fits: typing in the widest cell of a column, then deleting it again.
        let fits = "Intro.\n\n| Name | Role | Notes |\n|---|---|---|\n| Alice | Dev | ok |\n| Bob | Design | fine |\n\nAfter.\n"
        if let (document, view, window) = editor(fits) {
            defer { window.close() }
            view.textView.arm(caret: NSMaxRange((fits as NSString).range(of: "Alice")))
            let rest = verticals(view)
            var seen = [rest]
            for key in ["x", "y", "z"] {
                type(view, key)
                if verticals(view) != seen.last! { seen.append(verticals(view)) }
            }
            record("\(face)table calm: typing three characters in the widest cell of a table that fits moves its lines at most once",
                   seen.count <= 2 && rest.count == 4, seen.map(show).joined(separator: " → "))
            let typed = verticals(view)
            for _ in 0..<3 { delete(view) }
            record("\(face)table calm: deleting them again moves no line while the caret is in the table",
                   verticals(view) == typed && document.content.snapshot() == fits, "\(show(typed)) → \(show(verticals(view)))")
            view.textView.setSelectedRange(NSRange(location: 2, length: 0))
            record("\(face)table calm: the caret leaving the table moves no line: a column that grew keeps its width",
                   verticals(view) == typed && typed != rest, "in the table \(show(typed)), after \(show(verticals(view))), at rest \(show(rest))")

            // The same, then a click on the paragraph after the table.
            view.textView.arm(caret: NSMaxRange((fits as NSString).range(of: "Alice")))
            for key in ["x", "y", "z"] { type(view, key) }
            for _ in 0..<3 { delete(view) }
            let held = verticals(view)
            click(view, at: (fits as NSString).range(of: "After").location + 2)
            record("\(face)table calm: after typing and deleting, a click on a paragraph outside the table moves no line",
                   held != rest && verticals(view) == held && view.textView.selectedRange().location > (fits as NSString).range(of: "After").location,
                   "held \(show(held)), after the click \(show(verticals(view))), rest \(show(rest)), caret \(view.textView.selectedRange().location)")

            // A double click, then a triple click, on a held table wider than at rest: the word and
            // the cell under the pointer, and no line moves before the click is done.
            view.textView.arm(caret: NSMaxRange((fits as NSString).range(of: "Alice")))
            for key in ["x", "y", "z"] { type(view, key) }
            for _ in 0..<3 { delete(view) }
            let wide = verticals(view)
            let design = (fits as NSString).range(of: "Design")
            click(view, at: design.location + 2, count: 2)
            let word = view.textView.selectedRange()
            let afterDouble = verticals(view)
            click(view, at: design.location + 2, count: 3)
            let cell = view.textView.selectedRange()
            // What the table moving under the pointer would change is where the selection starts.
            record("\(face)table calm: a double click on a held table selects from the word under the pointer, a triple click its cell, no line moving",
                   word.location == design.location && NSMaxRange(word) >= NSMaxRange(design) && cell == design
                    && afterDouble == wide && verticals(view) == wide && wide != rest,
                   "double \(word) triple \(cell) want \(design); lines \(show(wide)) → \(show(afterDouble)) → \(show(verticals(view)))")
        }

        // 2. A row with bold and a link, in a table that fits: the caret moving into it, onto the
        // link's text, into its address, resting on the bold.
        let marked = "Intro.\n\n| Name | Link | Notes |\n|---|---|---|\n| **Alice** | [site](https://example.com/a/very/long/path) | `code` |\n"
            + "| Bob | other | fine |\n\nAfter.\n"
        if let (_, view, window) = editor(marked) {
            defer { window.close() }
            let source = marked as NSString
            view.textView.arm(caret: NSMaxRange(source.range(of: "Bob")))
            let rest = verticals(view)
            view.textView.setSelectedRange(NSRange(location: source.range(of: "| [site").location + 1, length: 0))
            view.textView.revealNow()
            record("\(face)table calm: the caret moving into a row with bold and a link, between them, moves no line",
                   verticals(view) == rest && onGrid(view), "\(show(rest)) → \(show(verticals(view)))")
            var states: [String] = []
            for (place, offset) in [("site", 1), ("example", 2), ("Alice", 2)] {
                view.textView.setSelectedRange(NSRange(location: source.range(of: place).location + offset, length: 0))
                view.textView.revealNow()
                if !onGrid(view) { states.append("\(place): \(Dump.lines(of: view)[4])") }
            }
            record("\(face)table calm: on the link's text, in its address, resting on the bold: the row's pipes stay on the lines",
                   states.isEmpty, states.joined(separator: "; "))
            let link = Dump.lines(of: view)[4].visible
            view.textView.setSelectedRange(NSRange(location: source.range(of: "site").location + 1, length: 0))
            view.textView.revealNow()
            let folded = Dump.lines(of: view)[4].visible
            record("\(face)table calm: the caret on a link's text in a row shows its address folded, as on any line",
                   folded.contains("[site](…)") && !folded.contains("example") && !link.contains("example"), "\(link) / \(folded)")
            let last = verticals(view)
            view.textView.setSelectedRange(NSRange(location: 0, length: 0))
            record("\(face)table calm: the caret leaving the row moves no line",
                   verticals(view) == last, "\(show(last)) → \(show(verticals(view)))")
        }

        // 3. A table that just fits: typing until it no longer does. The other columns stay, the cell wraps.
        let edge = "Intro.\n\n| Name | Notes |\n|---|---|\n| Alice | " + String(repeating: "word ", count: 17) + "|\n| Bob | b |\n\nAfter.\n"
        let edgeWidth: CGFloat = face.isEmpty ? 760 : 640
        if let (document, view, window) = editor(edge, width: edgeWidth) {
            defer { window.close() }
            let at = NSMaxRange((edge as NSString).range(of: "word word word word word word word word word word word word word word word word word"))
            view.textView.arm(caret: at)
            let rest = verticals(view)
            var moves: [String] = []
            for _ in 0..<12 {
                let before = verticals(view)
                type(view, "w")
                let after = verticals(view)
                if before.count != after.count || zip(before.dropLast(), after.dropLast()).contains(where: { abs($0 - $1) > 0.01 }) {
                    moves.append("\(show(before)) → \(show(after))")
                }
            }
            let lines = Dump.lines(of: view)
            record("\(face)table calm: typing in the last cell of a table until it no longer fits moves no other column, the cell wraps",
                   moves.isEmpty && rest.count == 3 && (lines[4].starts.count > 1 || lines[4].height > Theme.lineHeight + 2 * Theme.tableRowPadding),
                   "moves \(moves.joined(separator: "; ")) row \(lines[4].starts.count) lines, \(lines[4].height) pt")
            _ = document
        }

        // 3b. A table that fits with two or three characters to spare: typing in the widest cell
        // of its first column. The few characters more do not fit: it is laid out cell by cell, once.
        func spare(_ count: Int) -> String {
            "Intro.\n\n| N | Notes |\n|---|---|\n| Alice\(String(repeating: "x", count: count)) | b |\n| Bob | c |\n\nAfter.\n"
        }
        func right(_ count: Int) -> CGFloat {
            guard let (_, view, window) = editor(spare(count), width: 520) else { return 0 }
            defer { window.close() }
            return verticals(view).last ?? 0
        }
        // The last count that fits: one more and the right edge stops moving, at the window's.
        var fitting = 0
        var last = right(0)
        for count in 1..<120 {
            let next = right(count)
            if abs(next - last) < 0.01 { fitting = count - 2; break }
            last = next
        }
        if fitting > 2, let (_, view, window) = editor(spare(fitting - 2), width: 520) {
            defer { window.close() }
            view.textView.arm(caret: (spare(fitting - 2) as NSString).range(of: " | b").location)
            let rest = verticals(view)
            var seen = [rest]
            for key in ["a", "b", "c", "d", "e"] {
                type(view, key)
                if verticals(view) != seen.last! { seen.append(verticals(view)) }
            }
            record("\(face)table calm: typing in a table that fits with a few characters to spare moves its lines at most once",
                   seen.count <= 2, seen.map(show).joined(separator: " → "))
        } else {
            record("\(face)table calm: a table that fits with a few characters to spare", false, "fits up to \(fitting)")
        }

        // 4. A selection over two drawn lines of a cell whose column wraps: drawn over that cell only.
        let long = "The importer kept dropping the last row of each batch after a restart of the worker, on the staging server only, and nobody noticed for a week."
        let open = "Intro.\n\n| Key | Value |\n|---|---|\n| one | \(long) |\n| two | short |\n\nAfter.\n"
        if let (_, view, window) = editor(open, width: 760) {
            defer { window.close() }
            let layout = view.layoutManager, text = view.textView
            let cell = (open as NSString).range(of: long)
            text.arm(caret: cell.location)
            layout.ensureLayout(for: view.container)
            var fragments: [(rect: NSRect, glyphs: NSRange)] = []
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: cell, actualCharacterRange: nil)) { rect, _, _, range, _ in
                fragments.append((rect, range))
            }
            if fragments.count >= 2 {
                // From the middle of its first drawn line to the middle of its second.
                let from = layout.characterIndexForGlyph(at: fragments[0].glyphs.location + fragments[0].glyphs.length / 2)
                let to = layout.characterIndexForGlyph(at: fragments[1].glyphs.location + fragments[1].glyphs.length / 2)
                let origin = text.textContainerOrigin
                let second = fragments[1].rect.offsetBy(dx: origin.x, dy: origin.y)
                let textLeft = second.minX + layout.location(forGlyphAt: fragments[1].glyphs.location).x
                let grid = verticals(view).map { $0 + origin.x }
                func picture() -> NSBitmapImageRep? {
                    let rect = second.insetBy(dx: 0, dy: 4)
                    guard let bitmap = text.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
                    text.cacheDisplay(in: rect, to: bitmap)
                    return bitmap
                }
                text.setSelectedRange(NSRange(location: cell.location, length: 0))
                let without = picture()
                text.setSelectedRange(NSRange(location: from, length: to - from))
                let with = picture()
                // How many pixels of a stretch of the second line differ with the selection drawn.
                func changed(from left: CGFloat, to right: CGFloat) -> Double {
                    guard let with, let without, right > left else { return -1 }
                    let scale = CGFloat(with.pixelsWide) / second.width
                    var differ = 0, all = 0
                    for x in Int((left - second.minX) * scale)..<Int((right - second.minX) * scale) {
                        for y in stride(from: 0, to: with.pixelsHigh, by: 2) {
                            all += 1
                            if with.colorAt(x: x, y: y) != without.colorAt(x: x, y: y) { differ += 1 }
                        }
                    }
                    return all == 0 ? -1 : Double(differ) / Double(all)
                }
                // The first column: from just right of the table's left line to just left of the next.
                let outside = grid.count >= 2 ? changed(from: grid[0] + 3, to: grid[1] - 3) : -1
                let inside = changed(from: textLeft + 1, to: textLeft + 60)
                record("\(face)table calm: a selection over two lines of a wrapping cell is drawn on that cell, not on the column before it",
                       outside == 0 && inside > 0.5, String(format: "first column %.2f changed, cell %.2f", outside, inside))
            } else {
                record("\(face)table calm: the long cell wraps", false, "\(fragments.count) drawn lines")
            }
            // A triple click in it selects the cell's text; across two cells, the rows as before.
            let triple = text.selectionRange(forProposedRange: NSRange(location: cell.location + 20, length: 0), granularity: .selectByParagraph)
            let across = text.selectionRange(forProposedRange: NSRange(location: (open as NSString).range(of: "one").location, length: 10),
                                             granularity: .selectByParagraph)
            let row = (open as NSString).lineRange(for: NSRange(location: cell.location, length: 0))
            record("\(face)table calm: a triple click in a cell selects its text, across two cells the whole row",
                   triple == cell && across == row, "triple \(triple) want \(cell), across \(across) want \(row)")
        }
    }
}

/// No frame of half-styled text (22 Dec 2026). What is drawn right after an edit, before the run
/// loop goes on, is what is drawn once the text is styled: the picture of the page is the same.
/// In a text over 100 KB too, where styling comes later, and there the page does not scroll either.
extension StyleChecks {
    static func steadyTyping(_ face: String) {
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func editor(_ text: String, width: CGFloat = 900) -> (Document, PlainEditorView, NSWindow)? {
            let document = Document()
            guard (try? document.load(Data(text.utf8), name: "check.md")) != nil else { return nil }
            let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 500))
            let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = editor
            window.makeFirstResponder(editor.textView)
            window.layoutIfNeeded()
            return (document, editor, window)
        }
        /// The page on screen, as drawn now.
        func picture(_ view: PlainEditorView) -> NSBitmapImageRep? {
            let visible = view.textView.visibleRect
            guard let bitmap = view.textView.bitmapImageRepForCachingDisplay(in: visible) else { return nil }
            view.textView.cacheDisplay(in: visible, to: bitmap)
            return bitmap
        }
        /// How many of the pixels differ, and how far down the page they start.
        func differ(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> String? {
            guard let a, let b, let left = a.bitmapData, let right = b.bitmapData,
                  a.bytesPerRow == b.bytesPerRow, a.pixelsHigh == b.pixelsHigh else { return "no picture" }
            var rows: [Int] = [], count = 0
            for row in 0..<a.pixelsHigh {
                let start = row * a.bytesPerRow
                guard memcmp(left + start, right + start, a.bytesPerRow) != 0 else { continue }
                rows.append(row)
                for byte in 0..<a.bytesPerRow where left[start + byte] != right[start + byte] { count += 1 }
            }
            return rows.isEmpty ? nil : "\(count) bytes differ, in pixel rows \(rows.first!)–\(rows.last!) of \(a.pixelsHigh)"
        }

        let wraps = """
            | Area | What we saw in the test | What to do about it | Owner |
            |---|---|---|---|
            | Sign in | The **reset link** is sent twice when the user clicks fast, and the second one is the only one that works | Send one link per minute and say so next to the button, then check the mail queue for older ones | Ana |
            | Billing | Invoices show the old address until the next day, see [the ticket](https://example.com/tickets/1234) | Refresh the address when it is saved, not at night | Ben |

            """
        let fits = "| Name | Role | Notes |\n|---|---|---|\n| Alice | **Dev** | ok |\n| Bob | Design | fine |\n"
        let open = "| Key | Value |\n|---|---|\n| one | \(String(repeating: "words that go on ", count: 12))|\n| two | short |\n"
        let words = "Some **bold**, `code` and [a link](https://example.com/a/long/address) then here <!-- note: check this --> and *more* words.\n"
        let after = "\n```swift\nlet x = 1\n```\n\nAfter the **end**.\n"
        enum Act { case key(String), delete, paste(String), accent }
        // What is typed, where, in which text.
        let edits: [(name: String, text: String, at: String, act: Act)] = [
            ("a letter in a cell that wraps", wraps, "per minute", .key("x")),
            ("a letter in the last cell that wraps", wraps, "not at night", .key("x")),
            ("a letter in a cell next to a link that wraps", wraps, "Ana", .key("x")),
            ("a letter deleted in a cell that wraps", wraps, "per minute", .delete),
            ("a paste in a cell that wraps", wraps, "per minute", .paste(" and **only** one")),
            ("an accent begun in a cell that wraps", wraps, "per minute", .accent),
            ("a letter right after the pipe of a cell that wraps", wraps, "only one that works |", .key("x")),
            ("a space more at the start of a cell that wraps", wraps, "only one that works | ", .key(" ")),
            ("the space at the start of a cell that wraps deleted", wraps, "only one that works | ", .delete),
            ("a letter in a table that fits", fits, "Design", .key("x")),
            ("a letter deleted in a table that fits", fits, "Design", .delete),
            ("an accent begun in a table that fits", fits, "Design", .accent),
            ("a letter in a table whose last column wraps", open, "one", .key("x")),
            ("a letter in the last column that wraps", open, "that go on words", .key("x")),
            ("a letter on a line with bold, code, a link and a note", words, "then here", .key("x")),
            ("a letter in bold", words, "bol", .key("x")),
            ("a letter in the text of a link", words, "a lin", .key("x")),
            ("a letter in the address of a link", words, "long/address", .key("x")),
            ("a letter deleted next to bold", words, "more", .delete),
            ("a paste on a line with a link", words, "then here", .paste(" **new** [part](https://example.com)")),
            ("an accent begun on a line with a link", words, "then here", .accent),
        ]
        let page = "A plain line of text that is there to fill the page with words. "
        for large in [false, true] {
            let before = large ? (0..<1650).map { "\(page)\($0)\n\n" }.joined() : "# A title\n\nIntro.\n\n"
            let rest = large ? "\n" + (0..<60).map { "\(page)\($0)\n\n" }.joined() : ""
            let size = large ? ", in a large text" : ""
            for (name, text, at, act) in edits {
                // The address of a link is dimmed: a letter in it is once the text is styled.
                if large, at == "long/address" { continue }
                let source = before + text + after + rest
                let place = NSMaxRange((source as NSString).range(of: at))
                guard let (document, view, window) = editor(source) else { continue }
                defer { window.close() }
                let typing = view.textView, clip = view.contentView
                typing.arm(caret: place)
                // The caret well inside the page. A large text is laid out in pieces: until those above
                // the caret are, it is not where it was said to be.
                for _ in 0..<4 {
                    clip.scroll(to: NSPoint(x: 0, y: max(0, view.caretRect().minY - 200)))
                    view.reflectScrolledClipView(clip)
                    _ = picture(view)
                    spin(0.01)
                }
                let top = clip.bounds.minY
                var tops: [CGFloat] = []
                let watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
                    tops.append(clip.bounds.minY)
                }
                defer { NotificationCenter.default.removeObserver(watch) }
                /// Right after the edit, then once the text is styled.
                func steady(_ what: String, composing: Bool = false, _ edit: () -> Void) {
                    tops = []
                    edit()
                    let ahead = !document.content.isStyled
                    let first = picture(view)
                    if composing { document.content.restyleNow() }
                    var waited = 0.0
                    while !document.content.isStyled, waited < 5 { spin(0.01); waited += 0.01 }
                    spin(0.02)
                    let last = picture(view)
                    let moved = tops.filter { abs($0 - top) > 0.5 }
                    record("\(face)steady: \(what)\(size): drawn at once as once styled, the page still",
                           differ(first, last) == nil && moved.isEmpty,
                           "\(differ(first, last) ?? "same picture"), styled \(ahead ? "later" : "at once"), page at \(top), scrolled \(moved)")
                }
                switch act {
                case .key(let key): steady(name) { typing.insertText(key, replacementRange: typing.selectedRange()) }
                case .delete:
                    steady(name) { typing.deleteBackward(nil) }
                    steady(name + ", undone") { typing.undoManager?.undo() }
                case .paste(let pasted):
                    let board = NSPasteboard(name: NSPasteboard.Name("com.clementrog.plain.check.steady"))
                    board.clearContents()
                    board.setString(pasted, forType: .string)
                    typing.pasteBoard = board
                    steady(name) { typing.paste(nil) }
                    steady(name + ", undone") { typing.undoManager?.undo() }
                    steady(name + ", made again") { typing.undoManager?.redo() }
                case .accent:
                    steady(name, composing: true) {
                        typing.setMarkedText("^", selectedRange: NSRange(location: 1, length: 0),
                                             replacementRange: NSRange(location: NSNotFound, length: 0))
                    }
                    typing.unmarkText()
                }
            }
        }

        func verticals(_ view: PlainEditorView, _ index: Int = 0) -> [CGFloat] {
            view.layoutManager.ensureLayout(for: view.container)
            guard view.content.grids.indices.contains(index) else { return [] }
            return view.layoutManager.lines(of: view.content.grids[index]).verticals
        }
        func type(_ view: PlainEditorView, _ keys: [String], after place: String) {
            view.textView.arm(caret: NSMaxRange((view.content.storage.string as NSString).range(of: place)))
            for key in keys { view.textView.insertText(key, replacementRange: view.textView.selectedRange()) }
        }

        // Another width of the window: the first picture at that width is the last one.
        if let (_, view, window) = editor("Intro.\n\n" + wraps + after) {
            defer { window.close() }
            _ = picture(view)
            var states: [String] = []
            for width: CGFloat in [820, 700, 960] {
                window.setContentSize(NSSize(width: width, height: 500))
                window.layoutIfNeeded() // as before any drawing
                let first = picture(view)
                spin(0.05)
                if let differ = differ(first, picture(view)) { states.append("\(width): \(differ)") }
            }
            record("\(face)steady: a table is drawn for the new width of the window at once", states.isEmpty, states.joined(separator: "; "))
        }

        // The same right after a key in a large text, before its styling caught up.
        let far = (0..<1650).map { "\(page)\($0)\n\n" }.joined()
        if let (document, view, window) = editor(wraps + after + far) {
            defer { window.close() }
            type(view, ["x"], after: "per minute")
            let behind = !document.content.isStyled
            window.setContentSize(NSSize(width: 820, height: 500))
            window.layoutIfNeeded()
            let first = picture(view)
            var waited = 0.0
            while !document.content.isStyled, waited < 5 { spin(0.01); waited += 0.01 }
            spin(0.05)
            let differ = differ(first, picture(view))
            record("\(face)steady: a table is drawn for the new width at once right after a key in a large text", behind && differ == nil,
                   "\(behind ? "" : "already styled, ")\(differ ?? "same picture")")
        }

        // ↑ and ↓ over the `---` row of a grid: the text under it stays where it is.
        for (name, table, above, below) in [("that fits", fits, "Role", "Dev"), ("that wraps", wraps, "What to do", "Send one")] {
            guard let (_, view, window) = editor("Intro.\n\n" + table + after) else { continue }
            defer { window.close() }
            let text = view.content.storage.string as NSString, typing = view.textView
            func top(_ place: String) -> CGFloat { view.caretRect(at: text.range(of: place).location).minY }
            func line() -> NSRange { text.lineRange(for: typing.selectedRange()) }
            typing.arm(caret: text.range(of: above).location + 1)
            let end = top("After the")
            var tops: [CGFloat] = []
            let header = line()
            typing.moveDown(nil)
            tops.append(top("After the"))
            let down = line()
            typing.moveUp(nil)
            tops.append(top("After the"))
            record("\(face)steady: ↓ and ↑ step over the --- row of a table \(name), the text below it still",
                   down == text.lineRange(for: text.range(of: below)) && line() == header && tops.allSatisfy { $0 == end },
                   "down on \(text.substring(with: down)), up on \(text.substring(with: line())), below at \(end) then \(tops)")
            typing.arm(caret: text.range(of: "|---").location + 2)
            record("\(face)steady: a click on the --- row of a table \(name) shows it as typed",
                   Dump.lines(of: view).contains { $0.visible.hasPrefix("|---") }, Dump.lines(of: view).map(\.visible).joined(separator: " / "))
        }

        // A column that grew keeps its width once the caret left.
        let two = "Intro.\n\n" + fits + "\nBetween.\n\n" + fits.replacingOccurrences(of: "Alice", with: "Carol") + "\nAfter.\n"
        if let (_, view, window) = editor(two) {
            defer { window.close() }
            let rest = verticals(view), below = verticals(view, 1)
            type(view, ["x", "y", "z"], after: "Alice")
            let grown = verticals(view)
            type(view, ["a", "b"], after: "Intro")
            let above = verticals(view)
            type(view, ["c", "d", "e"], after: "Carol")
            let other = (verticals(view), verticals(view, 1))
            type(view, ["f"], after: "Between")
            let board = NSPasteboard(name: NSPasteboard.Name("com.clementrog.plain.check.steady"))
            board.clearContents()
            board.setString("| Name | Role | Notes |\n|---|---|---|\n| A | B | C |\n\n", forType: .string)
            view.textView.pasteBoard = board
            view.textView.arm(caret: (view.content.storage.string as NSString).range(of: "| Name").location)
            let first = verticals(view)
            view.textView.paste(nil)
            record("\(face)steady: another table pasted right before a table whose column grew leaves it its width",
                   view.content.grids.count == 3 && verticals(view, 1) == first && verticals(view) != first,
                   "\(first), then \(verticals(view)) \(verticals(view, 1))")
            view.textView.undoManager?.undo()
            record("\(face)steady: a column that grew keeps its width through edits elsewhere and in another table",
                   grown != rest && above == grown && other.0 == grown && other.1 != below && verticals(view) == grown && verticals(view, 1) == other.1,
                   "rest \(rest), grown \(grown), typing above \(above), in the other table \(other), then \(verticals(view)) \(verticals(view, 1))")
        }

        // Its own widths again: another width of the window, another size of the text, a new text.
        func widths(_ view: PlainEditorView) -> [CGFloat] {
            let lines = verticals(view)
            return zip(lines.dropFirst(), lines).map { (($0 - $1) * 100).rounded() / 100 }
        }
        let size = PlainEditorView.fontSize
        let changes: [(String, (Document, NSWindow) -> Void)] = [
            ("another width of the window", { _, window in
                window.setContentSize(NSSize(width: 880, height: 500))
                window.layoutIfNeeded()
            }),
            ("another size of the text and back", { _, _ in
                PlainEditorView.fontSize = size + 1
                PlainEditorView.fontSize = size
            }),
            ("a new text", { document, _ in try? document.load(Data(two.utf8), name: "check.md") }),
        ]
        for (name, change) in changes {
            guard let (document, view, window) = editor(two) else { continue }
            defer { window.close() }
            let rest = widths(view)
            type(view, ["x", "y", "z"], after: "Alice")
            for _ in 0..<3 { view.textView.deleteBackward(nil) }
            view.textView.setSelectedRange(NSRange(location: 0, length: 0))
            let held = widths(view)
            change(document, window)
            record("\(face)steady: \(name) gives a table its own widths back",
                   held != rest && widths(view) == rest, "held \(held), then \(widths(view)), at rest \(rest)")
        }
    }
}
