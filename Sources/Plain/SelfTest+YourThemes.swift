import AppKit
import PlainKit

/// A theme made in the window of New Theme…, edited, sent and deleted from Settings, and one someone sent, as a file
/// and as a link. Clicks and keys, in a temp folder in place of yours.
extension SelfTest {
    func testYourThemes() async {
        let folder = Looks.ownFolder
        guard folder.path.hasPrefix(FileManager.default.temporaryDirectory.path) else { return check("your themes: in a temp folder", false, folder.path) }
        func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func file(_ name: String) -> URL { folder.appendingPathComponent(name + ".plaintheme") }
        func read(_ name: String) -> ThemeFile? { (try? Data(contentsOf: file(name))).flatMap { try? ThemeFile($0) } }

        let text = "# Yours\n\nOne [link](https://e.com) and `code`.\n"
        guard let one = await open(write("yours/first.md", text)), let two = await open(write("yours/second.md", text)) else {
            return check("your themes: two files open", false)
        }
        let (externally, inFinder, share, discard, chooseFile) = (LinkOpener.openExternally, LinkOpener.showInFinder, YourTheme.share, OwnThemes.discard, ThemeAdding.chooseFile)
        var (opened, shownInFinder, shared, thrown): ([URL], [URL], [URL], [URL]) = ([], [], [], [])
        LinkOpener.openExternally = { opened.append($0) }
        LinkOpener.showInFinder = { shownInFinder.append($0) }
        YourTheme.share = { file, view in if view.window != nil { shared.append(file) } }
        OwnThemes.discard = { file in
            thrown.append(file)
            try FileManager.default.removeItem(at: file)
        }
        defer {
            (LinkOpener.openExternally, LinkOpener.showInFinder, YourTheme.share, OwnThemes.discard, ThemeAdding.chooseFile) = (externally, inFinder, share, discard, chooseFile)
            ThemeEditor.open.forEach { $0.window.close() }
            ThemeDialog.shown.forEach { $0.window.close() }
            SettingsWindow.shown?.window.close()
            Looks.choose(theme: "")
            Looks.choose(.automatic)
            Fonts.choose(.mono)
        }
        Looks.choose(.light)
        check("your themes: none at first", Looks.themes.count == 7 && files().isEmpty, "\(Looks.themes.map(\.name))")

        // MARK: New Theme…
        await press(",", [.command])
        guard let settings = SettingsWindow.shown?.window else { return check("your themes: ⌘, opens Settings", false) }
        await until(2) { settings.isKeyWindow }
        SettingsWindow.shown?.selectedTabViewItemIndex = 0
        var panel: NSWindow? { settings.childWindows?.first { $0.isVisible } }
        /// Opens the panel of this button, then clicks this one in it.
        func clickItem(_ item: String, under button: String) async -> Bool {
            settings.makeKeyAndOrderFront(nil)
            await drain()
            guard await click(button, in: settings) else { return false }
            await until(3) { panel != nil }
            await pause(0.5)
            guard let panel, await click(item, in: panel) else { return false }
            return await until(3) { !panel.isVisible }
        }
        func editor() async -> ThemeEditor? {
            await until(3) { ThemeEditor.open.first?.window.isKeyWindow == true }
            await pause(0.3)
            return ThemeEditor.open.first
        }
        /// Clicks in the field of a colour's code and types another over it.
        func set(_ name: String, _ code: String, in editor: ThemeEditor) async {
            _ = await click("\(name) code", in: editor.window)
            await press("a", [.command])
            await type(code)
        }
        let hasMore = await elements(in: settings).contains { $0.name.hasPrefix("More for") }
        check("your themes: Plain has no …", !hasMore)
        guard await clickItem("New Theme…", under: "Theme"), let new = await editor() else { return check("your themes: New Theme… opens its window", false) }
        check("your themes: New Theme… closes the tiles and opens its window, with Plain's own colors and no name",
              panel == nil && new.window.title == "New Theme" && new.draft.name.isEmpty && new.draft.font == nil
                && new.draft.color("page", dark: false).hex == "#FFFFFF", "\(new.draft.name) \(new.draft.color("page", dark: false).hex)")
        await press(.returnKey)
        await pause(0.2)
        check("your themes: nothing is saved without a name", new.window.isVisible && files().isEmpty)
        await type("Seaside")
        await until(2) { new.draft.name == "Seaside" }
        await set("Page", "#F4F7F8", in: new)
        await set("Links", "0b6e8a", in: new)
        check("your themes: a code is taken as it is typed, with or without the #", new.draft.color("page", dark: false).hex == "#F4F7F8"
              && new.draft.color("accent", dark: false).hex == "#0B6E8A", "\(new.draft.color("page", dark: false).hex) \(new.draft.color("accent", dark: false).hex)")
        await press(.returnKey)
        await pause(0.2)
        check("your themes: Return in a code does not save", new.window.isVisible && files().isEmpty)
        await set("Text", "#16", in: new)
        _ = await click("Dark", in: new.window)
        await pause(0.2)
        await set("Page", "#0F2129", in: new)
        check("your themes: Light and Dark have each their own, and a code half typed changes nothing",
              new.draft.color("page", dark: true).hex == "#0F2129" && new.draft.color("page", dark: false).hex == "#F4F7F8"
                && new.draft.color("text", dark: false).hex == "#000000", "\(new.draft.color("page", dark: true).hex) \(new.draft.color("text", dark: false).hex)")
        // The color well, with the Mac's own panel.
        if let well = await elements(in: new.window).first(where: { $0.role == "AXColorWell" && $0.name == "Added" }) {
            await click(at: well.center, in: new.window)
            await until(3) { NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible }
            NSColorPanel.shared.color = NSColor(srgbRed: 0x2E / 255, green: 0x9E / 255, blue: 0x6B / 255, alpha: 1)
            await until(2) { new.draft.color("added", dark: true).hex == "#2E9E6B" }
        }
        check("your themes: a color well gives its color", new.draft.color("added", dark: true).hex == "#2E9E6B", new.draft.color("added", dark: true).hex)
        new.window.makeKeyAndOrderFront(nil)
        let (light, dark) = (new.draft.side(dark: false), new.draft.side(dark: true))
        _ = await click("Save", in: new.window)
        await until(3) { ThemeEditor.open.isEmpty }
        await pause(0.2)
        let made = read("Seaside")
        check("your themes: Save writes the file, as the window had it", files() == ["Seaside.plaintheme"] && made?.name == "Seaside" && made?.light == light && made?.dark == dark,
              "\(files())")
        check("your themes: and picks it, in both tabs", Looks.theme == "yours/Seaside" && page(one) == page(of: "yours/Seaside", dark: false, in: one)
              && page(two) == page(one) && !(NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible), "\(Looks.theme) \(String(describing: page(one)))")
        check("your themes: View > Theme lists it last, and marks it", marked(in: "Theme") == ["Seaside"] && Looks.themes.last?.name == "Seaside", "\(marked(in: "Theme"))")
        check("your themes: no text changed", one.content.snapshot() == text && two.content.snapshot() == text && !one.isDocumentEdited && one.undoManager?.canUndo != true)

        // MARK: Edit…
        // By hand, with a key Plain does not know.
        if var top = try? ThemeFile.top(of: Data(contentsOf: file("Seaside"))) {
            top["glow"] = 7
            try? ThemeFile.data(of: top).write(to: file("Seaside"))
        }
        let before = try? Data(contentsOf: file("Seaside"))
        guard await clickItem("Edit…", under: "More for Seaside"), let edit = await editor() else { return check("your themes: Edit… opens its window", false) }
        check("your themes: Edit… shows the file", edit.window.title == "Edit Theme" && edit.draft.name == "Seaside" && edit.draft.color("page", dark: true).hex == "#0F2129")
        await set("Page", "#FFF0E0", in: edit)
        await press(.escape)
        await until(2) { ThemeEditor.open.isEmpty }
        check("your themes: Esc changes nothing", ThemeEditor.open.isEmpty && (try? Data(contentsOf: file("Seaside"))) == before
              && page(one) == page(of: "yours/Seaside", dark: false, in: one))
        guard await clickItem("Edit…", under: "More for Seaside"), let edit = await editor() else { return check("your themes: Edit… opens it again", false) }
        await set("Page", "#FFF0E0", in: edit)
        _ = await click("Made by", in: edit.window)
        await type("Ada")
        _ = await click("Font", in: edit.window)
        await until(3) { edit.window.childWindows?.contains { $0.isVisible } == true }
        await pause(0.4)
        let offered = await elements(in: edit.window.childWindows?.first { $0.isVisible } ?? edit.window).filter { $0.role == "AXButton" }
        await type("serif")
        await press(.returnKey)
        await until(2) { edit.draft.font != nil }
        check("your themes: the font is found by typing, None is first and chosen", edit.draft.font == "System Serif" && offered.first?.name == "None" && offered.first?.isSelected == true,
              "\(edit.draft.font ?? "none") \(offered.prefix(3).map(\.name))")
        edit.window.makeKeyAndOrderFront(nil)
        await pause(0.3)
        _ = await click("Save", in: edit.window)
        await until(3) { ThemeEditor.open.isEmpty }
        await pause(0.2)
        let top = (try? Data(contentsOf: file("Seaside"))).flatMap { try? ThemeFile.top(of: $0) }
        check("your themes: an edit is in the file, and the key Plain does not know stays", files() == ["Seaside.plaintheme"] && read("Seaside")?.author == "Ada"
              && top?["glow"] as? Int == 7 && read("Seaside")?.dark == dark && read("Seaside")?.light?.page.hex == "#FFF0E0", "\(files()) \(top ?? [:])")
        check("your themes: and in both tabs, with the font", page(one) == page(of: "yours/Seaside", dark: false, in: one) && page(two) == page(one) && Theme.face == .serif, "\(Theme.face)")

        // MARK: The font
        check("your themes: View > Font > System Rounded wins over it", await chooseFont("System Rounded") && Theme.face == .rounded)
        if await clickItem("Edit…", under: "More for Seaside"), let edit = await editor() {
            await set("Links", "#0A6A86", in: edit)
            _ = await click("Save", in: edit.window)
            await until(3) { ThemeEditor.open.isEmpty }
        }
        check("your themes: it still does after a color of the theme is edited", read("Seaside")?.light?.accent.hex == "#0A6A86" && Theme.face == .rounded, "\(Theme.face)")
        _ = await pick("Mineral", in: "Theme")
        let onMineral = Theme.face
        _ = await pick("Seaside", in: "Theme")
        check("your themes: a theme without a font leaves yours, and this one brings its own back", onMineral == .rounded && Theme.face == .serif, "\(onMineral) \(Theme.face)")
        let suite = "com.clementrog.plain.check-\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: suite) {
            Looks.store(in: defaults)
            Fonts.store(Fonts.choice.yours, in: defaults)
            defaults.synchronize()
            let said = await launched(with: suite, ["PLAIN_THEMES": folder.path])
            check("your themes: the next launch has it, with its font", said == "KEPT: yours/Seaside light FFF0E0 System Serif", said)
            defaults.set(true, forKey: Fonts.overThemeKey)
            defaults.synchronize()
            let over = await launched(with: suite, ["PLAIN_THEMES": folder.path])
            check("your themes: and your font when you picked one over it", over == "KEPT: yours/Seaside light FFF0E0 System Rounded", over)
            defaults.removePersistentDomain(forName: suite)
        }

        // MARK: One that someone sent
        /// The title of the dialog that is open, and the words in it.
        func dialog(_ url: URL) async -> (title: String, words: [String])? {
            // A file comes this way from Finder, a link the other.
            if url.isFileURL { appDelegate.open(url) } else { appDelegate.application(NSApp, open: [url]) }
            await until(3) { ThemeDialog.shown.first?.window.isKeyWindow == true }
            await pause(0.3)
            guard let window = ThemeDialog.shown.first?.window else { return nil }
            return (window.title, await elements(in: window).map { $0.value.isEmpty ? $0.name : $0.value })
        }
        func answer(_ button: String) async -> Bool {
            guard let window = ThemeDialog.shown.first?.window, await click(button, in: window) else { return false }
            await until(3) { !window.isVisible }
            await pause(0.3)
            return true
        }
        let moss = write("yours/moss.plaintheme", Array(Tour.made("Moss", by: "Bea")))
        let asked = await dialog(moss)
        check("your themes: a file asks first, with its maker", asked?.title == "Add the theme Moss?" && asked?.words.contains("Made by Bea") == true && files() == ["Seaside.plaintheme"], "\(String(describing: asked))")
        await press(.escape)
        await until(2) { ThemeDialog.shown.isEmpty }
        check("your themes: Esc adds nothing", ThemeDialog.shown.isEmpty && files() == ["Seaside.plaintheme"] && Looks.theme == "yours/Seaside")
        _ = await dialog(moss)
        check("your themes: Add keeps it as it came, and picks it", await answer("Add") && (try? Data(contentsOf: file("Moss"))) == (try? Data(contentsOf: moss))
              && Looks.theme == "yours/Moss" && page(one) == page(of: "yours/Moss", dark: false, in: one), "\(files()) \(Looks.theme)")
        check("your themes: without a font, yours is back", Theme.face == .rounded, "\(Theme.face)")

        let broken = write("yours/broken.plaintheme", ##"{"name": "Reef", "dark": {"page": "#000000", "accent": "#FFFFFF"}}"##)
        let refused = await dialog(broken)
        check("your themes: a broken file says what is wrong", refused?.title == "Reef can’t be added" && refused?.words.contains("Its dark side has no text color.") == true, "\(String(describing: refused))")
        let hasClosed = await answer("OK")
        check("your themes: and is not kept", hasClosed && files() == ["Moss.plaintheme", "Seaside.plaintheme"] && Looks.theme == "yours/Moss", "\(files())")
        let noTheme = await dialog(write("yours/no-theme.plaintheme", "nothing"))
        check("your themes: so does one that is no theme", noTheme?.title == "This theme can’t be added", "\(String(describing: noTheme))")
        await press(.returnKey)
        await until(2) { ThemeDialog.shown.isEmpty }

        // A link holds the file.
        let second = Tour.made("Moss", by: "Cleo", font: "Georgia")
        let linked = await dialog(ThemeFile.link(to: second) ?? moss)
        check("your themes: a link with a name you have asks to replace", linked?.title == "Replace your theme Moss?" && linked?.words.contains("Made by Cleo") == true, "\(String(describing: linked))")
        check("your themes: Replace writes over it", await answer("Replace") && files() == ["Moss.plaintheme", "Seaside.plaintheme"] && (try? Data(contentsOf: file("Moss"))) == second
              && Theme.face == .family("Georgia"), "\(files()) \(Theme.face)")
        let tabs = NSDocumentController.shared.documents.count
        for other in ["plainmac://open?file=e30", "plainmac://theme", "plainmac:theme"] {
            if let url = URL(string: other) { appDelegate.application(NSApp, open: [url]) }
        }
        await pause(0.4)
        check("your themes: another link does nothing", ThemeDialog.shown.isEmpty && NSDocumentController.shared.documents.count == tabs, "\(NSDocumentController.shared.documents.count) tabs")

        // Two at once are asked about one after the other. The name of a theme of the app gets a number.
        appDelegate.application(NSApp, open: [write("yours/mineral.plaintheme", Array(Tour.made("Mineral"))), write("yours/dune.plaintheme", Array(Tour.made("Dune")))])
        await until(3) { ThemeDialog.shown.first?.window.isKeyWindow == true }
        await pause(0.3)
        let first = ThemeDialog.shown.map(\.window.title)
        _ = await answer("Add")
        await until(3) { ThemeDialog.shown.first?.window.isKeyWindow == true }
        await pause(0.3)
        let then = ThemeDialog.shown.map(\.window.title)
        _ = await answer("Cancel")
        check("your themes: two files are asked about in turn, and Mineral is added as Mineral 2", first == ["Add the theme Mineral 2?"] && then == ["Add the theme Dune?"]
              && files() == ["Mineral 2.plaintheme", "Moss.plaintheme", "Seaside.plaintheme"] && Looks.theme == "yours/Mineral 2", "\(first) \(then) \(files())")

        // Add from File…, with the file the Mac's panel would give.
        ThemeAdding.chooseFile = { _, chosen in chosen(moss) }
        let fromFile = await clickItem("Add from File…", under: "Theme")
        await until(3) { ThemeDialog.shown.first?.window.isKeyWindow == true }
        check("your themes: Add from File… asks the same", fromFile && ThemeDialog.shown.first?.window.title == "Replace your theme Moss?", "\(fromFile) \(ThemeDialog.shown.map(\.window.title))")
        await press(.escape)
        await until(2) { ThemeDialog.shown.isEmpty }

        // MARK: What … does
        check("your themes: Share… gives the file to the Mac's menu", await clickItem("Share…", under: "More for Mineral 2") && shared == [file("Mineral 2")], "\(shared)")
        check("your themes: Show in Finder shows it", await clickItem("Show in Finder", under: "More for Mineral 2") && shownInFinder == [file("Mineral 2")], "\(shownInFinder)")
        let submits = await clickItem("Submit to plainmac.com…", under: "More for Mineral 2")
        await until(2) { !opened.isEmpty }
        let query = opened.first.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        func item(_ name: String) -> String? { query.first { $0.name == name }?.value }
        check("your themes: Submit opens the form, filled in", submits && opened.first?.absoluteString.hasPrefix("https://github.com/clementrog/plain/issues/new?") == true
              && item("template") == "theme.yml" && item("title") == "Theme: Mineral 2" && item("theme").map { Data($0.utf8) } == (try? Data(contentsOf: file("Mineral 2"))), "\(opened)")
        opened = []
        check("your themes: Browse Themes opens the page", await clickItem("Browse Themes", under: "Theme") && opened == [YourTheme.website], "\(opened)")
        let deletes = await clickItem("Delete", under: "More for Mineral 2")
        await until(2) { Looks.theme.isEmpty }
        check("your themes: Delete puts the file in the Trash and goes back to Plain", deletes && thrown == [file("Mineral 2")] && Looks.theme.isEmpty && marked(in: "Theme") == ["Plain"]
              && !Looks.themes.contains { $0.name == "Mineral 2" } && PlainEditorView.theme == nil, "\(thrown) \(Looks.theme)")

        // Gone in Finder while it is on.
        _ = await pick("Seaside", in: "Theme")
        try? FileManager.default.removeItem(at: file("Seaside"))
        settings.orderOut(nil)
        await press(",", [.command])
        await until(2) { Looks.theme.isEmpty }
        check("your themes: one deleted in Finder is off once Settings is in front", Looks.theme.isEmpty && PlainEditorView.theme == nil && !marked(in: "Theme").contains("Seaside"), Looks.theme)
        check("your themes: a key with ⌘ does not read the folder", !NSApp.mainMenu!.items.flatMap { $0.submenu?.items ?? [] }.compactMap(\.submenu)
            .filter { ["Font", "Theme"].contains($0.title) }.contains { $0.delegate?.responds(to: #selector(NSMenuDelegate.menuHasKeyEquivalent(_:for:target:action:))) != true })
    }
}

// MARK: - What is open while the theme changes

extension SelfTest {
    /// The @ list, and the carets of a note and of ⌘K: they have the theme's colours, and change with it.
    func testThemeUnderOpenLists() async {
        write("open-lists/other.md", "# Other\n")
        guard let document = await open(write("open-lists/plan.md", "Call Rosa.\n\nOne more line.\n")) else { return check("themes, lists: opens", false) }
        defer { Looks.choose(theme: "") }
        Looks.choose(.light)
        let accent = (try? ThemeFile.data(at: Looks.url(of: "mineral"))).flatMap { try? ThemeFile($0) }?.light?.accent.hex
        func caret(_ view: NSTextView?) -> String? {
            guard let view else { return nil }
            var hex: String?
            view.effectiveAppearance.performAsCurrentDrawingAppearance { hex = ThemeFile.Color(view.insertionPointColor)?.hex }
            return hex
        }

        textView(document).setSelectedRange(NSRange(location: 9, length: 0))
        await type(" @")
        await until(3) { self.editor(document).mention?.paths.isEmpty == false }
        let list = editor(document).mention?.list.panel
        func isClear() -> Bool? { list?.contentView.flatMap { Self.descendants(of: $0).first { $0 is NSVisualEffectView }?.isHidden == false } }
        let before = isClear()
        Looks.choose(theme: "mineral")
        let themed = isClear()
        Looks.choose(theme: "")
        check("themes, lists: the @ list takes the theme's background while it is open, and gives it back", list?.isVisible == true && before == true && themed == false && isClear() == true,
              "\(String(describing: before)) \(String(describing: themed)) \(String(describing: isClear()))")
        await press(.escape)

        Looks.choose(theme: "mineral")
        await press("k", [.command])
        await until(2) { Commands.shown?.isShown == true }
        let inPalette = caret(Commands.shown?.field.currentEditor() as? NSTextView)
        await press(.escape)
        await until(2) { Commands.shown?.isShown != true }
        textView(document).setSelectedRange(NSRange(location: 0, length: 4))
        await press("m", [.command, .option])
        await until(2) { Notes.field?.isShown == true }
        let inNote = caret((Notes.field?.contentViewController as? Notes.Field)?.input)
        await press(.escape)
        await until(2) { Notes.field?.isShown != true }
        check("themes, lists: the carets of ⌘K and of a note are in the theme's color", accent != nil && inPalette == accent && inNote == accent,
              "\(accent ?? "none") \(inPalette ?? "none") \(inNote ?? "none")")
        document.updateChangeCount(.changeCleared)
    }
}
