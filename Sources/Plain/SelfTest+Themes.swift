import AppKit
import PlainKit

/// View > Appearance and View > Theme, and the same two in Settings: each colours every open tab at once and
/// changes nothing else, and a launch finds them again.
extension SelfTest {
    /// A menu of the View menu, as it is when it opens.
    private func viewMenu(_ title: String) -> NSMenu? {
        let view = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu
        guard let menu = view?.items.first(where: { $0.title == title })?.submenu else { return nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu
    }

    /// Chooses an item the way a click on it does: the menu validates it, then sends its action.
    func pick(_ item: String, in title: String) async -> Bool {
        guard let menu = viewMenu(title), let index = menu.items.firstIndex(where: { $0.title == item }), menu.items[index].isEnabled else {
            return false
        }
        menu.performActionForItem(at: index)
        await drain()
        return true
    }

    func marked(in title: String) -> [String] { viewMenu(title)?.items.filter { $0.state == .on }.map(\.title) ?? [] }

    /// The colour of a tab's page, from a picture of it: 0xRRGGBB.
    func page(_ document: Document) -> UInt32? {
        let view = editor(document)
        return color(of: view, in: NSRect(x: 3, y: view.bounds.midY, width: 2, height: 2))
    }

    /// The colour of a theme's page in such a picture, from a dab of it in the same window: a picture is in the colours
    /// of the screen, whose numbers are not the file's on every Mac.
    func page(of id: String, dark: Bool, in document: Document) -> UInt32? {
        final class Dab: NSView {
            var color = NSColor.clear
            override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
        }
        guard let side = side(id, dark: dark), let content = window(document)?.contentView else { return nil }
        let dab = Dab(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        dab.color = NSColor(side.page)
        content.addSubview(dab)
        defer { dab.removeFromSuperview() }
        return color(of: dab, in: dab.bounds)
    }

    private func side(_ id: String, dark: Bool) -> ThemeFile.Side? {
        (try? Data(contentsOf: Looks.url(of: id))).flatMap { try? ThemeFile($0) }?.side(dark: dark)
    }

    private func color(of view: NSView, in spot: NSRect) -> UInt32? {
        guard let image = view.bitmapImageRepForCachingDisplay(in: spot) else { return nil }
        view.cacheDisplay(in: spot, to: image)
        guard let color = image.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB) else { return nil }
        return [color.redComponent, color.greenComponent, color.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
    }

    /// What a launch takes from these settings: another Plain reads them, draws nothing, and says what it found.
    func launched(with suite: String, _ environment: [String: String] = [:]) async -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--check-themes", "--kept", suite]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return "did not start" }
        let data = await DispatchQueue.global().run { pipe.fileHandleForReading.readDataToEndOfFile() }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testThemes() async {
        let lines = (1...200).map { "Line \($0) holds a few words, `code` and [a link](https://e.com).\n" }.joined()
        let text = "# Themes\n\n- [x] Done\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n" + lines
        let firstURL = write("themes/first.md", text), secondURL = write("themes/second.md", text)
        guard let one = await open(firstURL), let two = await open(secondURL), let controller = one.editorController,
              let window = window(one) else { return check("themes: two files open", false) }
        let kept = (UserDefaults.standard.string(forKey: Looks.themeKey), UserDefaults.standard.string(forKey: Looks.appearanceKey))
        defer {
            SettingsWindow.shown?.window.close()
            Looks.choose(theme: "")
            Looks.choose(.automatic)
        }
        check("themes: a check run starts as the Mac is, in Plain's own colors",
              marked(in: "Appearance") == ["Automatic"] && marked(in: "Theme") == ["Plain"] && !window.titlebarAppearsTransparent,
              "\(marked(in: "Appearance")) \(marked(in: "Theme"))")
        check("themes: Light from View > Appearance", await pick("Light", in: "Appearance") && marked(in: "Appearance") == ["Light"])
        let (plainOne, plainTwo) = (page(one), page(two))

        // A letter typed in one tab, another place and selection in each.
        window.makeKeyAndOrderFront(nil)
        await drain()
        guard await keysArrive(in: one, "themes") else { return }
        textView(one).setSelectedRange(NSRange(location: index(of: "Line 50 holds", in: one), length: 0))
        await type("x")
        let edited = one.content.snapshot()
        let places = [(one, controller, 40, "Line 50 "), (two, two.editorController ?? controller, 90, "Line 95 ")].map { document, controller, top, words in
            controller.restore(EditorWindowController.Place(topLine: top, offset: 3, caretLine: 0, caretColumn: 0))
            textView(document).setSelectedRange(NSRange(location: index(of: words, in: document), length: 6))
            return (document: document, controller: controller, place: controller.place(), selection: textView(document).selectedRange())
        }
        await drain()
        func still() -> String {
            places.compactMap { tab in
                let (now, was) = (tab.controller.place(), tab.place)
                guard now.topLine != was.topLine || abs(now.offset - was.offset) > 0.5 || textView(tab.document).selectedRange() != tab.selection else { return nil }
                return "\(was) -> \(now), \(tab.selection) -> \(textView(tab.document).selectedRange())"
            }.joined(separator: "; ")
        }

        // From Settings, with the pointer.
        await press(",", [.command])
        guard let opened = SettingsWindow.shown else { return check("themes: ⌘, opens Settings", false) }
        let settings = opened.window
        await until(2) { settings.isKeyWindow }
        // It opens on the tab it was left on.
        opened.selectedTabViewItemIndex = 0
        func value(_ name: String) async -> String { await elements(in: settings).first { $0.name == name && $0.role != "AXStaticText" }?.value ?? "none" }
        // The Theme row opens a panel of tiles, in a window of its own.
        var panel: NSWindow? { settings.childWindows?.first { $0.isVisible } }
        _ = await click("Theme", in: settings)
        await until(3) { panel != nil }
        guard let tiles = panel else { return check("themes: a click on the Theme row opens the tiles", false) }
        await pause(0.4)
        func selected() async -> [String] { await elements(in: tiles).filter { $0.role == "AXButton" && $0.isSelected }.map(\.name) }
        let names = await elements(in: tiles).filter { $0.role == "AXButton" }.map(\.name)
        var said = await selected()
        check("themes: a click on the Theme row opens one tile per theme, and VoiceOver finds Plain selected",
              names == ["Plain", "Graphite", "Mineral", "Catppuccin", "Tokyo Night", "Gruvbox", "Rosé Pine", "New Theme…", "Add from File…", "Browse Themes"]
                && said == ["Plain"], "\(names) \(said)")
        _ = await click("Tokyo Night", in: tiles)
        await until(2) { Looks.theme == "tokyo-night" }
        said = await selected()
        check("themes: a click on a tile colors both tabs and the title row at once, and the tiles stay open",
              page(one) == page(of: "tokyo-night", dark: false, in: one) && page(two) == page(one) && page(one) != plainOne && window.titlebarAppearsTransparent
                && said == ["Tokyo Night"] && panel === tiles,
              "\(String(describing: page(one))) \(String(describing: page(two))) \(said) open \(panel === tiles)")
        var walked: [String] = []
        for key in [Named.right, .up, .left, .down] {
            await press(key)
            await pause(0.1)
            walked.append(Looks.theme)
        }
        check("themes: the arrows go from tile to tile", walked == ["gruvbox", "graphite", "", "tokyo-night"], "\(walked)")
        await press(.escape)
        await until(2) { panel == nil }
        check("themes: Esc closes the tiles, not Settings", panel == nil && settings.isVisible && Looks.theme == "tokyo-night")
        _ = await click("Theme", in: settings)
        await until(3) { panel != nil }
        let again = panel != nil
        await pause(0.4)
        await click(at: NSPoint(x: 30, y: 30), in: settings)
        await until(2) { panel == nil }
        check("themes: a click elsewhere closes them too", again && panel == nil && settings.isVisible, "opened \(again)")
        check("themes: View > Theme follows Settings", marked(in: "Theme") == ["Tokyo Night"], "\(marked(in: "Theme"))")
        let appearances = await choose("Dark", from: "Appearance", in: settings)
        await until(2) { Looks.appearance == .dark }
        await pause(0.2)
        check("themes: Settings offers Automatic, Light and Dark, and Dark is the theme's dark in both tabs",
              appearances == ["Automatic", "Light", "Dark"] && page(one) == page(of: "tokyo-night", dark: true, in: one) && page(two) == page(one)
                && marked(in: "Appearance") == ["Dark"], "\(appearances) \(String(describing: page(one)))")
        check("themes: Settings itself is dark, and keeps the Mac's look",
              settings.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua && !settings.titlebarAppearsTransparent)
        check("themes: from Settings, each tab keeps its place and its selection", still().isEmpty, still())

        // From the View menu.
        check("themes: View > Theme > Mineral can be chosen", await pick("Mineral", in: "Theme"))
        check("themes: View > Appearance > Light can be chosen", await pick("Light", in: "Appearance"))
        await pause(0.2)
        let shown = (await value("Theme"), await value("Appearance"))
        check("themes: both tabs follow the View menu, and Settings shows it", page(one) == page(of: "mineral", dark: false, in: one) && page(two) == page(one)
              && shown == ("Mineral", "Light"), "\(shown) \(String(describing: page(one)))")
        check("themes: from the View menu, each tab keeps its place and its selection", still().isEmpty, still())
        // The tab typed in was saved as Settings came to the front.
        check("themes: no text changed, no tab is marked as edited, and only the one typed in has something to undo",
              one.content.snapshot() == edited && two.content.snapshot() == text && !one.isDocumentEdited && !two.isDocumentEdited
                && one.undoManager?.canUndo == true && two.undoManager?.canUndo != true)

        // A tab opened now, and the next launch.
        if let three = await open(write("themes/third.md", "Third.\n")) {
            check("themes: a tab opened after the choice has its colors", page(three) == page(of: "mineral", dark: false, in: three), "\(String(describing: page(three)))")
        }
        _ = await pick("Dark", in: "Appearance")
        let suite = "com.clementrog.plain.check-\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite) {
            Looks.store(in: defaults)
            defaults.synchronize()
            let said = await launched(with: suite)
            check("themes: the next launch has the same theme and appearance", said == "KEPT: mineral dark \(side("mineral", dark: true)?.page.hex.dropFirst() ?? "") System Mono", said)
            defaults.removePersistentDomain(forName: suite)
        }

        // Back to Plain's own, as before.
        _ = await pick("Light", in: "Appearance")
        check("themes: View > Theme > Plain gives Plain's own colors back", await pick("Plain", in: "Theme")
              && page(one) == plainOne && page(two) == plainTwo && !window.titlebarAppearsTransparent, "\(String(describing: page(one)))")
        settings.close()
        window.makeKeyAndOrderFront(nil)
        await drain()
        check("themes: and the places still hold", still().isEmpty, still())
        if await keysArrive(in: one, "themes, at the end") {
            await press("z", [.command])
            check("themes: ⌘Z takes back the letter typed before the first theme, and nothing is left to undo",
                  one.content.snapshot() == text && one.undoManager?.canUndo != true)
        }
        check("themes: a check run does not store the choice", kept == (UserDefaults.standard.string(forKey: Looks.themeKey),
                                                                        UserDefaults.standard.string(forKey: Looks.appearanceKey)))
    }
}
