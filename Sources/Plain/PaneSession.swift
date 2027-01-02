import AppKit
import CryptoKit
import PlainKit

/// `Plain --pane file.md`: Plain's own editor in a terminal pane, in Rex and in any terminal that shows
/// pictures. The document and its view are
/// those of a tab of the app, in a window that is never put on screen: the page is drawn into a picture
/// the terminal shows, and what is typed and clicked in the terminal goes to the view. Nothing here may
/// open a window, an alert or a menu, which nobody would see: questions are asked in the status line.
@MainActor final class PaneSession: NSObject {
    private let document: Document
    private let editor: PlainEditorView
    private let window: NSWindow
    private var screen: PaneScreen?
    private var textView: EditorTextView { editor.textView }

    // MARK: Start

    static func run(_ arguments: [String]) -> Int32 {
        guard let path = arguments.first, !path.hasPrefix("-") else {
            print("usage: Plain --pane file.md")
            return 2
        }
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
            print("Plain --pane runs in a terminal pane")
            return 1
        }
        // The same program, by a path outside the app's own (see build.sh). By that one macOS takes this process for
        // Plain, which then cannot be opened, from Finder or a terminal, until the pane closes.
        if Bundle.main.bundlePath.hasSuffix(".app") {
            let words = [Bundle.main.bundlePath + "/Contents/Resources/Pane/Contents/MacOS/Plain", "--pane"] + arguments
            execv(words[0], words.map { strdup($0) } + [nil])
        }
        // Before there is an application: this process never has a Dock icon nor comes forward.
        (CFBundleGetInfoDictionary(CFBundleGetMainBundle()) as NSDictionary as? NSMutableDictionary)?["LSBackgroundOnly"] = "1"
        NSApplication.shared.setActivationPolicy(.prohibited)
        // What an application in front gets by itself: without it macOS slows this one down between keys.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Editing in a pane")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        // The font and the size chosen in Plain, also in the dev build, which has settings of its own.
        let settings = (CodeApp.isDev ? UserDefaults(suiteName: "com.clementrog.plain") : nil) ?? .standard
        Theme.use(Fonts.stored(in: settings))
        Theme.use(size: Fonts.storedSize(in: settings))
        // Who wrote which file, for Send.
        Handoff.readInstalledRecords()
        // The hidden window is not where Plain's next window goes.
        EditorWindowController.frameName = nil

        let url = FileCodec.resolve(URL(fileURLWithPath: path))
        let document: Document
        do {
            document = try Document(contentsOf: url, ofType: DocumentController.type(of: url))
        } catch {
            print("Plain: \(plain(error.localizedDescription))")
            return 1
        }
        document.makeWindowControllers()
        guard let controller = document.editorController, let window = controller.window else { return 1 }
        guard PaneTerminal.enter() else { return 1 }
        let session = PaneSession(document: document, editor: controller.editor, window: window)
        let problem = session.live()
        PaneTerminal.restore()
        SeenStore.flush()
        if let problem { print("Plain: \(plain(problem))") }
        if let copy = session.recovered {
            print("Plain: edits a closed pane did not save are in \(plain(copy.path))")
            // Said once, in the pane and here. The copy stays.
            setxattr(copy.path, told, "1", 1, 0, 0)
        }
        return problem == nil ? 0 : 1
    }

    private init(document: Document, editor: PlainEditorView, window: NSWindow) {
        self.document = document
        self.editor = editor
        self.window = window
        super.init()
        recovered = Self.recoveries(of: document).last
        if let recovered { message = "Edits a closed pane did not save are in \((recovered.path as NSString).abbreviatingWithTildeInPath)" }
        document.pane = (ask: { [weak self] in self?.ask($0, $1, $2) }, tell: { [weak self] in self?.message = $0 })
        editor.onLinkClick = nil
        editor.onAddMedia = nil
        editor.hasVerticalScroller = false
        textView.inPage = true
        // The page is see-through: the terminal's own background shows, whatever its theme is.
        editor.drawsBackground = false
        textView.drawsBackground = false
        Theme.inPane = true
        // A copy button writes here, and what it wrote goes to the terminal: see `copied`.
        textView.copyBoard = NSPasteboard.withUniqueName()
        editor.layoutManager.selectsAsInFront = true
        // A pane may be smaller than a window of the app.
        window.minSize = NSSize(width: 1, height: 1)
        window.makeFirstResponder(textView)
    }

    /// Until the pane closes. Gives what went wrong, if it could not start.
    private func live() -> String? {
        let pixel = [UInt8](repeating: 255, count: 4)
        // A picture of one pixel, the look, the mouse in pixels, the keyboard, its name, then the word that
        // all was read.
        guard let probe = PaneScreen.file({ write($0, pixel, 4) == 4 }) else { return "no room in the temporary folder" }
        measure()
        PaneTerminal.write(PaneScreen.send(probe, id: 1, width: 1, height: 1, action: "q") + "\u{1B}[?996n" + Self.askBackground + "\u{1B}[?1016$p\u{1B}[?u\u{1B}[>q\u{1B}[5n")
        listen()
        func wait() {
            let patience = Date().addingTimeInterval(3)
            while !answered, !done, Date() < patience { RunLoop.main.run(mode: .default, before: patience) }
        }
        wait()
        unlink(probe)
        if !showsPictures, !done {
            // None from a file: the same in the codes themselves.
            (way, answered) = (.inline, false)
            PaneTerminal.write(PaneScreen.send(pixel, "a=q,i=1,s=1,v=1") + "\u{1B}[5n")
            wait()
        }
        if inCode || version.hasPrefix("WezTerm") { way = .cells }
        if way != .files { layOut() }
        guard showsPictures else { return noPictures }
        guard screen != nil else { return "this terminal does not say its size in pixels, which Plain needs to draw its page" }
        started = true
        while !done { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: .distantFuture) } }
        // A send under way ends first: no line is left typed in an agent's pane, without its Return.
        let limit = Date().addingTimeInterval(30)
        while sending, Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
        // What the terminal still answers must not land in the shell.
        answered = false
        PaneTerminal.write("\u{1B}[5n")
        let end = Date().addingTimeInterval(0.3)
        while !answered, !gone, Date() < end { RunLoop.main.run(mode: .default, before: end) }
        PaneScreen.forgetFile()
        textView.copyBoard.releaseGlobally()
        document.close()
        return nil
    }

    private var showsPictures = false, started = false
    private var way = PaneScreen.Way.files
    /// The terminal's name, when it tells it.
    private var version = ""
    /// VS Code, Cursor and the others made from it.
    private var inCode: Bool { version.hasPrefix("xterm.js") }

    /// Why there is no page, and what to do about it.
    private var noPictures: String {
        let environment = ProcessInfo.processInfo.environment
        if environment["TMUX"] != nil { return "tmux does not let Plain's page through. Run this outside tmux." }
        if inCode || environment["TERM_PROGRAM"] == "vscode" {
            return "pictures are off in this terminal, and Plain's page is one. Turn on terminal.integrated.enableImages in the settings, then run this in a new terminal."
        }
        return "this terminal does not show pictures, and Plain's page is one. Ghostty, iTerm2, kitty, WezTerm, Rex and VS Code show them."
    }
    private var answered = false { didSet { if answered { leaveLoop() } } }
    private var done = false { didSet { leaveLoop() } }
    /// The terminal is gone: nothing more can be written to it.
    private var gone = false
    private var signals: [DispatchSourceSignal] = []

    /// The loop in `live` looks again at what it waits for. Not one inside it that follows the mouse.
    private func leaveLoop() {
        RunLoop.main.perform(inModes: [.default]) { CFRunLoopStop(CFRunLoopGetMain()) }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func listen() {
        for name in [SIGHUP, SIGTERM, SIGINT, SIGWINCH] {
            signal(name, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: name, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { [weak self] in
                if name == SIGWINCH { self?.measure() } else { self?.closedFromOutside() }
            } }
            source.resume()
            signals.append(source)
        }
        // Not from the main queue: the view follows a drag in a loop of its own, and nothing else of the
        // main queue would run until it ends.
        Thread.detachNewThread { [weak self] in
            pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            var reader = PaneReader()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                var new = count > 0 ? reader.read(buffer[..<count]) : [.closed]
                var more = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                if reader.endsInEscape, poll(&more, 1, 50) == 0 { new.append(reader.escape()) }
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.take(new) } }
                if count <= 0 { return }
            }
        }
        // Before the loop sleeps: everything that came in was handled, and the view knows what changed.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.show() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    // MARK: Drawing

    /// Something changed since the last frame.
    private var dirty = true
    /// A frame was sent and the terminal has not said it read it. Until then none is drawn: the next one
    /// shows how things are by then, and no late frame waits in line.
    private var frameSent: Date?
    private var focused = true
    private var status = ""
    /// Nothing of this screen was sent yet: what an earlier one showed goes as its first page comes.
    private var fresh = false
    /// What the terminal says of its background, and the question.
    private var background: PaneScreen.Color?
    /// The theme went light or dark: the page is drawn again at the next answer, also of the same colour.
    private var recoloured = false
    private static let askBackground = "\u{1B}]11;?\u{1B}\\"

    /// One cell in pixels, as the terminal says when asked.
    private var cell: (width: Int, height: Int)?

    /// A new size. When its pixels are not those of its cells (none is told, or a part of a cell is left at
    /// the edge, as in Ghostty), the terminal is asked for those of one cell, and the page follows.
    private func measure() {
        if let pane = PaneTerminal.size(), pane.width == 0 || pane.width % pane.columns != 0 || pane.height % pane.rows != 0 {
            PaneTerminal.write("\u{1B}[16t")
        } else {
            cell = nil
        }
        layOut()
    }

    /// The page fills the pane, less one row for the status.
    private func layOut() {
        guard let pane = PaneTerminal.size() else { return }
        var cell = self.cell.map { (width: Double($0.width), height: Double($0.height)) }
        if pane.width >= pane.columns, pane.height >= pane.rows, cell == nil || inCode {
            cell = (Double(pane.width) / Double(pane.columns), Double(pane.height) / Double(pane.rows))
            // Whole ones, but in VS Code.
            if !inCode { cell = (cell!.width.rounded(.down), cell!.height.rounded(.down)) }
        }
        guard let cell else { return }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let plainest: UInt8 = dark ? 0 : 255
        screen = PaneScreen(columns: pane.columns, rows: max(1, pane.rows - 1), cell: cell,
                            background: background ?? PaneScreen.Color(red: plainest, green: plainest, blue: plainest), way: way, points: inCode)
        guard let screen else { return }
        let place = document.editorController?.place()
        window.setContentSize(NSSize(width: ceil(screen.size.width), height: ceil(screen.size.height)))
        window.layoutIfNeeded()
        if let place, started {
            document.editorController?.restore(place, selection: textView.selectedRanges)
        } else {
            editor.contentView.scroll(to: .zero)
            editor.reflectScrolledClipView(editor.contentView)
        }
        textView.placeInPage()
        // The frame on its way is waited for: the terminal may still have its file to read.
        (dirty, status, fresh, scrolled) = (true, "", true, 0)
    }

    private func show() {
        guard started, !done, waiting.isEmpty || tracking, let screen else { return }
        if takeChanges(of: editor) { dirty = true }
        if let frameSent, frameSent.timeIntervalSinceNow > -1 { return }
        var codes = ""
        if dirty {
            dirty = false
            textView.pageField?.placeInPage()
            window.layoutIfNeeded()
            codes = screen.draw(scrolled: scrolled) { bitmap in
                NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                    editor.cacheDisplay(in: NSRect(origin: .zero, size: screen.size), to: bitmap)
                    caret = drawCaret(in: bitmap)
                }
            } ?? ""
            scrolled = 0
        }
        // On the way to where it was scrolled, the page only moves: once for each frame of the screen.
        if !codes.isEmpty || !screen.gliding || stepped.timeIntervalSinceNow <= -PaneScreen.frame {
            codes += screen.show()
            // Also when it is still at the same pixel.
            stepped = Date()
        }
        if !codes.isEmpty || fresh {
            frameSent = Date()
            // The cursor is not drawn, but what is composed (an accent, a word in Japanese) shows at it.
            let row = min(max(Int(caret.minY * screen.scale / screen.cell.height), 0), screen.rows - 1)
            let column = min(max(Int(caret.minX * screen.scale / screen.cell.width), 0), screen.columns - 1)
            let clear = fresh ? "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J" : ""
            if fresh { (fresh, status) = (false, "") }
            PaneTerminal.write("\u{1B}[?2026h" + clear + codes + "\u{1B}[\(row + 1);\(column + 1)H\u{1B}[?2026l\u{1B}[5n")
        }
        if screen.gliding, step?.isValid != true {
            // Only for the loop to go round.
            let timer = Timer(fire: stepped.addingTimeInterval(PaneScreen.frame), interval: 0, repeats: false) { _ in }
            RunLoop.main.add(timer, forMode: .common)
            step = timer
        }
        showStatus()
    }
    /// The last step of a scroll, and the wait for the next one.
    private var stepped = Date.distantPast, step: Timer?
    /// Where the caret is in the page, and how far down, in pixels, the page was scrolled since the last one.
    private var caret = NSRect.zero, scrolled = 0

    /// Whether something in the view asked to be drawn since the last time: the view is in no window on
    /// screen, so nothing else would draw it.
    private func takeChanges(of view: NSView) -> Bool {
        var changed = view.needsDisplay || view.needsLayout
        if changed { view.needsDisplay = false }
        for inner in view.subviews where takeChanges(of: inner) { changed = true }
        return changed
    }

    /// Draws the caret, which AppKit draws only in a window in front. Gives where it is, in the page.
    private func drawCaret(in bitmap: NSBitmapImageRep) -> NSRect {
        // Where AppKit has it, and as tall: a line may keep room under it, for the box of a conflict.
        let onScreen = typed.firstRect(forCharacterRange: NSRange(location: typed.selectedRange().location, length: 0), actualRange: nil)
        let caret = editor.convert(window.convertFromScreen(onScreen), from: nil)
        guard focused, typed.selectedRange().length == 0, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return caret }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        typed.insertionPointColor.setFill()
        NSRect(x: caret.minX, y: bitmap.size.height - caret.maxY, width: 2, height: caret.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return caret
    }

    // MARK: The status line

    private var message: String? { didSet { wake() } }
    private var question: (text: String, choices: [(label: String, key: String)], keys: [String: Int], handle: (NSApplication.ModalResponse) -> Void)?
    /// What a click in the last row does: the key it stands for.
    private var buttons: [(columns: Range<Int>, key: String)] = []

    /// Asked in the status line: a letter answers, or a click on it. Esc is the first choice, Cancel.
    private func ask(_ text: String, _ choices: [String], _ handle: @escaping (NSApplication.ModalResponse) -> Void) {
        var keys = ["escape": 0], shown: [(label: String, key: String)] = []
        for (index, choice) in choices.enumerated().dropFirst() {
            let key = choice.prefix(1).lowercased()
            keys[key] = index
            shown.append(("[\(choice.prefix(1))]\(choice.dropFirst())", key))
        }
        question = (text, shown + [("[Esc] \(choices[0])", "escape")], keys, handle)
        wake()
    }

    /// Nothing of a file's name is a code for the terminal.
    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }

    private func showStatus() {
        guard let screen else { return }
        let conflicts = document.conflicts.count
        let state = document.isDocumentEdited ? "edited" : "saved"
        let note = message
            ?? (conflicts > 0 ? "\(conflicts) conflict\(conflicts == 1 ? "" : "s") with the version on disk: click the one to keep" : nil)
            ?? (document.notMerged ? "changed on disk, not merged: ctrl+s asks which version to keep" : nil)
        var name = Self.plain(document.fileURL?.lastPathComponent ?? "")
        let columns = screen.columns, room = columns - name.count - state.count - 6
        // What may stand at the right, with its keys or without.
        var words = [("⌃N", "Note", "ctrl+n"), ("⌃G", "Send", "ctrl+g")]
        if inCode { words.append(("⌃W", "Close", "ctrl+w")) }
        let short = words.map(\.1).joined(separator: "  ").count, long = short + 3 * words.count
        var line = "", used = 0
        // Dim is as good as white on a light page in VS Code: its grey.
        let (dim, plain) = inCode ? ("\u{1B}[90m", "\u{1B}[39m") : ("\u{1B}[2m", "\u{1B}[22m")
        buttons = []
        if let question {
            // The keys that answer are always in view: what gives way is the text before them.
            let choices = question.choices.map(\.label).joined(separator: "  ")
            let text = Self.plain(question.text), left = columns - choices.count - 4
            let shown = text.count <= left ? text + "  " : left > 8 ? String(text.prefix(left - 1)) + "…  " : ""
            line = " " + String((shown + choices).prefix(columns - 1))
            var at = 1 + shown.count
            for choice in question.choices {
                buttons.append((at - 1..<at + choice.label.count + 1, choice.key))
                at += choice.label.count + 2
            }
        } else if let note, note.count > room {
            // What it has to say goes before the name. The words come back with the next key or tap.
            line = " " + String(Self.plain(note).prefix(columns - 1))
        } else {
            let said = note.map { "  " + String(Self.plain($0).prefix(room)) } ?? ""
            // A long name is cut for the words to stay: a tap has no other way to them.
            let space = columns - state.count - said.count - short - 6
            if note == nil, name.count > space, space >= 8 { name = name.prefix(space - 1) + "…" }
            used = 3 + name.count + state.count + said.count
            line = used <= columns ? "\u{1B}[1m \(name)\u{1B}[22m\(dim)  \(state)\(plain)" + said : String(" \(name)  \(state)".prefix(columns))
            let width = used + 3 + long <= columns ? long : short
            if used + 3 + width <= columns {
                var at = columns - 1 - width
                line += String(repeating: " ", count: at - used)
                for (index, word) in words.enumerated() {
                    let key = width == long ? word.0 + " " : "", length = key.count + word.1.count
                    line += (index > 0 ? "  " : "") + (key.isEmpty ? "" : dim + key + plain) + word.1
                    buttons.append((at - 1..<at + length + 1, word.2))
                    at += length + 2
                }
            }
        }
        guard line != status else { return }
        status = line
        PaneTerminal.write("\u{1B}7\u{1B}[\(screen.rows + 1);1H\u{1B}[0m\u{1B}[2K\(line)\u{1B}[0m\u{1B}8")
    }

    /// The loop goes round once more, and draws.
    private func wake() {
        dirty = true
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    // MARK: Input

    private var waiting: [PaneInput] = []
    /// The view follows the mouse, in a loop inside `handle`.
    private var tracking = false
    private var released = false
    /// The next turn of the loop takes one more.
    private var pumping = false
    private var mouse = (x: 0, y: 0, shift: false), mouseInCells = false
    private var clicks = (count: 0, at: Date.distantPast, x: 0, y: 0)

    private func take(_ new: [PaneInput]) {
        // What the terminal answers is for the frame, whatever else waits.
        for input in new {
            switch input {
            case .ready:
                if !answered { answered = true }
                frameSent = nil
            case .background(let color):
                guard color != background || recoloured else { continue }
                (background, recoloured) = (color, false)
                // It says more than light or dark does: Ghostty's own is dark, and it says light on a light Mac.
                look(dark: color.isDark)
                layOut()
            case .picture(let word) where !started: showsPictures = word == "OK"
            case .picture(let word) where word != "OK": picturesLost()
            case .picture: break
            case .cells:
                // iTerm2 says it never tells pixels, and once asked to, it tells points.
                PaneTerminal.write("\u{1B}[?1016l\u{1B}[?1006h")
                mouseInCells = true
            case .cell(let width, let height):
                guard cell == nil || cell! != (width, height) else { continue }
                cell = (width, height)
                layOut()
            case .version(let name): version = name
            case .closed:
                gone = true
                return closedFromOutside()
            case .mouse(let kind, let x, let y, let shift, let held) where mouseInCells:
                // The middle of the cell.
                guard let cell = screen?.cell else { continue }
                waiting.append(.mouse(kind, x: Int((Double(x) + 0.5) * cell.width), y: Int((Double(y) + 0.5) * cell.height), shift: shift, held: held))
            default: waiting.append(input)
            }
        }
        pumpNext()
    }

    /// One at a time, each in a turn of the loop of its own, as AppKit does: undo counts a turn as one step.
    private func pump() {
        guard let input = waiting.first, !done else { return }
        if tracking {
            guard !released else { return }
            // The button is up as soon as anything else happens: a lost release never holds the keyboard.
            if case .mouse(let kind, let x, let y, let shift, _) = input, kind != .down {
                waiting.removeFirst()
                mouse = (x, y, shift)
                released = kind == .up
                post(released ? .leftMouseUp : .leftMouseDragged)
            } else {
                released = true
                post(.leftMouseUp)
            }
        } else {
            waiting.removeFirst()
            if case .mouse(.down, _, _, _, _) = input { pumpNext() }
            if case .wheel(var rows) = input {
                // All that came of a scroll is one step.
                while case .wheel(let more)? = waiting.first {
                    rows += more
                    waiting.removeFirst()
                }
                // VS Code tells a third of the way the fingers went, as most programs go three lines at a time.
                scroll(inCode ? rows * 3 : rows)
            } else {
                screen?.arrive()
                scrolled = 0
                handle(input)
            }
            dirty = true
        }
        pumpNext()
    }

    private func pumpNext() {
        guard !waiting.isEmpty, !pumping else { return }
        pumping = true
        // A timer, not a block: a block may run in this same turn, before undo has closed its step.
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pumping = false
                self?.pump()
            }
        }, forMode: .common)
    }

    private func handle(_ input: PaneInput) {
        // A click in the last row is the key it stands for.
        if case .mouse(.down, let x, let y, _, _) = input, let screen, Double(y) >= Double(screen.rows) * screen.cell.height {
            message = nil
            if let button = buttons.first(where: { $0.columns.contains(Int(Double(x) / screen.cell.width)) }) { handle(.key(button.key)) }
            return
        }
        if let question {
            guard let answer = question.keys[Self.name(input)] else { return }
            self.question = nil
            return question.handle(NSApplication.ModalResponse(NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + answer))
        }
        switch input {
        case .text(let text):
            message = nil
            // A list opens at a `/` or an `@` typed alone; a slow line brings it together with what follows.
            var pieces: [String] = []
            for character in text {
                if let last = pieces.last, !["/", "@"].contains(last), !"/@".contains(character) {
                    pieces[pieces.count - 1].append(character)
                } else {
                    pieces.append(String(character))
                }
            }
            for piece in pieces { act { typed.insertText(piece, replacementRange: typed.selectedRange()) } }
        case .paste(let text):
            act {
                typed.breakUndoCoalescing()
                typed.insertText(text, replacementRange: typed.selectedRange())
                typed.breakUndoCoalescing()
            }
        case .key(let name):
            message = nil
            press(name)
        case .mouse(.down, let x, let y, let shift, let held):
            guard let screen else { return }
            message = nil
            let again = clicks.at.timeIntervalSinceNow > -NSEvent.doubleClickInterval && abs(clicks.x - x) + abs(clicks.y - y) < Int(screen.cell.height) / 2
            clicks = (again ? clicks.count + 1 : 1, Date(), x, y)
            mouse = (x, y, shift)
            guard let down = event(.leftMouseDown) else { return }
            if let field = textView.pageField {
                let at = field.view.convert(down.locationInWindow, from: nil)
                // As in the app: a click elsewhere keeps the note, and does nothing else.
                guard field.view.bounds.contains(at) else { return _ = keepNote() }
                if let trash = field.trashButton, trash.frame.contains(at) { return trash.performClick(nil) }
            }
            let copies = textView.copyBoard.changeCount
            // A press on the selection would begin a drag of its text, which only a window can do.
            // One on a task's box, with no key held, ticks it and leaves the selection as it is.
            let onBox = !shift && !held && textView.pageField == nil && textView.taskBox(at: textView.convert(down.locationInWindow, from: nil)) != nil
            if clicks.count == 1, !shift, !onBox { typed.setSelectedRange(NSRange(location: typed.selectedRange().location, length: 0)) }
            NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
            (tracking, released) = (true, false)
            if let field = textView.pageField { field.input.mouseDown(with: down) } else { textView.paneMouseDown(with: down, onBox: onBox) }
            tracking = false
            if textView.copyBoard.changeCount != copies, let code = textView.copyBoard.string(forType: .string) { copied(code) }
        case .focus(let on):
            focused = on
            // As a tab that comes to the front does.
            if on { document.fileMayHaveChanged() }
            // Another theme may be as light or as dark as the last: nothing tells.
            if on { PaneTerminal.write(Self.askBackground) }
        case .dark(let dark):
            recoloured = true
            if background == nil {
                look(dark: dark)
                layOut()
            }
            // At the start it was asked already, and an answer that comes once Plain is gone would stay in the shell.
            if started { PaneTerminal.write(Self.askBackground) }
        default: break
        }
    }

    /// The window's own, not only the app's: macOS may change its theme at the same moment, and the
    /// window, never on screen, then went on with the old one: white text on a light page.
    private func look(dark: Bool) {
        let look = NSAppearance(named: dark ? .darkAqua : .aqua)
        (NSApp.appearance, window.appearance) = (look, look)
    }

    /// A key's name, for a question: a letter typed is one too.
    private static func name(_ input: PaneInput) -> String {
        switch input {
        case .text(let text): return text.lowercased()
        case .key(let name): return name
        default: return ""
        }
    }

    private func event(_ type: NSEvent.EventType) -> NSEvent? {
        guard let screen else { return nil }
        // A terminal keeps the pointer inside the pane: at its top edge, a drag goes on above the page.
        let y = type == .leftMouseDragged && mouse.y <= 0 ? -Int(screen.cell.height) : mouse.y
        let point = editor.convert(NSPoint(x: CGFloat(mouse.x) / screen.scale, y: CGFloat(y) / screen.scale), to: nil)
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: mouse.shift ? .shift : [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: clicks.count, pressure: type == .leftMouseUp ? 0 : 1)
    }

    private func post(_ type: NSEvent.EventType) {
        if let event = event(type) { NSApp.postEvent(event, atStart: false) }
    }

    /// By rows of the pane, and by whole pixels: what is already on screen then only moves.
    private func scroll(_ rows: Int) {
        guard let screen, question == nil else { return }
        textView.userScrolled()
        let clip = editor.contentView, before = clip.bounds.origin.y
        var bounds = clip.bounds
        bounds.origin.y += CGFloat(rows) * screen.cell.height / screen.scale
        var origin = clip.constrainBoundsRect(bounds).origin
        origin.y = (origin.y * screen.scale).rounded() / screen.scale
        clip.scroll(to: origin)
        editor.reflectScrolledClipView(clip)
        scrolled += Int(((clip.bounds.origin.y - before) * screen.scale).rounded())
    }

    // MARK: Keys

    /// What the keys go to: the text, or the field of a note while one is open.
    private var typed: NSTextView { textView.pageField?.input ?? textView }

    private func act(_ action: () -> Void) {
        if textView.pageField == nil { textView.driven(action) } else { action() }
    }

    private func press(_ name: String) {
        // A note being typed has an undo of its own.
        let undo = textView.pageField == nil ? document.undoManager : typed.undoManager
        switch name {
        case "ctrl+n", "alt+cmd+m": addNote()
        case "ctrl+t", "alt+cmd+t": insertTable()
        case "ctrl+g", "shift+cmd+d": send()
        case "ctrl+s", "cmd+s": if keepNote() { save() }
        case "ctrl+q", "cmd+q", "cmd+w": close()
        // VS Code keeps ctrl+q.
        case "ctrl+w" where inCode: close()
        case "ctrl+z", "cmd+z": act { undo?.undo() }
        case "ctrl+shift+z", "shift+cmd+z", "ctrl+y": act { undo?.redo() }
        case "ctrl+c", "cmd+c": copySelection()
        case "ctrl+x", "cmd+x":
            guard typed.selectedRange().length > 0 else { return }
            copySelection()
            act { typed.delete(nil) }
        case "cmd+b" where textView.pageField == nil: textView.driven { textView.run(.bold) }
        case "cmd+i" where textView.pageField == nil: textView.driven { textView.run(.italic) }
        case "escape":
            // The field goes, the text as it was; or a list. Nothing else has a use for it.
            if textView.pageField != nil || textView.slash != nil || textView.mention != nil {
                typed.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }
        case "enter", "alt+enter":
            if textView.pageField != nil { return _ = keepNote() }
            // The box of a conflict that was clicked takes them.
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: name == "enter" ? [] : .option, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36)
            if let event, textView.conflictBoxes?.key(event) == true { return }
            textView.driven { textView.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        default:
            if let commands = Self.commands[name] {
                act { for command in commands { typed.doCommand(by: command) } }
            } else if missing.remove(name) != nil {
                message = "Not in the pane yet"
            }
        }
    }

    /// The keys of the app's menus. One the pane does nothing with is said once.
    private lazy var missing: Set<String> = {
        let named = [NSUpArrowFunctionKey: "up", NSDownArrowFunctionKey: "down", NSLeftArrowFunctionKey: "left",
                     NSRightArrowFunctionKey: "right", NSBackspaceCharacter: "backspace"]
        func keys(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item -> [String] in
                if let submenu = item.submenu { return keys(submenu) }
                guard let code = item.keyEquivalent.unicodeScalars.first else { return [] }
                let held: [(NSEvent.ModifierFlags, String)] = [(.control, "ctrl+"), (.option, "alt+"), (.shift, "shift+"), (.command, "cmd+")]
                return [held.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1).joined()
                    + (named[Int(code.value)] ?? item.keyEquivalent.lowercased())]
            }
        }
        return Set(keys(AppDelegate().buildMenu()))
    }()

    // MARK: Note, Table, Send

    private func addNote() {
        guard keepNote() else { return }
        guard textView.noteSpot() != nil else {
            return message = document.content.isYAML ? "No notes in YAML" : "A note cannot go here"
        }
        textView.driven { textView.addNote(nil) }
    }

    /// The note being typed goes in the text, as Return does. False when it cannot: its field stays, and the
    /// status line says why.
    private func keepNote() -> Bool {
        guard let field = textView.pageField else { return true }
        guard field.finish(keepOpenOnFailure: true) else {
            message = field.input.string.contains("--") ? "A note cannot hold --" : "Its place in the text is gone: copy it, then Esc"
            return false
        }
        textView.closeNoteEditor()
        return true
    }

    private func insertTable() {
        guard keepNote() else { return }
        guard textView.validateMenuItem(NSMenuItem(title: "", action: #selector(EditorTextView.insertTable(_:)), keyEquivalent: "")) else {
            return message = document.content.isYAML ? "No tables in YAML" : "A table cannot go here"
        }
        textView.driven { textView.insertTable(nil) }
    }

    /// From the press of Send until it went or did not.
    private var sending = false

    private func send() {
        guard !sending, !closing, keepNote() else { return }
        guard document.conflicts.isEmpty else { return message = "Conflicts are still open. Nothing sent." }
        guard hasEdits else { return handOff() }
        save { [weak self] saved in
            if saved { self?.handOff() } else if self?.message == nil { self?.message = "Not saved, so nothing sent." }
        }
    }

    private func handOff() {
        guard let url = document.fileURL else { return }
        let path = document.seenPath ?? SeenStore.path(of: url), text = document.content.snapshot(), yaml = document.content.isYAML
        func go(to agent: PaneSend.Agent?) {
            sending = true
            message = "Sending…"
            DispatchQueue.global(qos: .userInitiated).async {
                let words = PaneSend.send(path: path, text: text, yaml: yaml, to: agent)
                DispatchQueue.main.async { [weak self] in
                    self?.sending = false
                    self?.message = words
                }
            }
        }
        sending = true
        message = "Sending…"
        DispatchQueue.global(qos: .userInitiated).async {
            let agents = PaneSend.agents(file: path)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sending = false
                guard agents.count > 1 else { return go(to: agents.first) }
                // Nobody to ask, or another question is open.
                guard !self.closing, !self.done, self.question == nil else { return self.message = "Nothing sent" }
                self.message = nil
                let alike = Set(agents.map(\.writer.agent)).count < agents.count
                let width = max(6, ((self.screen?.columns ?? 80) - 16) / agents.count - 6)
                let names = agents.enumerated().map { index, agent in
                    "\(index + 1) " + (alike && !agent.title.isEmpty ? String(Self.plain(agent.title).prefix(width)) : agent.writer.agentName)
                }
                self.ask("Send to which one?", ["Cancel"] + names) { [weak self] answer in
                    let index = answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                    guard index > 0, self?.closing == false else { self?.message = "Nothing sent"; return }
                    go(to: agents[index - 1])
                }
            }
        }
    }

    /// What each key does in a text of the Mac. ⇧ with a key that moves the caret selects.
    private static let commands: [String: [Selector]] = {
        typealias R = NSResponder
        var commands: [String: [Selector]] = [
            "shift+enter": [#selector(R.insertLineBreak(_:))], "ctrl+enter": [#selector(R.insertLineBreak(_:))],
            "tab": [#selector(R.insertTab(_:))], "shift+tab": [#selector(R.insertBacktab(_:))],
            "backspace": [#selector(R.deleteBackward(_:))], "shift+backspace": [#selector(R.deleteBackward(_:))],
            "ctrl+h": [#selector(R.deleteBackward(_:))],
            "alt+backspace": [#selector(R.deleteWordBackward(_:))], "cmd+backspace": [#selector(R.deleteToBeginningOfLine(_:))],
            // What a terminal may send for ⌘⌫, as a shell takes it.
            "ctrl+u": [#selector(R.deleteToBeginningOfLine(_:))],
            "delete": [#selector(R.deleteForward(_:))], "ctrl+d": [#selector(R.deleteForward(_:))],
            "alt+delete": [#selector(R.deleteWordForward(_:))], "ctrl+k": [#selector(R.deleteToEndOfParagraph(_:))],
            "home": [#selector(R.scrollToBeginningOfDocument(_:))], "end": [#selector(R.scrollToEndOfDocument(_:))],
            "pageup": [#selector(R.scrollPageUp(_:))], "pagedown": [#selector(R.scrollPageDown(_:))],
            "cmd+a": [#selector(R.selectAll(_:))],
        ]
        let moves: [(String, Selector, Selector)] = [
            ("left", #selector(R.moveLeft(_:)), #selector(R.moveLeftAndModifySelection(_:))),
            ("right", #selector(R.moveRight(_:)), #selector(R.moveRightAndModifySelection(_:))),
            ("up", #selector(R.moveUp(_:)), #selector(R.moveUpAndModifySelection(_:))),
            ("down", #selector(R.moveDown(_:)), #selector(R.moveDownAndModifySelection(_:))),
            ("alt+left", #selector(R.moveWordLeft(_:)), #selector(R.moveWordLeftAndModifySelection(_:))),
            ("alt+right", #selector(R.moveWordRight(_:)), #selector(R.moveWordRightAndModifySelection(_:))),
            ("cmd+left", #selector(R.moveToLeftEndOfLine(_:)), #selector(R.moveToLeftEndOfLineAndModifySelection(_:))),
            ("cmd+right", #selector(R.moveToRightEndOfLine(_:)), #selector(R.moveToRightEndOfLineAndModifySelection(_:))),
            ("cmd+up", #selector(R.moveToBeginningOfDocument(_:)), #selector(R.moveToBeginningOfDocumentAndModifySelection(_:))),
            ("cmd+down", #selector(R.moveToEndOfDocument(_:)), #selector(R.moveToEndOfDocumentAndModifySelection(_:))),
            ("ctrl+a", #selector(R.moveToBeginningOfParagraph(_:)), #selector(R.moveToBeginningOfParagraphAndModifySelection(_:))),
            ("ctrl+e", #selector(R.moveToEndOfParagraph(_:)), #selector(R.moveToEndOfParagraphAndModifySelection(_:))),
        ]
        for (name, move, select) in moves {
            commands[name] = [move]
            var held = name.split(separator: "+").map(String.init)
            held.insert("shift", at: held.first == "cmd" ? 0 : held.count - 1)
            commands[held.joined(separator: "+")] = [select]
        }
        commands["alt+up"] = [#selector(R.moveBackward(_:)), #selector(R.moveToBeginningOfParagraph(_:))]
        commands["alt+down"] = [#selector(R.moveForward(_:)), #selector(R.moveToEndOfParagraph(_:))]
        commands["alt+shift+up"] = [#selector(R.moveParagraphBackwardAndModifySelection(_:))]
        commands["alt+shift+down"] = [#selector(R.moveParagraphForwardAndModifySelection(_:))]
        return commands
    }()

    private func copySelection() {
        let range = typed.selectedRange()
        if range.length > 0 { copied((typed.string as NSString).substring(with: range)) }
    }

    /// To the clipboard of the device that shows the terminal, which may not be this Mac.
    private func copied(_ text: String) {
        // iTerm2 refuses a copy from a program unless its settings allow it, and stops drawing under the
        // notice that says so. On this Mac there is no need to ask it.
        if version.hasPrefix("iTerm2"), ProcessInfo.processInfo.environment["SSH_CONNECTION"] == nil {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } else {
            PaneTerminal.write("\u{1B}]52;c;\(Data(text.utf8).base64EncodedString())\u{1B}\\")
        }
        message = "Copied"
    }

    // MARK: Save and close

    /// By the bytes too: NSDocument counts a key only once its turn of the loop has ended.
    private var hasEdits: Bool { document.isDocumentEdited || document.bytesForSave() != document.diskVersion }

    private var afterSave: ((Bool) -> Void)?

    private func save(then: ((Bool) -> Void)? = nil) {
        afterSave = then
        // What is typed next is an edit of its own, or the document would still count as saved.
        textView.breakUndoCoalescing()
        document.save(withDelegate: self, didSave: #selector(document(_:didSave:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let then = afterSave
        afterSave = nil
        then?(didSave)
        wake()
    }

    private func close() {
        guard keepNote() else { return }
        guard hasEdits else { return done = true }
        ask("Save “\(document.fileURL?.lastPathComponent ?? "")” before closing?", ["Cancel", "Save", "Discard"]) { [weak self] answer in
            if answer == .alertSecondButtonReturn { self?.save { if $0 { self?.done = true } } }
            if answer == .alertThirdButtonReturn { self?.done = true }
        }
    }

    // MARK: Closed from outside

    /// The pane is closing from outside: nothing is saved to the file nor sent any more.
    private var closing = false

    /// Edits of an earlier pane on this file, which was closed before they were saved.
    private(set) var recovered: URL?

    private static func recoveries(of document: Document) -> [URL] {
        guard let url = document.fileURL else { return [] }
        let folder = recoveryFolder(url)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().map { folder.appendingPathComponent($0) }.filter { getxattr($0.path, told, nil, 0, 0, 0) < 0 }
    }

    private static let told = "com.clementrog.plain.told"

    /// Beside what this build remembers of files, one folder for each file.
    private static func recoveryFolder(_ url: URL) -> URL {
        let hash = SHA256.hash(data: Data(SeenStore.path(of: url).utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return SeenStore.folder.deletingLastPathComponent().appendingPathComponent("Recovered").appendingPathComponent(hash)
    }

    /// The pane was closed, or the terminal went: the file stays as it is, and what was not saved goes
    /// into a copy. The next pane on the file says where.
    private func closedFromOutside() {
        guard !done else { return }
        closing = true
        // Typed before it closed: kept too. But nothing is saved to the file any more.
        for input in waiting {
            switch input {
            case .key("ctrl+s"), .key("cmd+s"), .key("ctrl+q"), .key("cmd+q"), .key("cmd+w"): break
            case .text, .paste, .key: handle(input)
            default: break
            }
        }
        done = true
        // A note half typed too, or after the text when it cannot go in it.
        var rest = Data()
        if let field = textView.pageField, !field.finish(keepOpenOnFailure: true) {
            rest = Data("\n\nA note that was not finished: \(field.input.string)\n".utf8)
        }
        textView.closeNoteEditor()
        if hasEdits || !rest.isEmpty, let url = document.fileURL {
            let folder = Self.recoveryFolder(url)
            let time = DateFormatter()
            time.locale = Locale(identifier: "en_US_POSIX")
            time.dateFormat = "yyyy-MM-dd HH.mm.ss"
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Two panes on one file may close at once: each has its own copy.
            let copy = folder.appendingPathComponent("\(time.string(from: Date())) \(getpid()) \(url.lastPathComponent)")
            FileManager.default.createFile(atPath: copy.path, contents: document.bytesForSave() + rest, attributes: [.posixPermissions: 0o600])
        }
        if tracking { post(.leftMouseUp) }
    }

    /// The terminal could not take a picture, or let one go: everything is sent again, once a second at most.
    private func picturesLost() {
        guard lost.timeIntervalSinceNow < -1 else { return }
        lost = Date()
        layOut()
    }
    private var lost = Date.distantPast
}
