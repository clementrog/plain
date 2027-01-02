import AppKit
import PlainKit

/// View > Font. Chosen from the menu, it draws every open tab in that font, and changes
/// nothing else: not the text, not the edited mark, not undo, not the line at the top, not the selection.
extension SelfTest {
    /// The View > Font menu and the place of an item in it.
    func fontItem(_ title: String) -> (menu: NSMenu, index: Int)? {
        guard let view = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu,
              let fonts = view.items.first(where: { $0.title == "Font" })?.submenu,
              let index = { fonts.delegate?.menuNeedsUpdate?(fonts); return fonts.items.firstIndex { $0.title == title } }() else { return nil }
        return (fonts, index)
    }

    /// Chooses an item the way a click on it does: the menu validates it, then sends its action.
    func chooseFont(_ title: String) async -> Bool {
        guard let (menu, index) = fontItem(title) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        await drain()
        return true
    }

    /// Whether the menu shows the check mark on an item, as it would when opened.
    func isChecked(_ title: String) -> Bool {
        guard let (menu, index) = fontItem(title) else { return false }
        menu.update()
        return menu.items[index].state == .on
    }

    func family(_ document: Document, at needle: String) -> String? {
        let location = index(of: needle, in: document)
        guard location < document.content.storage.length else { return nil }
        return (document.content.storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.familyName
    }

    func testFont() async {
        // Long lines that wrap in the mono font and not in the sans one: the line at the top of the
        // window has a different height above it in each font.
        var text = "# Fonts\n\nA **bold** word, `code` and [a link](https://e.com).\n\n| Name | Value |\n|---|---|\n"
            + "| **Déjà** | `x` |\n| iiii | WWWWWW |\n\n```\nlet x = 1\n```\n\n"
        for line in 1...200 {
            if line == 20 {
                // A link whose address, shown, takes several rows: a line that wraps differently revealed.
                text += "Line 20 has [a link](https://example.com/" + String(repeating: "long/path/", count: 30) + ") in it.\n"
                continue
            }
            text += "Line \(line) holds enough words to run past the width of the window in the mono font, "
                + "and it fits on one line in sans.\n"
        }
        let first = write("font/first.md", text)
        let second = write("font/second.md", "Second **tab** with `code`.\n")
        guard let one = await open(first), let two = await open(second), let controller = one.editorController else {
            check("font: the files open", false)
            return
        }
        let storedBefore = UserDefaults.standard.object(forKey: Fonts.key) as? String
        check("font: a check run starts in System Mono, and the menu says so",
              Theme.face == .mono && isChecked("System Mono") && !isChecked("System Sans"))
        window(one)?.makeKeyAndOrderFront(nil)
        await drain()
        guard await keysArrive(in: one, "font") else { return }

        // Scrolled down, then a selection inside a line. The caret leaves the first line, whose markers
        // it showed, and that line's layout is dropped: the font switch is the first to ask where the
        // window is after that. The place is read before the selection, which does not scroll.
        controller.restore(EditorWindowController.Place(topLine: 40, offset: 0, caretLine: 0, caretColumn: 0))
        await drain()
        let before = controller.place()
        let line50 = index(of: "Line 50 holds", in: one)
        textView(one).setSelectedRange(NSRange(location: line50 + 5, length: 2))
        await drain()
        let selection = textView(one).selectedRange()

        let chose = await chooseFont("System Sans")
        let sans = NSFont.systemFont(ofSize: 13).familyName, mono = Theme.mono.familyName
        check("font: View > Font > System Sans is there and can be chosen", chose)
        check("font: System Sans draws the text of every tab in the sans font",
              family(one, at: "word") == sans && family(one, at: "bold") == sans && family(one, at: "Line 3 ") == sans
                && family(two, at: "Second") == sans && family(two, at: "tab") == sans,
              "\(String(describing: family(one, at: "word"))) \(String(describing: family(two, at: "tab")))")
        check("font: code stays in the mono font", family(one, at: "code") == mono && family(one, at: "let x") == mono
                && family(two, at: "code") == mono)
        check("font: the menu marks System Sans", isChecked("System Sans") && !isChecked("System Mono"))
        check("font: no tab is marked as edited and there is nothing to undo",
              !one.isDocumentEdited && !two.isDocumentEdited && one.undoManager?.canUndo != true && two.undoManager?.canUndo != true)
        check("font: the text of every tab is unchanged", one.content.snapshot() == text
                && two.content.snapshot() == "Second **tab** with `code`.\n")
        let after = controller.place()
        check("font: the same line stays at the top of the window, and the selection is kept",
              after.topLine == before.topLine && abs(after.offset - before.offset) < 1 && textView(one).selectedRange() == selection,
              "top \(before.topLine) -> \(after.topLine), offset \(before.offset) -> \(after.offset), "
                + "selection \(selection) -> \(textView(one).selectedRange())")
        let rows = drawn(one).filter { !$0.edges.isEmpty }
        check("font: the table is lined up in the sans font",
              rows.count == 4 && rows.allSatisfy { $0.edges.count == 3 }
                && (0..<3).allSatisfy { column in rows.allSatisfy { abs($0.edges[column] - rows[0].edges[column]) < 0.3 } },
              rows.map { $0.edges.map { String(format: "%.1f", $0) }.joined(separator: " ") }.joined(separator: " / "))

        // A tab opened now is in the sans font too, and so is a letter typed in it.
        let third = write("font/third.md", "Third **tab**.\n")
        if let three = await open(third) {
            check("font: a tab opened after the choice is in the sans font", family(three, at: "Third") == sans)
            textView(three).setSelectedRange(NSRange(location: 5, length: 0))
            if await keysArrive(in: three, "font, in System Sans") {
                await press("w")
                await pause(0.1)
                check("font: a letter typed in System Sans is drawn in the sans font",
                      three.content.snapshot() == "Thirdw **tab**.\n" && family(three, at: "dw") == sans,
                      "\(three.content.snapshot().debugDescription) \(String(describing: family(three, at: "dw")))")
                await press("z", [.command])
            }
        }

        // A selection over several lines, from above the window, that starts on a line with a hidden link.
        window(one)?.makeKeyAndOrderFront(nil)
        await drain()
        _ = await chooseFont("System Mono")
        controller.restore(EditorWindowController.Place(topLine: 40, offset: 0, caretLine: 0, caretColumn: 0))
        await drain()
        let spanTop = controller.place()
        let span = NSRange(location: index(of: "Line 20 has", in: one, offset: 3),
                           length: index(of: "Line 45 holds", in: one) - index(of: "Line 20 has", in: one, offset: 3))
        textView(one).setSelectedRange(span)
        await drain()
        check("font: a selection from above the window over several lines, one with a hidden link: set up",
              spanTop.topLine == 40 && textView(one).revealedLine == nil, "top \(spanTop.topLine)")
        _ = await chooseFont("System Sans")
        let spanAfter = controller.place()
        check("font: with that selection, System Sans keeps the same line at the top and the selection",
              spanAfter.topLine == spanTop.topLine && abs(spanAfter.offset - spanTop.offset) < 1 && textView(one).selectedRange() == span,
              "top \(spanTop.topLine) -> \(spanAfter.topLine), offset \(spanTop.offset) -> \(spanAfter.offset), "
                + "selection \(span) -> \(textView(one).selectedRange())")
        _ = await chooseFont("System Mono")
        let spanBack = controller.place()
        check("font: and back in System Mono too", spanBack.topLine == spanTop.topLine && textView(one).selectedRange() == span,
              "top \(spanTop.topLine) -> \(spanBack.topLine)")
        _ = await chooseFont("System Sans")

        let beforeBack = controller.place()
        check("font: View > Font > System Mono can be chosen", await chooseFont("System Mono"))
        check("font: System Mono draws every tab in the mono font again",
              family(one, at: "word") == mono && family(two, at: "Second") == mono && isChecked("System Mono") && !isChecked("System Sans"))
        let back = controller.place()
        check("font: back in System Mono, the same line at the top, nothing edited, the text unchanged",
              back.topLine == beforeBack.topLine && !one.isDocumentEdited && !two.isDocumentEdited
                && one.content.snapshot() == text, "top \(beforeBack.topLine) -> \(back.topLine)")
        check("font: a check run does not store the choice",
              UserDefaults.standard.object(forKey: Fonts.key) as? String == storedBefore)
        check("font: no file was written", self.text(first) == text && self.text(second) == "Second **tab** with `code`.\n"
                && self.text(third) == "Third **tab**.\n")
    }

    /// The menu of the Font row of Settings, with real clicks and keys, and View > Font beside it.
    func testFontMenu() async {
        let lines = (1...200).map { "Line \($0) holds enough words to run past the width of the window in the mono font, and `code`.\n" }.joined()
        let text = "# Fonts\n\n| A | B |\n|---|---|\n| **one** | 2 |\n\n" + lines
        guard let one = await open(write("font-menu/first.md", text)), let two = await open(write("font-menu/second.md", text)),
              let window = window(one) else { return check("font menu: two files open", false) }
        let kept = UserDefaults.standard.string(forKey: Fonts.key)
        defer {
            SettingsWindow.shown?.window.close()
            Fonts.choose(.mono)
        }
        window.makeKeyAndOrderFront(nil)
        await drain()
        guard await keysArrive(in: one, "font menu") else { return }
        textView(one).setSelectedRange(NSRange(location: index(of: "Line 50 holds", in: one), length: 0))
        await type("x")
        let edited = one.content.snapshot()
        let places = [(one, 40, "Line 52 "), (two, 90, "Line 95 ")].compactMap { document, top, words -> (document: Document, place: EditorWindowController.Place, selection: NSRange)? in
            guard let controller = document.editorController else { return nil }
            controller.restore(EditorWindowController.Place(topLine: top, offset: 3, caretLine: 0, caretColumn: 0))
            textView(document).setSelectedRange(NSRange(location: index(of: words, in: document), length: 6))
            return (document, controller.place(), textView(document).selectedRange())
        }
        await drain()
        func still() -> String {
            places.compactMap { tab in
                guard let now = tab.document.editorController?.place(),
                      now.topLine != tab.place.topLine || textView(tab.document).selectedRange() != tab.selection else { return nil }
                return "\(tab.place) -> \(now), \(tab.selection) -> \(textView(tab.document).selectedRange())"
            }.joined(separator: "; ")
        }
        func drawnIn(_ name: String) -> Bool { [one, two].allSatisfy { family($0, at: "holds") == name && family($0, at: "one") == name } }
        func listed() -> [String] { fontItem("System Sans")?.menu.items.map(\.title) ?? [] }
        func marked() -> [String] {
            guard let menu = fontItem("System Sans")?.menu else { return [] }
            menu.update()
            return menu.items.filter { $0.state == .on }.map(\.title)
        }

        await press(",", [.command])
        guard let opened = SettingsWindow.shown else { return check("font menu: ⌘, opens Settings", false) }
        let settings = opened.window
        await until(2) { settings.isKeyWindow }
        opened.selectedTabViewItemIndex = 0
        var panel: NSWindow? { settings.childWindows?.first { $0.isVisible } }
        func row() async -> String { await elements(in: settings).first { $0.name == "Font" && $0.role != "AXStaticText" }?.value ?? "none" }
        func rows() async -> [Element] { await elements(in: panel ?? settings).filter { $0.role == "AXButton" } }
        /// Opens it with a click on the row, and waits for its animation.
        func openMenu() async -> Bool {
            _ = await click("Font", in: settings)
            await until(3) { panel != nil }
            await pause(0.4)
            return panel != nil
        }

        // Opened.
        guard let button = await elements(in: settings).first(where: { $0.name == "Font" && $0.role != "AXStaticText" }) else {
            return check("font menu: Settings has a Font row", false)
        }
        let start = Date()
        await click(at: button.center, in: settings)
        await until(3) { panel != nil }
        let took = Date().timeIntervalSince(start)
        check("font menu: a click on the Font row opens it, without a wait", panel != nil && took < 0.5, String(format: "%.2f s", took))
        await until(5) { !FontFamilies.shared.all.isEmpty }
        await pause(0.4)
        let families = FontFamilies.shared.all.map(\.face.name), first = await rows()
        check("font menu: the system's four, then the Mac's families by name, and VoiceOver finds System Mono selected",
              first.map(\.name).starts(with: ["System Sans", "System Mono", "System Serif", "System Rounded"] + families.prefix(2))
                && first.filter(\.isSelected).map(\.name) == ["System Mono"], "\(first.map(\.name)) \(first.filter(\.isSelected).map(\.name))")
        check("font menu: no family the system hides, and none without Latin letters",
              families.contains("Georgia") && families.contains("Menlo") && !families.contains { $0.hasPrefix(".") }
                && !families.contains("Symbol") && !families.contains("Zapf Dingbats") && !families.contains("Webdings"), "\(families.count) families")

        // Typed in, without a click in the field.
        await type("GEORGI")
        var found = await rows().map(\.name)
        check("font menu: what is typed leaves the names that hold it, in any case", found == ["Georgia"], "\(found)")
        await press(.returnKey)
        await until(2) { panel == nil && Theme.face == .family("Georgia") }
        check("font menu: Return takes the first one, closes, and both tabs are in it at once", panel == nil && settings.isVisible && drawnIn("Georgia"),
              "\(Theme.face) open \(panel != nil)")
        check("font menu: code stays in System Mono", family(one, at: "code") == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).familyName)
        check("font menu: each tab keeps its place and its selection", still().isEmpty, still())
        var shown = await row()
        check("font menu: Settings and View > Font say Georgia, after the four",
              shown == "Georgia" && listed() == ["System Sans", "System Mono", "System Serif", "System Rounded", "Georgia", "", "More Fonts…"] && marked() == ["Georgia"],
              "\(shown) \(listed()) \(marked())")

        // The arrows, Esc, a click elsewhere.
        if await openMenu() {
            let seen = await rows()
            check("font menu: opened again, it shows the chosen font, selected", seen.first(where: \.isSelected)?.name == "Georgia", "\(seen.map(\.name))")
            let next = families.firstIndex(of: "Georgia").flatMap { families.indices.contains($0 + 1) ? families[$0 + 1] : nil } ?? ""
            for key in [Named.down, .down, .up] { await press(key) }
            await press(.returnKey)
            await until(2) { panel == nil }
            check("font menu: the arrows go from font to font, and Return takes the one they are on", Theme.face.name == next && panel == nil, "\(Theme.face.name), not \(next)")
        } else {
            check("font menu: it opens again", false)
        }
        let before = Theme.face
        if await openMenu() {
            await type("zzzz")
            await press(.returnKey)
            await pause(0.2)
            found = await elements(in: panel ?? settings).map(\.value)
            check("font menu: a name no font has says so, and Return takes nothing", panel != nil && Theme.face == before && found.contains("No font matches."), "\(found)")
            await press(.escape)
            await until(2) { panel == nil }
            check("font menu: Esc closes it, not Settings, and changes nothing", panel == nil && settings.isVisible && Theme.face == before)
        }
        if await openMenu() {
            await click(at: NSPoint(x: 30, y: 30), in: settings)
            await until(2) { panel == nil }
            check("font menu: a click elsewhere closes it too", panel == nil && settings.isVisible && Theme.face == before)
        }
        if await openMenu() {
            // Typed before the Mac's families are there, as on a first opening.
            FontFamilies.shared.forget()
            await type("courier new")
            let early = await rows().map(\.name)
            FontFamilies.shared.read()
            await until(5) { !FontFamilies.shared.all.isEmpty }
            await pause(0.2)
            await press(.returnKey)
            await until(2) { panel == nil }
            check("font menu: a name typed before the families are there is found as they come, and Return takes it",
                  early.isEmpty && panel == nil && Theme.face == .family("Courier New"), "\(early) \(Theme.face)")
        }
        if await openMenu(), let menu = panel {
            await type("serif")
            _ = await click("System Serif", in: menu)
            await until(2) { panel == nil }
            shown = await row()
            check("font menu: a click takes a font and closes", Theme.face == .serif && shown == "System Serif" && marked() == ["System Serif"]
                    && !listed().contains("Courier New"), "\(shown) \(marked())")
        }

        // View > Font > More Fonts…, from a window without Settings.
        settings.close()
        window.makeKeyAndOrderFront(nil)
        await drain()
        check("font menu: View > Font > More Fonts… can be chosen", await chooseFont("More Fonts…"))
        await until(3) { panel != nil }
        await pause(0.4)
        check("font menu: it opens Settings with the menu open", settings.isVisible && panel != nil && opened.selectedTabViewItemIndex == 0)
        await type("menlo")
        await press(.returnKey)
        await until(2) { panel == nil && Theme.face == .family("Menlo") }
        check("font menu: a mono family is the font of code too", drawnIn("Menlo") && family(one, at: "code") == "Menlo" && Theme.isMono)

        // The next launch, with that font and with one that has left the Mac.
        for (stored, drawn) in [("Menlo", "Menlo"), ("No Such Family", "System Mono")] {
            let suite = "com.clementrog.plain.check-\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else { continue }
            Fonts.store(.family(stored), in: defaults)
            defaults.synchronize()
            let said = await launched(with: suite)
            check("font menu: the next launch with \(stored) is in \(drawn)", said.hasPrefix("KEPT:") && said.hasSuffix(" \(drawn)"), said)
            defaults.removePersistentDomain(forName: suite)
        }

        check("font menu: View > Font > System Mono is back to the first look", await chooseFont("System Mono") && marked() == ["System Mono"]
                && listed() == ["System Sans", "System Mono", "System Serif", "System Rounded", "", "More Fonts…"], "\(listed())")
        settings.close()
        window.makeKeyAndOrderFront(nil)
        await drain()
        check("font menu: after all of them, each tab keeps its place and its selection", still().isEmpty, still())
        check("font menu: no text changed, and no tab is marked as edited", one.content.snapshot() == edited && two.content.snapshot() == text
                && !one.isDocumentEdited && !two.isDocumentEdited && two.undoManager?.canUndo != true)
        if await keysArrive(in: one, "font menu, at the end") {
            await press("z", [.command])
            check("font menu: ⌘Z takes back the letter typed before the first font, and nothing is left to undo",
                  one.content.snapshot() == text && one.undoManager?.canUndo != true)
        }
        check("font menu: a check run does not store the choice", UserDefaults.standard.string(forKey: Fonts.key) == kept)
    }
}
