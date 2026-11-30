import AppKit
import PlainKit

/// A table made with `/table` and with Table > Insert Table, filled in with Tab, through
/// real keys and clicks. Assertions are on the bytes of the text and on the caret.
extension SelfTest {
    func testTables() async {
        let text = "Intro line.\n\n\nLast line.\n\n```\n/table\n```\n"
        let url = write("tables/make.md", text)
        guard let document = await open(url) else {
            check("tables: opens", false)
            return
        }
        guard await keysArrive(in: document, "tables") else { return }
        func now() -> String { document.content.snapshot() }
        func line(_ number: Int) -> Dump.Line? {
            let lines = drawn(document)
            return number <= lines.count ? lines[number - 1] : nil
        }
        let empty = "|  |  |  |\n|---|---|---|\n|  |  |  |\n|  |  |  |"

        // `/table` then Return, on the empty line above "Last line.".
        await click(on: index(of: "Last", in: document), in: document)
        await press(.up)
        await type("/table")
        let typed = "Intro line.\n\n/table\nLast line.\n\n```\n/table\n```\n"
        check("tables: /table is typed on the empty line", now() == typed, now().debugDescription)
        await press(.returnKey)
        let made = "Intro line.\n\n" + empty + "\n\nLast line.\n\n```\n/table\n```\n"
        check("tables: then Return makes an empty table, a blank line before Last line., the caret in the first cell",
              now() == made && caret(document) == 15, "\(now().debugDescription) caret \(caret(document))")
        check("tables: the tab is marked as edited", document.isDocumentEdited)
        await press("z", [.command])
        check("tables: one ⌘Z gives /table back", now() == typed, now().debugDescription)
        // Redo, chosen in the Edit menu: which key makes ⇧⌘Z depends on the keyboard layout.
        let edit = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
        edit?.update()
        if let edit, let redo = edit.items.firstIndex(where: { $0.title == "Redo" }), edit.items[redo].isEnabled {
            edit.performActionForItem(at: redo)
        }
        await drain()
        check("tables: Edit > Redo makes the table again", now() == made, now().debugDescription)
        guard now() == made else { return }

        // Typing and Tab fill the header and the first row, over the --- row.
        await click(on: 15, in: document)
        check("tables: a click in the first cell puts the caret there", caret(document) == 15, "caret \(caret(document))")
        for (word, last) in [("Name", false), ("Owner", false), ("Due", false), ("Domain", false), ("Julie", false), ("Paid", true)] {
            await type(word)
            if !last { await press(.tab) }
        }
        let filled = "Intro line.\n\n| Name | Owner | Due |\n|---|---|---|\n| Domain | Julie | Paid |\n|  |  |  |\n\n"
            + "Last line.\n\n```\n/table\n```\n"
        check("tables: typing and Tab fill the header and the first row", now() == filled, now().debugDescription)
        // Each step below starts from the text the one before left: stop at the first that went wrong.
        guard now() == filled else { return }

        // Tab across the empty row, then in its last cell: a row is added.
        await press(.tab)
        let lastRow = index(of: "|  |  |  |\n\nLast", in: document)
        check("tables: Tab from the last cell of a row goes to the first cell of the next", caret(document) == lastRow + 2,
              "caret \(caret(document)) want \(lastRow + 2)")
        await press(.tab)
        await press(.tab)
        check("tables: Tab again reaches the last cell", caret(document) == lastRow + 8, "caret \(caret(document)) want \(lastRow + 8)")
        await press(.tab)
        let added = filled.replacingOccurrences(of: "|  |  |  |\n\n", with: "|  |  |  |\n|  |  |  |\n\n")
        check("tables: Tab in the last cell adds a row, the caret in its first cell",
              now() == added && caret(document) == lastRow + 11 + 2, "\(now().debugDescription) caret \(caret(document))")
        await press("z", [.command])
        check("tables: one ⌘Z takes the added row back", now() == filled, now().debugDescription)
        guard now() == filled else { return }

        // ⇧Tab goes back, over the --- row.
        await click(on: index(of: "Julie", in: document, offset: 2), in: document)
        await press(.backTab, [.shift])
        check("tables: ⇧Tab goes to the end of the cell before", caret(document) == index(of: "Domain", in: document, offset: 6),
              "caret \(caret(document))")
        await press(.backTab, [.shift])
        check("tables: ⇧Tab from the first cell of a row goes to the last cell of the header",
              caret(document) == index(of: "Due", in: document, offset: 3), "caret \(caret(document))")

        // What is drawn, once the caret leaves.
        await click(on: index(of: "Intro", in: document, offset: 2), in: document)
        check("tables: drawn as a grid, the header bold, the --- row a thin line",
              line(3)?.visible == "│ Name │ Owner │ Due │" && line(3)?.runs.contains { $0.style == "bold" && $0.text.contains("Name") } == true
                && line(4)?.height == Shapes.ruleHeight,
              "\(line(3)?.visible ?? "?") / h\(line(4)?.height ?? 0)")

        // Tab outside a table types a tab.
        await press(.tab)
        check("tables: Tab outside a table types a tab", now() == filled.replacingOccurrences(of: "Intro", with: "In\ttro"),
              now().debugDescription)
        await press("z", [.command])
        guard now() == filled else { return }

        // ⌥⌘T below a line of text adds a table after a blank line.
        await click(on: index(of: "Last line", in: document, offset: 3), in: document)
        await press("t", [.command, .option])
        let inserted = filled.replacingOccurrences(of: "Last line.\n", with: "Last line.\n\n" + empty + "\n")
        check("tables: ⌥⌘T below a line adds an empty table after a blank line, the caret in its first cell",
              now() == inserted && caret(document) == index(of: "Last line.\n\n", in: document, offset: 12 + 2),
              "\(now().debugDescription) caret \(caret(document))")
        await press("z", [.command])
        check("tables: one ⌘Z takes it back", now() == filled, now().debugDescription)
        guard now() == filled else { return }

        // `/table` then Return in a code block is a new line.
        await click(on: index(of: "/table\n```", in: document, offset: 5), in: document)
        await press(.right)
        await press(.returnKey)
        check("tables: /table then Return in a code block types a new line",
              now() == filled.replacingOccurrences(of: "/table\n```", with: "/table\n\n```"), now().debugDescription)

        // Undo takes everything back; the file was never written.
        var steps = 0
        while document.undoManager?.canUndo == true && steps < 60 {
            await press("z", [.command])
            steps += 1
        }
        check("tables: undo takes everything back", now() == text && !document.isDocumentEdited, "\(steps) steps, \(now().debugDescription)")
        check("tables: the file was never written", self.text(url) == text)
    }
}

/// Rows and columns, from the shortcuts of the Table menu and from a right click.
extension SelfTest {
    func testTableEditing() async {
        let text = "Intro line.\n\n| A | B |\n|---|---|\n| c | d |\n| e | f |\n\nLast line.\n"
        let url = write("tables/edit.md", text)
        guard let document = await open(url), let window = window(document) else {
            check("table-edit: opens", false)
            return
        }
        guard await keysArrive(in: document, "table-edit") else { return }
        func now() -> String { document.content.snapshot() }
        func position(_ needle: String, _ offset: Int = 0) -> Int { (text as NSString).range(of: needle).location + offset }

        // Each shortcut on a cell, then one ⌘Z.
        let up = SelfTest.Named.up, down = SelfTest.Named.down, left = SelfTest.Named.left, right = SelfTest.Named.right
        // ⌫ is the key with code 51 on every layout; the arrows are read from their characters.
        let cases: [(name: String, on: String, key: SelfTest.Named, shift: Bool, after: String, caret: Int)] = [
            ("⌥⌘↓ adds a row below", "c |", down, false,
             text.replacingOccurrences(of: "| c | d |\n", with: "| c | d |\n|  |  |\n"), position("| e") + 2),
            ("⌥⌘↑ adds a row above", "e |", up, false,
             text.replacingOccurrences(of: "| e | f |\n", with: "|  |  |\n| e | f |\n"), position("| e") + 2),
            ("⌥⌘→ adds a column to the right", "c |", right, false,
             text.replacingOccurrences(of: "| A | B |\n|---|---|\n| c | d |\n| e | f |",
                                       with: "| A |  | B |\n|---|---|---|\n| c |  | d |\n| e |  | f |"), position("| c") + 3 + 7 + 3),
            ("⌥⌘← adds a column to the left", "d |", left, false,
             text.replacingOccurrences(of: "| A | B |\n|---|---|\n| c | d |\n| e | f |",
                                       with: "| A |  | B |\n|---|---|---|\n| c |  | d |\n| e |  | f |"), position("| c") + 3 + 7 + 3),
            ("⌥⌘⌫ deletes the row", "c |", .delete, false,
             text.replacingOccurrences(of: "| c | d |\n", with: ""), position("e |") + 1 - 10),
            ("⌥⇧⌘⌫ deletes the column", "B |", .delete, true,
             text.replacingOccurrences(of: "| A | B |\n|---|---|\n| c | d |\n| e | f |", with: "| A |\n|---|\n| c |\n| e |"),
             position("A") + 1),
        ]
        for entry in cases {
            await click(on: index(of: entry.on, in: document), in: document)
            if entry.key == .delete {
                await press(keyCode: 51, entry.shift ? [.maskCommand, .maskAlternate, .maskShift] : [.maskCommand, .maskAlternate])
            } else {
                await press(entry.key, [.command, .option])
            }
            check("table-edit: \(entry.name), the caret in the expected cell", now() == entry.after && caret(document) == entry.caret,
                  "\(now().debugDescription) caret \(caret(document)) want \(entry.caret)")
            await press("z", [.command])
            check("table-edit: one ⌘Z takes it back", now() == text, now().debugDescription)
        }

        // Where a command is off, its item is off and its shortcut changes nothing.
        let table = NSApp.mainMenu?.items.first { $0.submenu?.title == "Table" }?.submenu
        func enabled() -> [Bool] {
            table?.update()
            return table?.items.filter { $0.action == #selector(EditorTextView.editTable(_:)) }.map(\.isEnabled) ?? []
        }
        await click(on: index(of: "Intro", in: document, offset: 2), in: document)
        check("table-edit: outside a table the six items are off", enabled() == Array(repeating: false, count: 6), "\(enabled())")
        await press(down, [.command, .option])
        await press(keyCode: 51, [.maskCommand, .maskAlternate])
        await press(keyCode: 51, [.maskCommand, .maskAlternate, .maskShift])
        check("table-edit: outside a table their shortcuts change nothing", now() == text && !document.isDocumentEdited,
              now().debugDescription)
        await click(on: index(of: "A |", in: document), in: document)
        check("table-edit: on the header, Add Row Above and Delete Row are off",
              enabled() == [false, true, true, true, false, true], "\(enabled())")
        await press(keyCode: 51, [.maskCommand, .maskAlternate])
        check("table-edit: on the header, ⌥⌘⌫ changes nothing", now() == text, now().debugDescription)

        // A right click in a cell puts the caret there and shows the six items first; choosing one does it.
        final class Shown: @unchecked Sendable { var menu: NSMenu?; var items: [(String, Bool)] = [] }
        let shown = Shown()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                                              queue: nil) { note in
            MainActor.assumeIsolated {
                // On macOS 26.6 a right click makes the menu bar begin tracking first (seen in the test Mac): skip it.
                guard let menu = note.object as? NSMenu, menu !== NSApp.mainMenu, shown.menu == nil else { return }
                shown.menu = menu
                let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        shown.items = menu.items.map { ($0.title, $0.isEnabled) }
                        menu.cancelTracking()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func rightClick(_ character: Int) async {
            shown.menu = nil
            shown.items = []
            let target = point(of: character, in: document)
            postMouse(.rightMouseDown, at: target, in: window)
            postMouse(.rightMouseUp, at: target, in: window)
            await drain()
            await until(3) { !shown.items.isEmpty }
            await drain()
        }
        let titles = EditorTextView.tableCommands.map(\.title)
        await rightClick(index(of: "d |", in: document))
        check("table-edit: a right click in a cell puts the caret there", caret(document) == index(of: "d |", in: document),
              "caret \(caret(document)) want \(index(of: "d |", in: document))")
        check("table-edit: its menu starts with the six items, all on in a body row",
              shown.items.prefix(6).map(\.0) == titles && shown.items.prefix(6).allSatisfy(\.1), "\(shown.items)")
        if let menu = shown.menu, let delete = menu.items.firstIndex(where: { $0.title == "Delete Row" }) {
            menu.performActionForItem(at: delete)
            await drain()
        }
        check("table-edit: choosing Delete Row deletes the row clicked", now() == text.replacingOccurrences(of: "| c | d |\n", with: ""),
              now().debugDescription)
        await press("z", [.command])
        check("table-edit: one ⌘Z takes it back", now() == text, now().debugDescription)
        await rightClick(index(of: "Intro", in: document, offset: 2))
        check("table-edit: a right click outside a table shows no table item",
              !shown.items.isEmpty && !shown.items.contains { titles.contains($0.0) }, "\(shown.items)")

        // The file was never written.
        check("table-edit: nothing left to undo, the file was never written",
              now() == text && !document.isDocumentEdited && self.text(url) == text, now().debugDescription)
    }
}
