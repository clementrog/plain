import AppKit
import PlainKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    /// Set by `--selftest`: the groups to run, empty for all of them.
    var selfTestGroups: [String]?
    private var selfTest: SelfTest?
    /// Set by `--bench`: the largest file and a 30 KB file.
    var benchFiles: [String]?
    private var bench: Bench?
    /// Set by `--tour`: the folder for the pictures and the sample file.
    var tourArguments: [String]?
    private var tour: Tour?
    /// The recorder started by `--film` once the app can take keys.
    var film: Film?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Tabs of the last session are not reopened.
        // No View > Enter Full Screen: Plain's tabs are windows of their own, see Tabs.swift.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false, "NSFullScreenMenuItemEverywhere": false])
        // Before any tab opens. A check run starts in System Mono, whatever was chosen.
        if !Checks.running {
            Theme.use(size: Fonts.storedSize(in: .standard))
            MainActor.assumeIsolated { Looks.restore(from: .standard) }
            Fonts.restore(from: .standard)
            // View > Show Contents, off until the user turns it on. A check run starts without it.
            PlainEditorView.showsContents = UserDefaults.standard.bool(forKey: Fonts.contentsKey)
        }
        Notes.restoreMargin(from: Checks.running ? nil : .standard)
        PlainEditorView.onContentsShownChange = { shown in
            if !Checks.running { UserDefaults.standard.set(shown, forKey: Fonts.contentsKey) }
            SettingsWindow.lookChanged()
        }
        Notes.onMarginChange = { SettingsWindow.lookChanged() }
        // Plain draws its own tabs: no Show Tab Bar, no Merge All Windows from the system.
        NSWindow.allowsAutomaticWindowTabbing = false
        // `@` lists the files of this window's tabs first, in their order.
        Mention.tabOrder = { window in MainActor.assumeIsolated { Tabs.windows(of: window) } }
        NSApp.mainMenu = buildMenu()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleTabKey(event) == true ? nil : event
        }
        // A double-click on the tab's title renames the file. See Rename.swift.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { Rename.takeDoubleClick(event) } ? nil : event
        }
        Wait.listen()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let groups = selfTestGroups {
            selfTest = SelfTest(only: groups)
            selfTest?.start()
        }
        if let files = benchFiles {
            bench = Bench(files: files)
            bench?.start()
        }
        if let arguments = tourArguments {
            tour = Tour(arguments: arguments)
            tour?.start()
        }
        film?.start()
        // After an update of Plain, the iPhone gets its bridge too.
        if !Checks.running { PhoneBridge.queue.async(qos: .utility) { PhoneBridge.update() } }
    }

    /// Set by the checks only: told of a quit nothing holds back any more, which then does not happen.
    var onQuit: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let onQuit else { return .terminateNow }
        onQuit()
        return .terminateCancel
    }

    /// Quitting counts as seen, as closing the tab does: the text on disk at that moment.
    func applicationWillTerminate(_ notification: Notification) {
        for case let document as Document in NSDocumentController.shared.documents { document.noteSeenOnDisk() }
        SeenStore.flush()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { benchFiles == nil }

    /// The first time Plain starts with no file, the Welcome tab opens in place of an empty one.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if !Checks.running, Welcome.showIfFirstTime(in: .standard) { return true }
        return (try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true)) != nil
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where !MainActor.assumeIsolated({ ThemeAdding.takes(url) }) { open(url) }
        NSApp.activate()
    }

    /// The one way a file gets opened from outside: `open -a`, Finder, a drop on the icon, a link.
    /// A link with a line (`plan.md:42`) puts that line at the top, with the caret at its start.
    func open(_ url: URL, line: Int? = nil) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            if let error { NSDocumentController.shared.presentError(error) }
            guard let line, let controller = document?.windowControllers.first as? EditorWindowController else { return }
            // After the tab has joined the window and taken its size: the width sets where lines wrap.
            DispatchQueue.main.async {
                let view = controller.textView
                view.goToLine(at: EditorTextView.start(ofLine: line, in: view.string as NSString))
            }
        }
    }

    // MARK: Tabs

    private func selectTab(_ pick: (_ current: Int, _ count: Int) -> Int?) {
        MainActor.assumeIsolated { pickTab(pick) }
    }

    @MainActor private func pickTab(_ pick: (_ current: Int, _ count: Int) -> Int?) {
        guard let window = NSApp.mainWindow as? TabWindow, window.attachedSheet == nil,
              let group = Tabs.group(of: window), group.windows.count > 1,
              let current = group.windows.firstIndex(of: window),
              let target = pick(current, group.windows.count), group.windows.indices.contains(target), target != current
        else { return }
        group.select(group.windows[target])
    }

    @objc func showNextTab(_ sender: Any?) { selectTab { ($0 + 1) % $1 } }
    @objc func showPreviousTab(_ sender: Any?) { selectTab { ($0 + $1 - 1) % $1 } }

    /// The digit keys of the top row, by position, so ⌘1 is the same key on every keyboard layout.
    private static let digitKeyCodes: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// ⌥⌘0 to ⌥⌘6, ⇧⌘7, ⇧⌘8 and ⇧⌘9, read from the key's place like ⌘1, so they are the same keys
    /// on a French keyboard, where the digits need ⇧. Only in a text view.
    private func handleFormatKey(_ event: NSEvent, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let digit = Self.digitKeyCodes[event.keyCode],
              let view = NSApp.keyWindow?.firstResponder as? EditorTextView else { return false }
        let command: FormatEdit.Command?
        if modifiers == [.command, .option], digit <= 6 {
            command = digit == 0 ? .body : FormatEdit.Command(rawValue: FormatEdit.Command.heading1.rawValue + digit - 1)
        } else if modifiers == [.command, .shift], digit >= 7 {
            command = digit == 7 ? .numberedList : digit == 8 ? .bulletList : .quote
        } else {
            command = nil
        }
        guard let command else { return false }
        view.run(command)
        return true
    }

    /// ⌘+ and ⌘= make the text bigger, ⌘- smaller, ⌘0 back to Actual Size, read from the character
    /// the key types, so they are the same on a French keyboard. ⌘0 is also the key
    /// with 0 on it, whose character there is à.
    private func handleSizeKey(_ event: NSEvent, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers == [.command] || modifiers == [.command, .shift] else { return false }
        switch event.charactersIgnoringModifiers {
        case "+", "=": biggerText(nil)
        case "-": smallerText(nil)
        case "0": actualSizeText(nil)
        default:
            guard modifiers == [.command], event.keyCode == 29 else { return false }
            actualSizeText(nil)
        }
        return true
    }

    /// ⌃Tab and ⌃⇧Tab go to the next and previous tab. ⌘1 to ⌘8 pick a tab, ⌘9 picks the last one.
    /// These are read from the key itself, before menus and the text view see the event: a menu
    /// cannot hold Tab as a shortcut, and a digit shortcut would depend on the keyboard layout.
    private func handleTabKey(_ event: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 48, modifiers == [.control] {
            showNextTab(nil)
            return true
        }
        if event.keyCode == 48, modifiers == [.control, .shift] {
            showPreviousTab(nil)
            return true
        }
        if handleFormatKey(event, modifiers) { return true }
        if handleSizeKey(event, modifiers) { return true }
        if modifiers == [.command], let number = Self.digitKeyCodes[event.keyCode], number > 0 {
            selectTab { _, count in number == 9 ? count - 1 : number - 1 }
            return true
        }
        return false
    }

    /// Help > Keyboard Shortcuts: the list, under the "?" of the window in front.
    @MainActor @objc func showShortcuts(_ sender: Any?) {
        let controller = (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? EditorWindowController
        Shortcuts.toggle(from: controller?.helpButton)
    }

    // MARK: About and feedback

    /// About Plain: the version with the commit it was built from, and the licenses.
    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.version: About.build, .credits: About.credits])
    }

    /// Plain > Add Plain to Rex, or Remove Plain from Rex once it is there. Nil without Rex: no such command.
    static var rexTitle: String? {
        Rex.executable() == nil ? nil : RexPlugin.isAdded ? "Remove Plain from Rex" : "Add Plain to Rex"
    }

    /// Does what the command says, then says how it went.
    static func changeRex() {
        let removing = RexPlugin.isAdded
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = removing ? RexPlugin.remove() : RexPlugin.add()
            DispatchQueue.main.async {
                let alert = NSAlert()
                (alert.messageText, alert.informativeText) = (answer.title, answer.words)
                alert.runModal()
            }
        }
    }

    @objc func changeRex(_ sender: Any?) { Self.changeRex() }

    /// Plain > Settings… (⌘,). See SettingsWindow.swift.
    @MainActor @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }

    /// Help > Welcome to Plain.
    @objc func showWelcome(_ sender: Any?) { Welcome.show() }

    /// Help > Send Feedback…: a new issue in Plain's public repository, in the browser.
    @objc func sendFeedback(_ sender: Any?) { LinkOpener.openExternally(About.feedbackURL) }

    // MARK: Font

    @objc func chooseFont(_ sender: NSMenuItem) {
        guard let face = (sender.representedObject as? String).map(Theme.Face.init(rawValue:)) else { return }
        Fonts.choose(face)
    }

    @MainActor @objc func showFonts(_ sender: Any?) { SettingsWindow.showFonts() }

    /// View > Bigger, Smaller, Actual Size.
    @objc func biggerText(_ sender: Any?) { resizeText(Fonts.size(1)) }
    @objc func smallerText(_ sender: Any?) { resizeText(Fonts.size(-1)) }
    @objc func actualSizeText(_ sender: Any?) { resizeText(Theme.actualSize) }

    private func resizeText(_ size: CGFloat?) {
        guard let size else { return NSSound.beep() }
        Fonts.resize(to: size)
    }

    // MARK: Appearance and theme

    @MainActor @objc func chooseAppearance(_ sender: NSMenuItem) {
        guard let appearance = (sender.representedObject as? String).flatMap(Looks.Appearance.init) else { return }
        Looks.choose(appearance)
    }

    @MainActor @objc func chooseTheme(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Looks.choose(theme: id)
    }

    /// View > Font lists the system's four, and the chosen one when it is another. View > Theme reads yours each
    /// time it opens, and the others the first time: no theme file is read at launch but the one chosen.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Font" {
            let faces = Fonts.system + (Fonts.system.contains(Theme.face) ? [] : [Theme.face])
            menu.items = faces.map { face in
                let item = NSMenuItem(title: face.name, action: #selector(chooseFont(_:)), keyEquivalent: "")
                item.representedObject = face.rawValue
                return item
            } + [.separator(), NSMenuItem(title: "More Fonts…", action: #selector(showFonts(_:)), keyEquivalent: "")]
            for item in menu.items { item.target = self }
            return
        }
        MainActor.assumeIsolated {
            Looks.readOwn()
            menu.items = Looks.themes.map { id, name, _ in
                let item = NSMenuItem(title: name, action: #selector(chooseTheme(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                return item
            }
        }
    }

    /// Neither has a key. Without this answer, AppKit fills both at every key pressed with ⌘.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    /// View > Show Contents and Show Notes in Margin are for every tab: here when no text takes them, as with Settings in front.
    @MainActor @objc func toggleContents(_ sender: Any?) { PlainEditorView.toggleContents() }
    @MainActor @objc func toggleNotesMargin(_ sender: Any?) { Notes.toggleMargin() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if MainActor.assumeIsolated({ EditorTextView.showsState(in: item) }) { return true }
        if item.action == #selector(chooseFont(_:)) {
            item.state = item.representedObject as? String == Theme.face.rawValue ? .on : .off
        }
        if item.action == #selector(chooseAppearance(_:)) {
            item.state = item.representedObject as? String == MainActor.assumeIsolated({ Looks.appearance.rawValue }) ? .on : .off
        }
        if item.action == #selector(chooseTheme(_:)) {
            item.state = item.representedObject as? String == MainActor.assumeIsolated({ Looks.theme }) ? .on : .off
        }
        if item.action == #selector(changeRex(_:)) {
            item.title = Self.rexTitle ?? item.title
            item.isHidden = Self.rexTitle == nil
        }
        if item.action == #selector(biggerText(_:)) { return Fonts.size(1) != nil }
        if item.action == #selector(smallerText(_:)) { return Fonts.size(-1) != nil }
        return true
    }

    // MARK: Menu

    func buildMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            main.addItem(item)
            return submenu
        }
        @discardableResult
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ modifiers: NSEvent.ModifierFlags = [.command], tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = tag
            menu.addItem(item)
            return item
        }
        let app = menu("Plain")
        add(app, "About Plain", #selector(showAbout(_:))).target = self
        app.addItem(.separator())
        add(app, SettingsWindow.command, #selector(showSettings(_:)), ",").target = self
        // Its title and whether it shows: see `validateMenuItem`.
        add(app, "Add Plain to Rex", #selector(changeRex(_:))).target = self
        app.addItem(.separator())
        add(app, "Hide Plain", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit Plain", #selector(NSApplication.terminate(_:)), "q")

        let file = menu("File")
        add(file, "New", #selector(NSDocumentController.newDocument(_:)), "n")
        add(file, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        add(file, "Save", #selector(NSDocument.save(_:)), "s")
        add(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        add(file, "Save All", #selector(NSDocumentController.saveAllDocuments(_:)), "s", [.command, .option])
        // The file on disk, in its folder, from a field under the tab's title. See Rename.swift.
        add(file, "Rename…", #selector(NSDocument.rename(_:)), "r", [.control, .command])
        // Saves and sends the user's changes and notes to the session that wrote the file. See HandoffSheet.swift.
        add(file, "Send to Agent", #selector(Document.sendToAgent(_:)), "d", [.command, .shift])

        let edit = menu("Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Copy Without Notes", #selector(EditorTextView.copyWithoutNotes(_:)))
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        let findItem = add(edit, "Find", nil)
        findItem.submenu = find
        let finder = #selector(NSTextView.performFindPanelAction(_:))
        add(find, "Find…", finder, "f", tag: Int(NSFindPanelAction.showFindPanel.rawValue))
        add(find, "Find Next", finder, "g", tag: Int(NSFindPanelAction.next.rawValue))
        add(find, "Find Previous", finder, "g", [.command, .shift], tag: Int(NSFindPanelAction.previous.rawValue))
        add(find, "Use Selection for Find", finder, "e", tag: Int(NSFindPanelAction.setFindString.rawValue))
        add(find, "Jump to Selection", #selector(NSTextView.centerSelectionInVisibleArea(_:)), "j")
        // The sections of the file, to go to one, in the ⌘K palette: see `EditorTextView.showHeadings`. Off in YAML.
        add(edit, "Go to Section…", #selector(EditorTextView.showHeadings(_:)), "o", [.command, .shift])
        // What changed since the file was last seen. See Document+Seen.swift.
        edit.addItem(.separator())
        add(edit, "Next Change", #selector(PlainEditorView.nextChange(_:)), "g", [.command, .option])
        add(edit, "Previous Change", #selector(PlainEditorView.previousChange(_:)), "g", [.command, .option, .shift])
        add(edit, "Keep All Changes", #selector(Document.markAsSeen(_:)), "y", [.command, .option])
        // The changes as a diff, in a panel on the right. See ReviewPanel.swift.
        add(edit, EditorWindowController.reviewTitle, #selector(EditorWindowController.reviewEdits(_:)), "r", [.command, .option])
        // Next Conflict matches the count in the title. Neither direction has a keyboard shortcut.
        add(edit, "Next Conflict", #selector(PlainEditorView.nextConflict(_:)))
        add(edit, "Previous Conflict", #selector(PlainEditorView.previousConflict(_:)))

        // The Format, Table and Notes menus come with the view: see `PlainEditorView.formatMenu`. The items
        // on digits show their keys; the keys themselves are read before the menus, see `handleFormatKey`.
        for submenu in [PlainEditorView.formatMenu(), PlainEditorView.tableMenu(), PlainEditorView.notesMenu()] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }

        let view = menu("View")
        let fonts = NSMenu(title: "Font")
        fonts.delegate = self
        add(view, "Font", nil).submenu = fonts
        // ⌘= works too, and ⌘0 on the key with 0 on it: see `handleSizeKey`.
        add(view, "Bigger", #selector(biggerText(_:)), "+").target = self
        add(view, "Smaller", #selector(smallerText(_:)), "-").target = self
        add(view, "Actual Size", #selector(actualSizeText(_:)), "0").target = self
        view.addItem(.separator())
        let appearances = NSMenu(title: "Appearance")
        add(view, "Appearance", nil).submenu = appearances
        for appearance in MainActor.assumeIsolated({ Looks.Appearance.allCases }) {
            let item = add(appearances, MainActor.assumeIsolated { appearance.title }, #selector(chooseAppearance(_:)))
            item.target = self
            item.representedObject = appearance.rawValue
        }
        let themes = NSMenu(title: "Theme")
        themes.delegate = self
        add(view, "Theme", nil).submenu = themes
        view.addItem(.separator())
        // The contents card over the text, for every tab, remembered: see Contents.swift. Its title
        // says Hide Contents while it shows.
        add(view, "Show Contents", #selector(EditorTextView.toggleContents(_:)), "s", [.control, .command])

        add(view, "Show Notes in Margin", #selector(EditorTextView.toggleNotesMargin(_:)), "m", [.control, .command])

        let window = menu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        add(window, "Show Previous Tab", #selector(showPreviousTab(_:)), left).target = self
        add(window, "Show Next Tab", #selector(showNextTab(_:)), right).target = self
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window

        let help = menu("Help")
        add(help, "Welcome to Plain", #selector(showWelcome(_:))).target = self
        add(help, "Keyboard Shortcuts", #selector(showShortcuts(_:)), "/").target = self
        help.addItem(.separator())
        add(help, "Send Feedback…", #selector(sendFeedback(_:))).target = self
        NSApp.helpMenu = help

        return main
    }
}
