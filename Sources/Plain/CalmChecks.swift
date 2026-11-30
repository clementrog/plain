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
