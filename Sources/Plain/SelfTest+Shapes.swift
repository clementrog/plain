import AppKit
import PlainKit

/// Bullets, task boxes and tables drawn as shapes must still edit like plain text.
/// Clicks and keys go through the real event route; assertions are on source positions, on the
/// bytes of the text, and on what the dump says is drawn.
extension SelfTest {
    func testShapes() async {
        let text = "Intro line.\n\n- first bullet item\n- [ ] open task here\n- [x] done task\n\n"
            + "| Name | Value |\n|---|---|\n| **Déjà** | vu |\n| a | b |\n\nLast line.\n"
        let url = write("shapes/shapes.md", text)
        guard let document = await open(url) else {
            check("shapes: opens", false)
            return
        }
        guard await keysArrive(in: document, "shapes") else { return }
        let view = textView(document)
        func line(_ number: Int) -> Dump.Line? {
            let lines = drawn(document)
            return number <= lines.count ? lines[number - 1] : nil
        }
        func park() async { await click(on: index(of: "Intro", in: document, offset: 2), in: document) }

        await park()
        check("shapes: a bullet, an open and a done box, and a grid are drawn",
              line(3)?.visible == "• first bullet item" && line(4)?.visible == "☐ open task here" && line(5)?.visible == "☑ done task"
                && line(7)?.visible == "│ Name │ Value │" && line(8)?.visible == "" && line(8)?.height == Shapes.ruleHeight,
              [3, 4, 5, 7, 8].map { "\(line($0)?.visible ?? "?")" }.joined(separator: " / "))

        // A click inside a word lands on that character, on lines drawn with shapes and hidden characters.
        for (needle, offset, row) in [("bullet", 2, 3), ("open task", 1, 4), ("done", 2, 5), ("Déjà", 2, 9), ("Value", 3, 7)] {
            await park()
            let target = index(of: needle, in: document, offset: offset)
            let before = line(row)
            await click(on: target, in: document)
            check("shapes: a click inside \"\(needle)\" (drawn \"\(before?.visible ?? "?")\") puts the caret on that character",
                  caret(document) == target && view.selectedRange().length == 0, "caret \(caret(document)) want \(target)")
        }
        await click(on: index(of: "bullet", in: document, offset: 2), in: document)
        check("shapes: the caret's line shows its marker as typed", line(3)?.visible == "- first bullet item"
                && line(4)?.visible == "☐ open task here", "\(line(3)?.visible ?? "?")")

        // ← and → move one source character per press across what was hidden in front of a task.
        let open = index(of: "open task", in: document)
        await click(on: open, in: document)
        var positions = [caret(document)]
        var shown = [line(4)?.visible ?? "?"]
        for _ in 0..<5 {
            await press(.left)
            positions.append(caret(document))
            shown.append(line(4)?.visible ?? "?")
        }
        check("shapes: ← moves one source character per press through - [ ] of a task", positions == (0...5).map { open - $0 },
              "\(positions)")
        // The task box stays drawn on the caret's line. With the caret between its brackets it shows as typed.
        let box = "☐ open task here", typed = "[ ] open task here"
        check("shapes: on the task's line the box stays drawn, and shows as [ ] with the caret inside it",
              shown == [box, box, typed, typed, box, box], "\(shown)")
        positions = []
        for _ in 0..<5 {
            await press(.right)
            positions.append(caret(document))
        }
        check("shapes: → moves back one source character per press", positions == (1...5).map { open - 5 + $0 }, "\(positions)")
        check("shapes: back on the task's text, its box is drawn", line(4)?.visible == "☐ open task here", "\(line(4)?.visible ?? "?")")
        await press(.up)
        check("shapes: ↑ from a task reaches the bullet line above", sourceLine(document, at: caret(document)) == 3)
        await press(.down)
        await press(.down)
        check("shapes: ↓ twice reaches the done task below", sourceLine(document, at: caret(document)) == 5)

        // ↓ and ↑ step over the --- row, a thin line (22 Dec 2026). A click on it shows it as typed.
        await click(on: index(of: "Name", in: document, offset: 1), in: document)
        await press(.down)
        check("shapes: ↓ from the header row lands on the row under the --- row, which stays a thin line",
              sourceLine(document, at: caret(document)) == 9 && line(8)?.visible == "" && line(8)?.height == Shapes.ruleHeight,
              "line \(sourceLine(document, at: caret(document))) h\(line(8)?.height ?? 0)")
        await press(.up)
        check("shapes: ↑ from the row under it lands on the header row", sourceLine(document, at: caret(document)) == 7,
              "line \(sourceLine(document, at: caret(document)))")
        await click(on: index(of: "|---|---|", in: document, offset: 2), in: document)
        check("shapes: a click on the --- row shows it as typed, 20 pt high",
              sourceLine(document, at: caret(document)) == 8 && line(8)?.visible == "|---|---|" && line(8)?.height == Theme.lineHeight,
              "line \(sourceLine(document, at: caret(document))) shows \(line(8)?.visible ?? "?") h\(line(8)?.height ?? 0)")
        check("shapes: moving around changed no character", document.content.snapshot() == text && !document.isDocumentEdited)

        // Typing a task and leaving its line draws a box; typing a list item draws a bullet.
        view.setSelectedRange(NSRange(location: (document.content.string as NSString).length, length: 0))
        await type("- [ ] x")
        // ⇧Return: Return would go on with the task list.
        await press(.returnKey, [.shift])
        await type("* y")
        await pause(0.1)
        check("shapes: typed - [ ] x and * y are in the text as typed", document.content.snapshot() == text + "- [ ] x\n* y",
              document.content.snapshot().debugDescription)
        // The text has 12 lines; the typed ones are lines 13 and 14.
        check("shapes: on the caret's line, * y shows as typed", line(14)?.visible == "* y", "\(line(14)?.visible ?? "?")")
        await park()
        check("shapes: once the caret leaves, - [ ] x is drawn as a box and * y as a bullet",
              line(13)?.visible == "☐ x" && line(14)?.visible == "• y", "\(line(13)?.visible ?? "?") / \(line(14)?.visible ?? "?")")

        // Undo takes the typing back; the file was never written.
        var steps = 0
        while document.undoManager?.canUndo == true && steps < 40 {
            await press("z", [.command])
            steps += 1
        }
        check("shapes: undo takes back the typing, nothing else", document.content.snapshot() == text && !document.isDocumentEdited,
              "\(steps) steps, text \(document.content.snapshot().debugDescription)")
        check("shapes: the file was never written", self.text(url) == text)
    }

    /// Quotes with a bar, fence lines not drawn, taller table rows, room above headings.
    func testBlocks() async {
        let text = "Intro line.\n\n## Heading\n\n> quoted **text** here\n> second line\n\n```swift\nlet x = 1\n```\n\n"
            + "| Name | Value |\n|---|---|\n| **Déjà** | vu |\n\nLast line.\n"
        let url = write("blocks/blocks.md", text)
        guard let document = await open(url) else {
            check("blocks: opens", false)
            return
        }
        guard await keysArrive(in: document, "blocks") else { return }
        func line(_ number: Int) -> Dump.Line? {
            let lines = drawn(document)
            return number <= lines.count ? lines[number - 1] : nil
        }
        func park() async { await click(on: index(of: "Intro", in: document, offset: 2), in: document) }

        await park()
        check("blocks: a bar for the quote, the fence lines empty and 20 pt, a taller table row, room above the heading",
              line(5)?.visible == "┃ quoted text here" && line(8)?.visible == "" && line(8)?.height == Theme.lineHeight
                && line(10)?.height == Theme.lineHeight && line(14)?.height == Theme.lineHeight + 2 * Theme.tableRowPadding
                && line(3)?.height == Theme.lineHeight + 4 + 12, // a level 2 heading: 4 pt larger (17 pt), 12 pt above
              [3, 5, 8, 10, 14].map { "\(line($0)?.visible ?? "?") h\(line($0)?.height ?? 0)" }.joined(separator: " / "))

        // Clicks land on the character under the pointer, in a quote, in a taller row, in a heading.
        for (needle, offset) in [("text** here", 1), ("second", 2), ("Déjà", 2), ("vu |", 1), ("Heading", 3), ("let x", 2)] {
            await park()
            let target = index(of: needle, in: document, offset: offset)
            await click(on: target, in: document)
            check("blocks: a click inside \"\(needle.prefix(6))\" puts the caret on that character",
                  caret(document) == target && textView(document).selectedRange().length == 0, "caret \(caret(document)) want \(target)")
        }
        await click(on: index(of: "quoted", in: document, offset: 1), in: document)
        check("blocks: the caret's quote line shows its > as typed, not the bold the caret is not in", line(5)?.visible == "> quoted text here", "\(line(5)?.visible ?? "?")")

        // ↓ onto a fence line shows it as typed; past it, the fence is hidden again. Same height both ways.
        await click(on: index(of: "second", in: document, offset: 1), in: document)
        await press(.down)
        await press(.down)
        check("blocks: ↓ from the quote, past the empty line, lands on the opening fence, shown as typed",
              sourceLine(document, at: caret(document)) == 8 && line(8)?.visible == "```swift" && line(8)?.height == Theme.lineHeight,
              "line \(sourceLine(document, at: caret(document))) shows \(line(8)?.visible ?? "?") h\(line(8)?.height ?? 0)")
        await press(.down)
        check("blocks: ↓ again lands in the code, and the fence line shows nothing again",
              sourceLine(document, at: caret(document)) == 9 && line(8)?.visible == "" && line(8)?.height == Theme.lineHeight,
              "line \(sourceLine(document, at: caret(document))) h\(line(8)?.height ?? 0)")
        await press(.down)
        check("blocks: ↓ again lands on the closing fence, shown as typed",
              sourceLine(document, at: caret(document)) == 10 && line(10)?.visible == "```", "line \(sourceLine(document, at: caret(document)))")
        check("blocks: moving around changed no character", document.content.snapshot() == text && !document.isDocumentEdited)

        // Typing a quote and leaving its line draws the bar.
        textView(document).setSelectedRange(NSRange(location: (document.content.string as NSString).length, length: 0))
        await type("> new quote")
        await park()
        check("blocks: a typed > is drawn as a bar once the caret leaves", line(17)?.visible == "┃ new quote"
                && document.content.snapshot() == text + "> new quote", "\(line(17)?.visible ?? "?")")
        var steps = 0
        while document.undoManager?.canUndo == true && steps < 30 {
            await press("z", [.command])
            steps += 1
        }
        check("blocks: undo takes the typing back, the file was never written",
              document.content.snapshot() == text && !document.isDocumentEdited && self.text(url) == text, "\(steps) steps")
    }
}
