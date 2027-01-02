import AppKit
import PlainKit
import SwiftUI
import UniformTypeIdentifiers

/// A home folder made for a check, with its agents' accounts and its Rex, and a Rex and an ssh that answer as the check
/// says. While it is in place, nothing of this Mac's own home, Rex or other Mac is read or asked.
final class MadeUpHome: @unchecked Sendable {
    let folder: URL
    var hasRex = true
    /// The API revision its Rex gives: Plain wants 17.
    var rexRevision = 20
    var sshReaches = true
    /// The hosts ssh was asked for.
    private(set) var asked: [String] = []
    private let ssh = NSLock()
    /// Held: ssh gives no answer until it is let go.
    func hold() { ssh.lock() }
    func letGo() { ssh.unlock() }
    private let executable = Rex.executable, runner = Delivery.runner, otherMac = RemoteOrigin.otherMac

    init(_ folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", folder.path, 1)
        setenv("REX_CONFIG", folder.path + "/rex/init.lua", 1)
        setenv("REX_SERVER", "unix://" + folder.path + "/rex/none.sock", 1)
        Rex.executable = { [unowned self] in self.hasRex ? "/usr/bin/true" : nil }
        RemoteOrigin.otherMac = { nil }
        Delivery.runner = { [unowned self] command in
            if command.tool == "ssh" {
                self.asked.append(command.arguments[command.arguments.count - 2])
                return self.ssh.withLock { Result(status: self.sshReaches ? 0 : 255, output: "", error: "") }
            }
            if command.arguments.contains("version") { return Result(status: 0, output: #"{"api_revision":\#(self.rexRevision)}"#, error: "") }
            guard let draft = command.arguments.first(where: { $0.hasSuffix(".lua") }) else { return Result(status: 0, output: "{}", error: "") }
            let added = (try? String(contentsOfFile: draft, encoding: .utf8))?.contains(RexPlugin.line) == true
            return Result(status: 0, output: added ? #"{"bindings":1,"actions":[{"name":"plain_open"}]}"# : #"{"bindings":0}"#, error: "")
        }
    }

    func write(_ name: String, _ text: String = "{}\n") {
        let file = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }

    func text(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }

    /// The accounts of this home, each with nothing of Plain's in it yet.
    func accounts(_ names: [String]) {
        for name in names { write(name + (name.hasPrefix(".codex") ? "/auth.json" : "/.claude.json")) }
    }

    func putBack() {
        for name in ["CFFIXED_USER_HOME", "REX_CONFIG", "REX_SERVER"] { unsetenv(name) }
        (Rex.executable, Delivery.runner, RemoteOrigin.otherMac) = (executable, runner, otherMac)
    }
}

extension SelfTest {
    /// A control as VoiceOver finds it: SwiftUI's have no views of their own to look for.
    struct Element {
        var name: String
        var value: String
        var role: String
        var isSelected = false
        /// In the window.
        var frame: NSRect
        var center: NSPoint { NSPoint(x: frame.midX, y: frame.midY) }
    }

    /// What VoiceOver finds in the window, in its order.
    func elements(in window: NSWindow) async -> [Element] {
        // SwiftUI makes them only once a helper such as VoiceOver is there.
        let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApp.responds(to: set) { _ = NSApp.perform(set, with: NSNumber(value: true), with: "AXEnhancedUserInterface") }
        await pause(0.3)
        // They answer to the names of `NSAccessibilityProtocol`, and do not say they follow it.
        func read(_ object: NSObject, _ key: String) -> Any? { object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil }
        var found: [Element] = []
        func walk(_ object: NSObject, _ depth: Int) {
            guard depth < 40 else { return }
            let title = (read(object, "accessibilityTitleUIElement") as? NSObject).flatMap { read($0, "accessibilityValue") }
            let names = [read(object, "accessibilityLabel"), read(object, "accessibilityTitle"), title].compactMap { $0 as? String }
            found.append(Element(name: names.first { !$0.isEmpty } ?? "", value: read(object, "accessibilityValue").map { "\($0)" } ?? "",
                                 role: read(object, "accessibilityRole") as? String ?? "",
                                 isSelected: (read(object, "isAccessibilitySelected") as? Bool) ?? false,
                                 frame: window.convertFromScreen((read(object, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero)))
            for child in read(object, "accessibilityChildren") as? [NSObject] ?? [] { walk(child, depth + 1) }
        }
        if let content = window.contentView { walk(content, 0) }
        return found
    }
}

// MARK: - The checks

extension SelfTest {
    /// Clicks a control by the name VoiceOver reads, as a person does.
    func click(_ name: String, in window: NSWindow) async -> Bool {
        guard let found = await elements(in: window).first(where: { $0.name == name && $0.role != "AXStaticText" && $0.role != "AXHeading" }) else {
            return false
        }
        await click(at: found.center, in: window)
        return true
    }

    /// Clicks a control that opens a menu, then chooses an item of it. The items shown.
    func choose(_ item: String?, from name: String, in window: NSWindow) async -> [String] {
        final class Shown: @unchecked Sendable { var items: [String] = [] }
        let shown = Shown()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, menu !== NSApp.mainMenu, shown.items.isEmpty else { return }
                let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        // The first item of a button that opens a menu is the button's own, without a name here.
                        shown.items = menu.items.map(\.title).filter { !$0.isEmpty }
                        menu.cancelTracking()
                        if let item, let index = menu.items.firstIndex(where: { $0.title == item }) { menu.performActionForItem(at: index) }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        guard await click(name, in: window) else { return [] }
        await until(3) { !shown.items.isEmpty }
        await drain()
        return shown.items
    }

    /// Whether a text shows in the window.
    func shows(_ words: String, in window: NSWindow) async -> Bool {
        await elements(in: window).contains { $0.value == words || $0.name == words }
    }

    func testSettings() async {
        let home = MadeUpHome(folder.appendingPathComponent("settings/home"))
        let setDefaultApp = DefaultApp.set
        let (face, size) = (Theme.face, Theme.fontSize)
        defer {
            home.putBack()
            DefaultApp.set = setDefaultApp
            SettingsWindow.shown?.window.close()
            Fonts.choose(face)
            Fonts.resize(to: size)
            if PlainEditorView.showsContents { PlainEditorView.toggleContents() }
            if Notes.marginShown { Notes.toggleMargin() }
        }
        home.accounts([".claude", ".codex"])
        let text = "# Plan\n\nOne.\n\n## Goal\n\nTwo. <!-- note: why? -->\n"
        guard let first = await open(write("settings/one.md", text)), let second = await open(write("settings/two.md", text)) else {
            return check("settings: two files open", false)
        }
        let both = [first, second]

        // Opened by its key, and found in the menu and in ⌘K.
        await press(",", [.command])
        guard let settings = SettingsWindow.shown else { return check("settings: ⌘, opens Settings", false) }
        let window = settings.window
        await until(2) { window.isKeyWindow }
        check("settings: ⌘, opens Settings on General, in front", window.isKeyWindow && window.title == "General", window.title)
        let open = documents.count
        await press("w", [.command])
        check("settings: ⌘W closes Settings, not a tab", !window.isVisible && documents.count == open, "visible \(window.isVisible), \(documents.count) of \(open)")
        await press("k", [.command])
        await until(2) { Commands.shown?.isShown == true }
        check("settings: ⌘K has Settings… last, under View", Commands.shown?.titles.last == "Settings…", "\(Commands.shown?.titles.suffix(2) ?? [])")
        await type("prefer")
        await press(.returnKey)
        await until(2) { window.isKeyWindow }
        check("settings: ⌘K, prefer, Return opens it", window.isKeyWindow && SettingsWindow.shown === settings)

        // General and the View menu say the same, both ways, and every tab follows.
        func cards() -> [Bool] { both.map { editor($0).contentsCard?.isHidden == false } }
        func value(_ name: String) async -> String { await elements(in: window).first { $0.name == name && $0.role != "AXStaticText" }?.value ?? "none" }
        _ = await chooseFont("System Sans")
        var shown = await value("Font")
        check("settings: a font chosen in the View menu shows in Settings", shown == "System Sans", shown)
        _ = await click("Font", in: window)
        await until(3) { window.childWindows?.contains { $0.isVisible } == true }
        if let menu = window.childWindows?.first(where: { $0.isVisible }) { _ = await click("System Mono", in: menu) }
        await until(2) { Theme.face == .mono }
        check("settings: a font chosen there is the View menu's, in every tab",
              isChecked("System Mono") && both.allSatisfy { family($0, at: "One.")?.contains("Mono") == true },
              "\(both.map { family($0, at: "One.") ?? "none" })")
        Fonts.resize(to: 14)
        check("settings: the size shows", await shows("14 pt", in: window))
        let next = Theme.sizes.first { $0 > 14 } ?? 0
        await press("=", [.command])
        check("settings: ⌘+ with Settings in front is one size up, and shows there",
              Theme.fontSize == next ? await shows("\(Int(next)) pt", in: window) : false, "\(Theme.fontSize)")
        if let stepper = await elements(in: window).first(where: { $0.role == "AXIncrementor" }) {
            await click(at: NSPoint(x: stepper.frame.midX, y: stepper.frame.minY + 5), in: window)
            check("settings: the stepper's down arrow is one size down, in every tab", Theme.fontSize == 14
                  && both.allSatisfy { ($0.content.storage.attribute(.font, at: self.index(of: "One.", in: $0), effectiveRange: nil) as? NSFont)?.pointSize == 14 },
                  "\(Theme.fontSize)")
        } else {
            check("settings: a stepper for the size", false)
        }
        shown = await value("Show contents")
        check("settings: the contents card is off at first", shown == "0", shown)
        _ = await click("Show contents", in: window)
        await until(2) { cards() == [true, true] }
        check("settings: Show contents shows the card in every tab", cards() == [true, true] && PlainEditorView.showsContents, "\(cards())")
        await press("s", [.control, .command])
        check("settings: ⌃⌘S with Settings in front hides it again, and the switch follows",
              PlainEditorView.showsContents ? false : await value("Show contents") == "0")
        await press("m", [.control, .command])
        check("settings: ⌃⌘M with Settings in front shows the notes in the margin, and the switch follows",
              Notes.marginShown ? await value("Show notes in the margin") == "1" : false)
        _ = await click("Show notes in the margin", in: window)
        await until(2) { !Notes.marginShown }
        check("settings: the switch hides them again", !Notes.marginShown)

        // The default app: what macOS says is what shows. Its own call asks the person: not in a check.
        DefaultApp.set = { _ in
            throw NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: userCanceledErr)])
        }
        _ = await click("Use Plain for YAML files", in: window)
        await until(2) { settings.general.changing.isEmpty }
        check("settings: a person who keeps the other app is told nothing", settings.general.answer == nil, settings.general.answer ?? "")
        struct No: LocalizedError { var errorDescription: String? { "It said no." } }
        DefaultApp.set = { _ in throw No() }
        if await click("Use Plain for YAML files", in: window) {
            await until(2) { settings.general.answer != nil }
            let found = await elements(in: window)
            check("settings: a failure of macOS shows under the group, the button still there",
                  found.contains { $0.value == "macOS did not change the app for YAML files: It said no." }
                    && found.contains { $0.name == "Use Plain for YAML files" }, settings.general.answer ?? "nothing")
        }

        // Agents: what the files hold is what shows, and the buttons change them.
        RemoteOrigin.setOtherMac(("lab", "Lab Mac", "Lab-Mac"))
        settings.general.readLook()
        check("settings: no other Mac is asked before its tab shows", home.asked.isEmpty, "\(home.asked)")
        settings.selectedTabViewItemIndex = 1
        let agents = settings.agents
        await until(3) { agents.accounts?.count == 2 && agents.isReachable == true }
        check("settings: the other Mac is asked once its tab shows", await shows("Connected", in: window) && Set(home.asked) == ["lab"], "\(home.asked)")
        _ = await click("Set Up Claude Code, ~/.claude", in: window)
        await until(5) { agents.answer != nil }
        check("settings: Set Up writes Plain's hook, and the row says Ready",
              home.text(".claude/settings.json").contains("--record-write") ? await shows("Ready", in: window) : false, home.text(".claude/settings.json"))
        _ = await click("Set Up Codex, ~/.codex", in: window)
        await until(5) { agents.answer != nil && agents.changing.isEmpty }
        check("settings: Codex is almost ready, with what is left to do",
              await shows("~/.codex: type /hooks in Codex to finish", in: window) ? await shows("Almost ready", in: window) : false)
        let items = await choose("Remove", from: "More for Claude Code, ~/.claude", in: window)
        await until(5) { !home.text(".claude/settings.json").contains("--record-write") && agents.changing.isEmpty }
        let back = await shows("Set Up Claude Code, ~/.claude", in: window)
        check("settings: … > Remove takes the hook out, and Set Up is back",
              items == ["Show in Finder", "Remove"] && !home.text(".claude/settings.json").contains("--record-write") && back, "\(items) \(home.text(".claude/settings.json"))")

        // The other Mac: edited, left with Escape, taken out, added again, while ssh waits.
        func sheet() async -> NSWindow? {
            await until(3) { window.attachedSheet?.isKeyWindow == true }
            return window.attachedSheet
        }
        _ = await choose("Edit…", from: "More for Lab Mac", in: window)
        if await sheet() != nil {
            await type("Another name")
            await press(.escape)
            await until(3) { window.attachedSheet == nil }
        }
        check("settings: Escape closes the sheet and changes nothing", window.attachedSheet == nil && RemoteOrigin.otherMac()?.mac == "Lab Mac")
        _ = await choose("Remove", from: "More for Lab Mac", in: window)
        check("settings: Remove leaves no other Mac", RemoteOrigin.otherMac() == nil ? await shows("No other Mac", in: window) : false)
        home.sshReaches = false
        home.hold()
        _ = await click("Add another Mac…", in: window)
        if await sheet() != nil {
            await type("My Studio")
            await press(.tab)
            await type("studio")
            await press(.returnKey)
            await until(3) { window.attachedSheet == nil }
        }
        let added = RemoteOrigin.otherMac()
        check("settings: Add… keeps the name and the host, and Rex's name for it", added?.host == "studio" && added?.mac == "My Studio" && added?.rex == "My-Studio",
              "\(String(describing: added))")
        let waiting = await shows("SSH host studio", in: window) ? agents.isReachable == nil : false
        home.letGo()
        await until(3) { agents.isReachable != nil }
        check("settings: the window goes on while ssh waits, then says Not reachable", waiting ? await shows("Not reachable", in: window) : false)

        // More accounts than fit: the window stays on the screen.
        home.accounts((1...20).map { ".claude-\($0)" })
        agents.read()
        await until(3) { agents.accounts?.count == 22 }
        await pause(0.5)
        let screen = window.screen?.visibleFrame ?? .zero
        check("settings: with 22 accounts the whole window is on the screen", screen.contains(window.frame), "\(window.frame) in \(screen)")

        // Apps: Rex's own file gets Plain's line and loses it.
        settings.selectedTabViewItemIndex = 2
        _ = await click("Add Plain to Rex", in: window)
        await until(5) { settings.apps.answer != nil }
        check("settings: Add puts Plain in Rex", home.text("rex/init.lua").contains(RexPlugin.line) ? await shows("Added", in: window) : false,
              "\(settings.apps.answer ?? "nothing") \(home.text("rex/init.lua"))")
        _ = await choose("Remove", from: "More for Rex", in: window)
        await until(5) { !home.text("rex/init.lua").contains(RexPlugin.line) && settings.apps.changing.isEmpty }
        home.rexRevision = 3
        _ = await click("Add Plain to Rex", in: window)
        await until(5) { settings.apps.answer != nil && settings.apps.changing.isEmpty }
        check("settings: … > Remove takes it out, and a Rex that is too old is said under the group",
              !home.text("rex/init.lua").contains(RexPlugin.line) && settings.apps.answer?.hasPrefix("This Rex is too old") == true,
              settings.apps.answer ?? "nothing")
        check("settings: the terminal command has its row, and that answer is not under it",
              settings.apps.command != nil && settings.apps.answered == HostApp.rex.id, settings.apps.answered ?? "nothing")
    }
}
