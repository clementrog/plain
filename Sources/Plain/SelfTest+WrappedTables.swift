import AppKit
import PlainKit

/// A table with more than one column too wide for the window stays a grid,
/// each cell wrapping in its column. Through real clicks and keys: a click on a wrapped line of a
/// cell, typing there, Tab to the next cell, and a narrower window.
extension SelfTest {
    func testWrappedTables() async {
        let first = "The importer kept dropping the last row of each batch after a restart of the worker, on the staging server only."
        let second = "Moved the check into `validate()`, added a **test** that fails on the old code, and wrote a “before / after” note."
        let text = "Intro.\n\n| # | Agent | What happened | What it did |\n|---|---|---|---|\n"
            + "| 1 | codex | \(first) | \(second) |\n| 2 | claude | \(first) | \(second) |\n\nAfter.\n"
        let url = write("tables/wrapped.md", text)
        guard let document = await open(url) else {
            check("wrapped tables: opens", false)
            return
        }
        guard await keysArrive(in: document, "wrapped tables") else { return }
        func now() -> String { document.content.snapshot() }
        func grid() -> (rows: Int, aligned: Bool) {
            let rows = drawn(document).filter { !$0.gridLines.isEmpty }
            return (rows.count, Set(rows.map(\.gridLines)).count == 1)
        }
        let opened = grid()
        check("wrapped tables: drawn as a grid, its lines at the same places in every row", opened.rows == 4 && opened.aligned,
              "\(opened)")

        // A click on a character on the second drawn line of a long cell: the caret goes there.
        let restart = index(of: "restart", in: document)
        let layout = textView(document).layoutManager!
        let firstTop = layout.boundingRect(forGlyphRange: NSRange(location: layout.glyphIndexForCharacter(at: index(of: "The importer", in: document)), length: 1),
                                           in: textView(document).textContainer!).minY
        let restartTop = layout.boundingRect(forGlyphRange: NSRange(location: layout.glyphIndexForCharacter(at: restart), length: 1),
                                             in: textView(document).textContainer!).minY
        await click(on: restart, in: document)
        check("wrapped tables: a click on a wrapped line of a cell puts the caret on that character",
              caret(document) == restart && restartTop > firstTop, "caret \(caret(document)) want \(restart), lines at \(firstTop) and \(restartTop)")

        // The same in the next column, which starts again at the row's top.
        let fails = index(of: "fails", in: document)
        await click(on: fails, in: document)
        check("wrapped tables: a click in the next long column puts the caret there", caret(document) == fails,
              "caret \(caret(document)) want \(fails)")

        // Typing there: the letter lands at the caret, the grid holds; ⌘Z takes it back.
        await type("X")
        check("wrapped tables: a letter typed in a wrapped cell lands at the caret",
              now() == (text as NSString).replacingCharacters(in: NSRange(location: fails, length: 0), with: "X"), now().debugDescription)
        let typed = grid()
        check("wrapped tables: after typing, still a grid", typed.rows == 4 && typed.aligned, "\(typed)")
        await press("z", [.command])
        check("wrapped tables: ⌘Z takes the letter back", now() == text, now().debugDescription)

        // Tab from the Agent cell goes to the end of the long cell after it, as in any table.
        await click(on: index(of: "codex", in: document, offset: 2), in: document)
        await press(.tab)
        let end = index(of: "only. |", in: document, offset: 5)
        check("wrapped tables: Tab goes to the end of the next cell, a long one", caret(document) == end,
              "caret \(caret(document)) want \(end)")

        // A narrower window: still a grid, the text as it was.
        if let window = window(document) {
            let frame = window.frame
            window.setFrame(NSRect(origin: frame.origin, size: NSSize(width: 640, height: frame.height)), display: true)
            await drain()
            await pause(0.3)
            let narrow = grid()
            check("wrapped tables: in a narrower window, still a grid, the text unchanged",
                  narrow.rows == 4 && narrow.aligned && now() == text, "\(narrow)")
            window.setFrame(frame, display: true)
            await drain()
        }
        check("wrapped tables: nothing written", (try? String(contentsOf: url, encoding: .utf8)) == text)
        document.updateChangeCount(.changeCleared)
        document.close()
        await drain()
    }
}
