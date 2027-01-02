import AppKit
import PlainKit

/// Runs inside the real app and drives it through its own event queue: every key and click
/// is an NSEvent posted to NSApp, so it takes the same route as one from the keyboard or mouse.
/// Needs no macOS permission. Works only on files it creates in a temp folder.
@MainActor
final class SelfTest {
    private static let sentinelSubtype: Int16 = 0x7E5

    private let only: [String]
    private var passed = 0
    private var failures: [String] = []
    private var sentinel = 0
    private var arrived = Set<Int>()
    private var monitor: Any?
    private var lostKeyboard = false
    let folder: URL

    init(only: [String]) {
        self.only = only
        folder = FileCodec.resolve(FileManager.default.temporaryDirectory
            .appendingPathComponent("plain-selftest-\(UUID().uuidString.prefix(8))"))
        // What Plain remembers of the files of this run: beside this run's folder, removed at exit.
        SeenStore.folder = URL(fileURLWithPath: folder.path + "-store")
    }

    static func unknownGroups(in names: [String]) -> [String] {
        let known = Set(groups.map(\.name))
        return names.filter { !known.contains($0) }
    }

    private static var groups: [(name: String, run: (SelfTest) -> @MainActor () async -> Void)] {
        [
            ("launch", SelfTest.testLaunch),
            ("tabs", SelfTest.testTabs),
            ("strip", SelfTest.testTabStrip),
            ("save", SelfTest.testSaves),
            ("symlink", SelfTest.testSymlink),
            ("failed-save", SelfTest.testFailedSave),
            ("conflict", SelfTest.testConflict),
            ("no-write", SelfTest.testNoWriteWithoutSave),
            ("leave", SelfTest.testSaveOnLeaving),
            ("leave-note", SelfTest.testLeaveRefusedNote),
            ("refuse", SelfTest.testRefusal),
            ("open-a", SelfTest.testOpenFromOutside),
            ("wait", SelfTest.testWait),
            ("reveal", SelfTest.testReveal),
            ("editing-proof", SelfTest.testEditingProof),
            ("typing", SelfTest.testTyping),
            ("find", SelfTest.testFind),
            ("links", SelfTest.testLinks),
            ("reload", SelfTest.testReload),
            ("reload-dropped", SelfTest.testReloadDropped),
            ("unsaved-kept", SelfTest.testUnsavedKept),
            ("deleted", SelfTest.testDeleted),
            ("moved", SelfTest.testMoved),
            ("rename", SelfTest.testRename),
            ("font", SelfTest.testFont),
            ("size", SelfTest.testSize),
            ("shapes", SelfTest.testShapes),
            ("blocks", SelfTest.testBlocks),
            ("tables", SelfTest.testTables),
            ("table-edit", SelfTest.testTableEditing),
            ("wrapped-tables", SelfTest.testWrappedTables),
            ("steady", SelfTest.testSteady),
            ("opening", SelfTest.testOpening),
            ("copy", SelfTest.testCopyButtons),
            ("tasks", SelfTest.testTaskClicks),
            ("diagrams", SelfTest.testDiagrams),
            ("format", SelfTest.testFormat),
            ("return", SelfTest.testReturn),
            ("lists", SelfTest.testLists),
            ("help", SelfTest.testShortcutsList),
            ("about", SelfTest.testAbout),
            ("welcome", SelfTest.testWelcome),
            ("yaml", SelfTest.testYAML),
            ("outline", SelfTest.testOutline),
            ("line-links", SelfTest.testLineLinks),
            ("mention", SelfTest.testMention),
            ("commands", SelfTest.testCommands),
            ("media", SelfTest.testMedia),
            ("contents", SelfTest.testContents),
            ("notes", SelfTest.testNotes),
            ("block notes", SelfTest.testBlockNotes),
            ("notes in place", SelfTest.testNotesInPlace),
            ("note edit", SelfTest.testNoteEdit),
            ("note margin", SelfTest.testNoteMargin),
            ("note reload", SelfTest.testNoteReloadFocus),
            ("seen", SelfTest.testSeen),
            ("merge", SelfTest.testMerge),
            ("conflicts", SelfTest.testConflicts),
            ("review", SelfTest.testReview),
            ("review-pointer", SelfTest.testReviewPointer),
            ("review-panel", SelfTest.testReviewPanel),
            ("settings", SelfTest.testSettings),
            ("themes", SelfTest.testThemes),
            ("your themes", SelfTest.testYourThemes),
            ("themes, lists", SelfTest.testThemeUnderOpenLists),
            ("font menu", SelfTest.testFontMenu),
            ("phone", SelfTest.testPhone),
            ("quit", SelfTest.testQuit),
        ]
    }

    func start() {
        // A hung dialog must not stall the night.
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 900)
        watchdog.setEventHandler {
            print("SELFTEST: TIMEOUT after 900 s")
            exit(3)
        }
        watchdog.resume()
        listen()
        Task { @MainActor in
            await self.run()
            withExtendedLifetime(watchdog) {}
        }
    }

    /// What `drain()` and the interruption check listen to. `Plain --tour` drives the app with this too.
    func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { [weak self] event in
            guard event.subtype.rawValue == Self.sentinelSubtype else { return event }
            self?.arrived.insert(event.data1)
            return nil
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lostKeyboard = true }
        }
    }

    /// Seconds since the last real key press or mouse move. Events posted by this test do not count.
    static func userIdleSeconds() -> Double {
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    /// Someone else took the keyboard: the run means nothing. Say so and stop, the caller runs it again.
    private func stopIfInterrupted(since start: Date? = nil) {
        // Real typing or clicking while a group ran lands in Plain's windows too.
        let realInput = start.map { Self.userIdleSeconds() < Date().timeIntervalSince($0) } ?? false
        guard lostKeyboard || !NSApp.isActive || realInput else { return }
        print("SELFTEST: INTERRUPTED, the Mac was in use while the test ran (last real input "
              + String(format: "%.0f s ago). Nothing can be concluded from this run.", Self.userIdleSeconds()))
        try? FileManager.default.removeItem(at: folder)
        exit(5)
    }

    /// Plain back in front after a test sent another app there on purpose: that was not someone at the Mac.
    func regainFront() async {
        NSApp.activate(ignoringOtherApps: true)
        if !(await until(2) { NSApp.isActive }) {
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-a", Bundle.main.bundlePath]
            try? opener.run()
            await until(6) { NSApp.isActive }
        }
        await pause(0.3)
        lostKeyboard = false
    }

    private func run() async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        print("SELFTEST folder \(folder.path)")
        NSApp.activate(ignoringOtherApps: true)
        if !(await until(2) { NSApp.isActive && NSApp.keyWindow != nil }) {
            // Another app is in front and macOS does not let Plain push past it by itself.
            // LaunchServices can bring it forward, the way `open -a` does.
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-a", Bundle.main.bundlePath]
            try? opener.run()
            if !(await until(6) { NSApp.isActive && NSApp.keyWindow != nil }) {
                print("SELFTEST: INTERRUPTED, Plain could not come to the front")
                exit(5)
            }
        }
        await pause(0.3)
        lostKeyboard = false
        for group in Self.groups where only.isEmpty || only.contains(group.name) {
            print("== \(group.name)")
            let started = Date()
            stopIfInterrupted()
            await group.run(self)()
            stopIfInterrupted(since: started)
            await closeAll()
        }
        try? FileManager.default.removeItem(at: folder)
        for name in failures { print("FAILED: \(name)") }
        print("SELFTEST: \(passed) passed, \(failures.count) failed")
        exit(failures.isEmpty ? 0 : 1)
    }

    // MARK: Results

    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    // MARK: Time

    func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    @discardableResult
    func until(_ timeout: Double = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            await pause(0.02)
        }
        return true
    }

    /// Returns once every event posted so far has gone through the app's event handling.
    func drain() async {
        stopIfInterrupted()
        sentinel += 1
        let id = sentinel
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                          context: nil, subtype: Self.sentinelSubtype, data1: id, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
        if !(await until(5) { arrived.contains(id) }) { print("NOTE  event queue did not drain within 5 s") }
        await pause(0.03)
    }

    // MARK: Keys

    private static let keyCodes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, " ": 49, "`": 50, "*": 28, "#": 20, "_": 27,
    ]

    enum Named {
        case left, right, up, down, returnKey, tab, backTab, delete, escape

        var characters: String {
            switch self {
            case .left: return "\u{F702}"
            case .right: return "\u{F703}"
            case .up: return "\u{F700}"
            case .down: return "\u{F701}"
            case .returnKey: return "\r"
            case .tab: return "\t"
            case .backTab: return "\u{19}"
            case .delete: return "\u{7F}"
            case .escape: return "\u{1B}"
            }
        }

        var code: UInt16 {
            switch self {
            case .left: return 123
            case .right: return 124
            case .down: return 125
            case .up: return 126
            case .returnKey: return 36
            case .tab, .backTab: return 48
            case .delete: return 51
            case .escape: return 53
            }
        }

        var flags: NSEvent.ModifierFlags {
            switch self {
            case .left, .right, .up, .down: return [.numericPad, .function]
            default: return []
            }
        }
    }

    /// Posts a key down and a key up to the app's event queue, addressed to the key window.
    func post(characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        let number = NSApp.keyWindow?.windowNumber ?? 0
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                                            context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    func press(_ key: Named, _ modifiers: NSEvent.ModifierFlags = []) async {
        post(characters: key.characters, code: key.code, modifiers.union(key.flags))
        await drain()
    }

    /// A key made the way the keyboard makes it, from its key code, so the menus read it as they
    /// read a real key: a shortcut on ⌫ is matched from the key, not from the character an event
    /// made from characters carries. Posted to the app, like every other key here.
    func press(keyCode: CGKeyCode, _ flags: CGEventFlags) async {
        for down in [true, false] {
            guard let made = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: down)
            else { continue }
            made.flags = flags
            if let event = NSEvent(cgEvent: made) { NSApp.postEvent(event, atStart: false) }
        }
        await drain()
    }

    /// A letter or digit, with modifiers: ⌘S is `press("s", [.command])`.
    func press(_ character: Character, _ modifiers: NSEvent.ModifierFlags = []) async {
        let code = Self.keyCodes[Character(character.lowercased())] ?? 0
        post(characters: String(character), code: code, modifiers)
        await drain()
    }

    func type(_ text: String) async {
        for character in text {
            if character == "\n" {
                post(characters: "\r", code: 36, [])
            } else {
                let code = Self.keyCodes[Character(character.lowercased())] ?? 0
                post(characters: String(character), code: code, character.isUppercase ? [.shift] : [])
            }
        }
        await drain()
    }

    // MARK: Mouse

    func postMouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow,
                   _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                          clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    func click(at point: NSPoint, in window: NSWindow, _ modifiers: NSEvent.ModifierFlags = []) async {
        postMouse(.leftMouseDown, at: point, in: window, modifiers)
        postMouse(.leftMouseUp, at: point, in: window, modifiers)
        await drain()
    }

    // MARK: Documents

    var appDelegate: AppDelegate { NSApp.delegate as! AppDelegate }

    var documents: [Document] { NSDocumentController.shared.documents.compactMap { $0 as? Document } }

    func window(_ document: Document) -> NSWindow? { document.editorController?.window }

    /// The tabs of the window's row, in their order, and the one in front. See Tabs.swift.
    func tabs(_ window: NSWindow?) -> [NSWindow] { Tabs.windows(of: window) }
    func frontTab(_ window: NSWindow?) -> NSWindow? { Tabs.group(of: window)?.selected ?? window }

    func textView(_ document: Document) -> EditorTextView { document.editorController!.textView }

    func document(at url: URL) -> Document? {
        let path = FileCodec.resolve(url).path
        return documents.first { $0.fileURL.map { FileCodec.resolve($0).path } == path }
    }

    /// Opens a file the way the app does for `open -a`, Finder or a drop on the icon.
    @discardableResult
    func open(_ url: URL) async -> Document? {
        DispatchQueue.main.async { self.appDelegate.open(url) }
        if !(await until(3) { self.document(at: url)?.editorController?.window?.isVisible == true }) {
            print("NOTE  \(url.lastPathComponent) did not open within 3 s: on disk \(FileManager.default.fileExists(atPath: url.path)), "
                  + "document \(document(at: url) != nil), message: \(NSApp.modalWindow.map { labels(in: $0) } ?? "none")")
        }
        await drain()
        return document(at: url)
    }

    /// Test cleanup, not a gesture: closes every tab without saving and without asking.
    func closeAll() async {
        if let modal = NSApp.modalWindow { NSApp.stopModal(); modal.orderOut(nil) }
        for document in documents {
            if let window = window(document), let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        await pause(0.1)
        for document in documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        await drain()
    }

    // MARK: Files

    @discardableResult
    func write(_ name: String, _ bytes: [UInt8]) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(bytes))
        return url
    }

    @discardableResult
    func write(_ name: String, _ text: String) -> URL { write(name, Array(text.utf8)) }

    func bytes(_ url: URL) -> [UInt8]? { (try? Data(contentsOf: url)).map(Array.init) }

    func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .utf8) } }

    struct Stamp: Equatable {
        var inode: UInt64
        var seconds: Int
        var nanoseconds: Int
        var size: Int64
        var mode: UInt16
    }

    func stamp(_ url: URL) -> Stamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return Stamp(inode: st.st_ino, seconds: st.st_mtimespec.tv_sec, nanoseconds: st.st_mtimespec.tv_nsec,
                     size: st.st_size, mode: st.st_mode & 0o7777)
    }

    func listing(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    // MARK: Dialogs

    func buttons(in window: NSWindow) -> [NSButton] {
        var found: [NSButton] = []
        func walk(_ view: NSView) {
            if let button = view as? NSButton { found.append(button) }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    func labels(in window: NSWindow) -> String {
        var found: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { found.append(field.stringValue) }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView { walk(content) }
        return found.joined(separator: " | ")
    }

    /// Waits for a sheet on the document's window and for it to take the keyboard.
    func sheet(on document: Document, timeout: Double = 3) async -> NSWindow? {
        guard let window = window(document) else { return nil }
        guard await until(timeout, { window.attachedSheet != nil }) else { return nil }
        await until(2) { NSApp.keyWindow === window.attachedSheet }
        await pause(0.25)
        return window.attachedSheet
    }

    func sheetGone(on document: Document) async -> Bool {
        guard let window = window(document) else { return true }
        let gone = await until(3) { window.attachedSheet == nil }
        await pause(0.25)
        await drain()
        return gone
    }

    func clickButton(_ title: String, in sheet: NSWindow) async -> Bool {
        guard let button = buttons(in: sheet).first(where: { $0.title == title }) else { return false }
        DispatchQueue.main.async { button.performClick(nil) }
        await drain()
        return true
    }

    /// The control every key test needs: a letter typed by this route lands in the text.
    /// Without it, "nothing happened" would prove nothing. The letter is then taken back with ⌘Z.
    @discardableResult
    func keysArrive(in document: Document, _ label: String) async -> Bool {
        let view = textView(document)
        let before = document.content.snapshot()
        let caret = view.selectedRange()
        await press("q")
        let expected = (before as NSString).replacingCharacters(in: caret, with: "q")
        let landed = view.string == expected
        check("\(label): control, a typed letter lands in the text", landed,
              "text is \(view.string.debugDescription), key window \(String(describing: NSApp.keyWindow?.title))")
        await press("z", [.command])
        check("\(label): control, ⌘Z takes the letter back", view.string == before && view.selectedRange() == caret,
              "text \(view.string.debugDescription) caret \(view.selectedRange())")
        return landed
    }
}
