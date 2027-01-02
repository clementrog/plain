import AppKit
import PlainKit

/// `Plain --tour <folder> <elements.md> [themes | yours]`: drives the real app through a fixed list of states and saves a
/// picture of the whole window in each, title bar and tabs included, with an `index.txt` that says what
/// each shows. For design work. It takes the keyboard and the front of the screen, so it runs only in a
/// test Mac (scripts/testmac.sh) and refuses anywhere else. It writes only the pictures and `index.txt`
/// in <folder>; the files it shows are made in a temp folder, removed at the end. It never judges the
/// looks: it exits 1 when a state could not be reached, and names it. With `themes`, only what a theme colours, in each
/// theme: see Tour+Themes.swift. With `yours`, the windows that make and add a theme: see Tour+Yours.swift.
@MainActor
final class Tour {
    /// Why the tour must not run here, or nil. Checked before the app starts.
    nonisolated static func refusal(_ arguments: [String]) -> String? {
        guard arguments.count == 2 || [["themes"], ["yours"]].contains(arguments.dropFirst(2)) else { return "usage: Plain --tour <empty folder> <samples/elements.md> [themes | yours]" }
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0, present == 1 else {
            return "Plain --tour runs only in a test Mac, it takes the keyboard and the screen: scripts/testmac.sh <log> --tour <folder> samples/elements.md"
        }
        guard Bundle.main.bundleIdentifier == "com.clementrog.plain.dev" else { return "Plain --tour runs only on the dev build (./build.sh --dev)" }
        let folder = arguments[0]
        if let inside = try? FileManager.default.contentsOfDirectory(atPath: folder), !inside.isEmpty {
            return "Plain --tour: \(folder) is not empty, give it a new folder"
        }
        guard FileManager.default.isReadableFile(atPath: arguments[1]) else { return "Plain --tour: cannot read \(arguments[1])" }
        return nil
    }

    private let out: URL
    private let elements: String
    private let only: String?
    let driver = SelfTest(only: [])
    private var lines: [String] = []
    private var missed: [String] = []
    private var number = 0

    init(arguments: [String]) {
        out = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        elements = (try? String(contentsOfFile: arguments[1], encoding: .utf8)) ?? ""
        only = arguments.dropFirst(2).first
        // A caret that does not blink, so every picture shows it.
        UserDefaults.standard.register(defaults: ["NSTextInsertionPointBlinkPeriodOn": 1_000_000.0,
                                                  "NSTextInsertionPointBlinkPeriodOff": 0.0])
    }

    func start() {
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 600)
        watchdog.setEventHandler {
            print("TOUR: TIMEOUT after 600 s")
            exit(3)
        }
        watchdog.resume()
        driver.listen()
        Task { @MainActor in
            await self.run()
            withExtendedLifetime(watchdog) {}
        }
    }

    // MARK: Pictures

    typealias FromArray = @convention(c) (CGRect, CFArray, CGWindowImageOption) -> Unmanaged<CGImage>?

    /// CGWindowListCreateImageFromArray: gone from the macOS 26 SDK, still in the system. A process may
    /// take a picture of its own windows with it without the Screen Recording permission.
    nonisolated static let fromArray: FromArray? = {
        guard let library = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let symbol = dlsym(library, "CGWindowListCreateImageFromArray") else { return nil }
        return unsafeBitCast(symbol, to: FromArray.self)
    }()

    /// Every window of this app on screen, front to back, composited with their shadows: the window with
    /// its sheet, popovers and menus, and nothing of other apps.
    private func picture() -> CGImage? {
        let pid = Int(getpid())
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ours = all.filter { ($0[kCGWindowOwnerPID as String] as? Int) == pid }
        let ids = ours.compactMap { $0[kCGWindowNumber as String] as? Int }
        guard let fromArray = Self.fromArray, !ids.isEmpty else { return nil }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = pointers.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) }
        guard let array else { return nil }
        return fromArray(.null, array, [.bestResolution])?.takeRetainedValue()
    }

    private func save(_ image: CGImage, as name: String) -> Bool {
        let url = out.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// The next picture: taken now, named in order, with its line in index.txt.
    @discardableResult
    func shoot(_ slug: String, _ what: String) -> Bool {
        number += 1
        let name = String(format: "%02d-%@.png", number, slug)
        guard let image = picture(), save(image, as: name) else {
            missed.append("\(name) (no picture)")
            print("TOUR: could not take \(name)")
            return false
        }
        lines.append("\(name)\t\(what)")
        print("TOUR: \(name) \(image.width)x\(image.height)  \(what)")
        return true
    }

    /// A state that could not be reached: its number is kept, so the names stay the same from run to run.
    func miss(_ slug: String, _ why: String) {
        number += 1
        let name = String(format: "%02d-%@.png", number, slug)
        missed.append("\(name): \(why)")
        print("TOUR: could not reach \(name): \(why)")
    }

    /// The window's size in every picture. Another tab of the window takes the size of the one in front.
    nonisolated static let size = NSSize(width: 1100, height: 800)

    private func state(_ slug: String, _ what: String, _ reached: Bool, _ why: @autoclosure () -> String,
                       size: NSSize = Tour.size, settle: Double = 0.4) async {
        if let window = NSApp.mainWindow, window.frame.size != size {
            if size == Self.size { print("TOUR: the window was \(window.frame.size), set back to \(Self.size)") }
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            await driver.drain()
        }
        await driver.pause(settle)
        if reached { shoot(slug, what) } else { miss(slug, why()) }
    }

    // MARK: Helpers

    func appearance(_ dark: Bool) async {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await driver.pause(0.5)
    }

    func front(_ document: Document) async {
        driver.window(document)?.makeKeyAndOrderFront(nil)
        if let view = document.editorController?.textView { driver.window(document)?.makeFirstResponder(view) }
        await driver.drain()
        await driver.pause(0.3)
    }

    func caret(at position: Int, in document: Document, length: Int = 0) async {
        let view = driver.textView(document)
        view.setSelectedRange(NSRange(location: position, length: length))
        view.scrollRangeToVisible(view.selectedRange())
        await driver.drain()
    }

    /// The pointer over a point of the window, as a real move over it reaches the text view.
    func hover(at point: NSPoint, in document: Document) async {
        guard let window = driver.window(document),
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        driver.textView(document).mouseMoved(with: event)
        await driver.drain()
    }

    func close(_ document: Document) async {
        if let window = driver.window(document), let sheet = window.attachedSheet { window.endSheet(sheet) }
        document.updateChangeCount(.changeCleared)
        document.close()
        await driver.drain()
    }

    private func noteDesigns() async {
        let words = "Would this fit better in the spring review? Ask the team before we commit, and keep only the questions that help us decide what to ship in March."
        let comments = [
            Notes.comment(words),
            Notes.comment("Add the source and the actual numbers for the last three months. Ask which month readers came back most often, and give one reason why."),
            Notes.comment("Keep this as the last question."),
        ]
        let simple = """
        # Questions for Thursday

        1. Who should see the first edition, and where do they already spend their mornings?

        2. Which promise in the plan could a reader check for themselves?\(comments[0])

        3. What have readers come back to this year, and why that one?
        """
        let withMargin = """
        # Questions for Thursday

        These questions are for the team to work through before we pick a date for the first edition.

        1. Who should see the first edition, and where do they already spend their mornings?

        2. Which promise in the plan could a reader check for themselves?\(comments[0])

        3. What have readers come back to this year, and why that one?\(comments[1])

        4. What do we plan to publish in the first week, and what can wait until the second?

        5. Who decides if we take on another idea in April?\(comments[2])
        """
        let originalFont = PlainEditorView.font, originalSize = PlainEditorView.fontSize
        PlainEditorView.font = .systemSans
        PlainEditorView.fontSize = 16
        defer {
            Notes.restoreMargin(from: nil)
            PlainEditorView.font = originalFont
            PlainEditorView.fontSize = originalSize
        }

        func prepare(_ document: Document, _ window: NSWindow, size: NSSize) async {
            await front(document)
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            await caret(at: 0, in: document)
        }
        func capture(_ slug: String, _ description: String, window: NSWindow, size: NSSize,
                     dark: Bool, reached: @autoclosure () -> Bool, reason: String) async {
            await driver.pause(0.4)
            let appearance = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            guard window.isVisible, window.frame.size == size, appearance == (dark ? .darkAqua : .aqua) else {
                return miss(slug, "the capture window did not have the requested size or appearance")
            }
            if reached() { shoot(slug, description) } else { miss(slug, reason) }
        }
        let themes = [(false, "light"), (true, "dark")]
        let boxSize = NSSize(width: 1200, height: 440)
        let marginSize = NSSize(width: 1200, height: 580)
        let file = driver.write("tour/note-box/launch-plan.md", simple)
        if let document = await driver.open(file), let window = driver.window(document) {
            await prepare(document, window, size: boxSize)
            let view = driver.textView(document)
            for (dark, name) in themes {
                await appearance(dark)
                await hover(at: NSPoint(x: 8, y: 30), in: document)
                if let mark = view.noteMarks.visibleMarks().first?.mark {
                    let center = view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil)
                    await driver.click(at: center, in: window)
                    await driver.until(2) { Notes.field?.isShown == true }
                    await capture("edit-a-note-\(name)", "The note open in the box over a dimmed page",
                                  window: window, size: boxSize, dark: dark,
                                  reached: Notes.field?.isShown == true
                                      && (Notes.field?.contentViewController as? Notes.Field)?.input.string == words
                                      && driver.editor(document).subviews.contains { $0 is NoteDim },
                                  reason: "the note field or dim view was missing")
                    await driver.press(.escape)
                    await driver.until(2) { Notes.field == nil && !self.driver.editor(document).subviews.contains { $0 is NoteDim } }
                    await hover(at: center, in: document)
                    await capture("hover-a-note-\(name)", "The read-only card over its note mark",
                                  window: window, size: boxSize, dark: dark, reached: view.noteMarks.isShowingCard,
                                  reason: "the hover card was missing")
                } else {
                    miss("edit-a-note-\(name)", "no visible note mark")
                    miss("hover-a-note-\(name)", "no visible note mark")
                }
            }
            await close(document)
        } else {
            for (_, name) in themes {
                miss("edit-a-note-\(name)", "launch-plan.md did not open")
                miss("hover-a-note-\(name)", "launch-plan.md did not open")
            }
        }

        let marginFile = driver.write("tour/note-margin/launch-plan.md", withMargin)
        if let document = await driver.open(marginFile), let window = driver.window(document) {
            await prepare(document, window, size: marginSize)
            let view = driver.textView(document), margin = view.noteMarks.margin
            await driver.press("m", [.control, .command])
            for (dark, name) in themes {
                await appearance(dark)
                let rowsReady = await driver.until(2) { margin.frames.count == 3 }
                guard rowsReady, let first = margin.frames.first,
                      let second = view.noteMarks.visibleMarks().dropFirst().first else {
                    miss("note-margin-\(name)", "three notes and their marks were not visible")
                    miss("edit-a-note-in-the-margin-\(name)", "three notes and their marks were not visible")
                    continue
                }
                let mark = view.convert(NSPoint(x: second.mark.midX, y: second.mark.midY), to: nil)
                await hover(at: mark, in: document)
                await capture("note-margin-\(name)", "Three margin notes, the second expanded on hover",
                              window: window, size: marginSize, dark: dark,
                              reached: view.noteMarks.hasMargin && margin.frames.count == 3
                                  && margin.isActive(second.note.range.location) && !margin.isTruncated(second.note)
                                  && margin.frames[1].height > 52 && margin.field == nil,
                              reason: "the second margin note did not expand beyond two lines")

                await driver.click(at: view.convert(NSPoint(x: first.midX, y: first.minY + 10), to: nil), in: window)
                await driver.until(2) { margin.field?.input.string == words }
                await capture("edit-a-note-in-the-margin-\(name)", "The first margin note open in place",
                              window: window, size: marginSize, dark: dark,
                              reached: margin.field?.input.string == words && margin.field?.input === window.firstResponder
                                  && Notes.field == nil && !driver.editor(document).subviews.contains { $0 is NoteDim },
                              reason: "the in-place editor did not open with focus")
                if margin.field != nil {
                    await driver.press(.escape)
                    await driver.until(2) { margin.field == nil }
                }
            }
            Notes.restoreMargin(from: nil)
            await close(document)
        } else {
            for (_, name) in themes {
                miss("note-margin-\(name)", "launch-plan.md did not open")
                miss("edit-a-note-in-the-margin-\(name)", "launch-plan.md did not open")
            }
        }
        await appearance(false)
    }

    private func bar(_ document: Document) -> String { document.editorController?.titleView.summary ?? "" }

    // MARK: The tour

    private func run() async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: driver.folder, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        await driver.until(4) { NSApp.isActive }
        await driver.closeAll()
        await appearance(false)

        if only == "themes" { await themes() } else if only == "yours" { await yours() } else { await tour() }

        try? FileManager.default.removeItem(at: driver.folder)
        try? FileManager.default.removeItem(at: SeenStore.folder)
        let scale = NSScreen.main?.backingScaleFactor ?? 0
        let header = "Plain --tour, \(About.version) (\(About.build)), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), "
            + "screen scale \(scale)x. Each picture is the whole window, title bar and tabs included, with its sheets, popovers and menus."
        let missing = missed.map { "NOT REACHED\t\($0)" }
        try? ([header] + lines + missing).joined(separator: "\n").appending("\n")
            .write(to: out.appendingPathComponent("index.txt"), atomically: true, encoding: .utf8)
        if missed.isEmpty {
            print("TOUR: \(lines.count) pictures in \(out.path)")
            exit(0)
        }
        print("TOUR: \(lines.count) pictures in \(out.path), \(missed.count) states not reached: \(missed.joined(separator: "; "))")
        exit(1)
    }

    private func tour() async {
        // 1. One window, three tabs.
        let elementsURL = driver.write("tour/elements.md", elements)
        let planURL = driver.write("tour/plan.md", Self.plan)
        let handoffURL = driver.write("tour/handoff.md", Self.handoff)
        guard let sample = await driver.open(elementsURL), let plan = await driver.open(planURL),
              let handoff = await driver.open(handoffURL), let window = driver.window(sample) else {
            return miss("window-light", "the three files did not open")
        }
        await front(sample)
        window.setFrame(NSRect(origin: .zero, size: Self.size), display: true)
        window.center()
        await driver.pause(0.3)
        let tabs = Tabs.windows(of: window).count
        // The caret on the empty line under the first heading: no markers shown.
        await caret(at: driver.index(of: "# Heading one\n", in: sample, offset: 14), in: sample)
        let threeTabs = tabs == 3 && window.frame.size == Self.size
        let tabsWhy = "\(tabs) tabs, window \(window.frame.size)"
        await state("window-light", "One window, three tabs (elements.md, plan.md, handoff.md), samples/elements.md, System Mono, light",
                    threeTabs, tabsWhy)
        await appearance(true)
        await state("window-dark", "The same, dark", threeTabs, tabsWhy)
        await appearance(false)
        Fonts.choose(.sans)
        await driver.pause(0.3)
        await state("window-sans-light", "The same in System Sans, light", Theme.face == .sans, "System Sans not chosen")
        await appearance(true)
        await state("window-sans-dark", "The same in System Sans, dark", Theme.face == .sans, "System Sans not chosen")
        await appearance(false)
        Fonts.choose(.mono)
        await front(plan)
        await caret(at: 0, in: plan)
        await state("plan-light", "An agent's plan (plan.md): front matter, headings, list, code, table, quote, tasks, light",
                    NSApp.keyWindow === driver.window(plan), "plan.md did not come to the front")
        await appearance(true)
        await state("plan-dark", "The same, dark", NSApp.keyWindow === driver.window(plan), "plan.md did not come to the front")
        await appearance(false)

        // 2. The caret on a heading, a list line, a table cell; a selection over several lines.
        await front(sample)
        let heading = driver.index(of: "## Heading two", in: sample, offset: 8)
        await driver.click(on: heading, in: sample)
        await state("caret-heading", "The caret in a heading's text: its ## shown dimmed, its code and link drawn as elsewhere",
                    driver.caret(sample) == heading, "caret at \(driver.caret(sample)), want \(heading)")
        let item = driver.index(of: "- A list item", in: sample, offset: 8)
        await caret(at: item, in: sample)
        await driver.click(on: item, in: sample)
        await state("caret-list", "The caret on a list line: its - as typed, its bold drawn as elsewhere", driver.caret(sample) == item,
                    "caret at \(driver.caret(sample)), want \(item)")
        let cell = driver.index(of: "**Bold** cell", in: sample, offset: 3)
        await caret(at: cell, in: sample)
        await driver.click(on: cell, in: sample)
        await state("caret-table", "The caret in a table cell: the table's source shown, | and ** dimmed",
                    driver.caret(sample) == cell, "caret at \(driver.caret(sample)), want \(cell)")
        let quote = driver.index(of: "> A quote", in: sample)
        let codeEnd = driver.index(of: "func plain() {}", in: sample, offset: 15)
        await caret(at: quote, in: sample, length: codeEnd - quote)
        await state("selection", "A selection over several lines: a quote and a code block",
                    driver.textView(sample).selectedRange().length == codeEnd - quote, "no selection")

        // 3. A table's right-click menu.
        await tableMenu(sample)

        // 4. ⇧⌘O, the list of headings, then with "pl" typed.
        await front(plan)
        await caret(at: 0, in: plan)
        var headings: Commands.Palette? {
            Commands.shown?.isShown == true && Commands.shown?.inSections == true ? Commands.shown : nil
        }
        await driver.press(keyCode: 31, [.maskCommand, .maskShift])
        await driver.until(2) { headings != nil }
        await state("headings", "⇧⌘O: the palette's list of sections of plan.md", headings != nil, "⇧⌘O showed no list")
        await driver.type("pl")
        await driver.pause(0.2)
        let filtered = headings?.titles ?? []
        await state("headings-pl", "The list of sections with \"pl\" typed, the rest of the first in grey: \(filtered.joined(separator: ", "))",
                    headings != nil && !filtered.isEmpty && filtered.count < 10, "titles \(filtered)")
        await driver.press(.escape)
        await driver.until(2) { headings == nil }

        // 5. Notes: the field over a selection; a file with three notes; a note mark hovered.
        var field: Notes.Field? { Notes.field?.isShown == true ? Notes.field?.contentViewController as? Notes.Field : nil }
        let phrase = (Self.plan as NSString).range(of: "Leave notes and change marks out of the pages")
        await caret(at: phrase.location, in: plan, length: phrase.length)
        await driver.press("m", [.command, .option])
        await driver.until(2) { field != nil }
        await driver.pause(0.3)
        await driver.type("also the copy buttons")
        await state("note-field", "⌥⌘M over a selection: the note field, with text typed", field != nil, "⌥⌘M showed no field")
        await driver.press(.escape)
        await driver.until(2) { field == nil }
        await front(handoff)
        await caret(at: 0, in: handoff)
        let notes = handoff.content.notes.count
        await state("notes-three", "handoff.md: a file with three notes, light", notes == 3, "\(notes) notes")
        await appearance(true)
        await state("notes-three-dark", "The same, dark", notes == 3, "\(notes) notes")
        await appearance(false)
        let view = driver.textView(handoff)
        if let mark = view.noteMarks.visibleMarks().dropFirst(1).first?.mark {
            await hover(at: view.convert(NSPoint(x: mark.midX, y: mark.midY), to: nil), in: handoff)
        }
        await driver.pause(0.3)
        await state("note-hover", "The pointer over the second note's mark: its card", view.noteMarks.hovered != nil,
                    "no note mark under the pointer")
        await hover(at: NSPoint(x: 5, y: 5), in: handoff)
        await noteDesigns()

        // 6. What changed: a file rewritten on disk after it was seen.
        let statusURL = driver.write("tour/release-notes.md", Self.notesBefore)
        if let status = await driver.open(statusURL) {
            await front(status)
            await caret(at: 0, in: status)
            driver.rewrite(statusURL, Self.notesAfter, byRename: true)
            await driver.until(4) { status.content.string == Self.notesAfter && self.driver.editor(status).changeMarks.isCurrent }
            await driver.pause(0.3)
            let count = driver.editor(status).changeCount
            let title = status.editorController?.titleView.text ?? ""
            await state("changes", "release-notes.md rewritten on disk after it was seen: quiet marks only, no change in focus and no bar, \"\(title)\" after the file's name",
                        count > 0, "no change marked, text \(status.content.string == Self.notesAfter ? "reloaded" : "not reloaded")")
            await appearance(true)
            await state("changes-dark", "The same, dark", count > 0, "no change marked")
            await appearance(false)
            // ⌥⌘G opens the bar under the change, with its keys, at each window width.
            await driver.press(keyCode: 5, [.maskCommand, .maskAlternate])
            let active = driver.editor(status).changeMarks.cardActive
            await state("review-card", "⌥⌘G: the change in focus, its old words struck before it, the bar right under its line at the column's left (Keep selected), 1100 pt",
                        active, "the bar did not open")
            await state("review-card-wide", "The same in a window 1400 pt wide: the bar still under the line, at the column's left",
                        active, "the bar did not open", size: NSSize(width: 1400, height: 800))
            await appearance(true)
            await state("review-card-wide-dark", "The same, dark", active, "the bar did not open", size: NSSize(width: 1400, height: 800))
            await state("review-card-dark", "The bar under the line, 1100 pt, dark", active, "the bar did not open")
            await appearance(false)
            // The review panel, from a click on the counts: in System Mono, then System Sans, light and dark.
            if let counts = status.editorController?.countsInWindow, let window = driver.window(status) {
                await driver.click(at: NSPoint(x: counts.midX, y: counts.midY), in: window)
            }
            await driver.pause(0.45)
            let panel = status.editorController?.reviewPanel != nil
            await state("review-panel-mono", "A click on the counts: the review panel on the right, beside the text, a unified diff of each block, the first selected with Put Back and Keep under it, the counts pressed, System Mono",
                        panel, "no panel")
            Fonts.choose(.sans)
            await driver.pause(0.2)
            await state("review-panel", "The same in System Sans, light", panel, "no panel")
            PlainEditorView.showsContents = true
            await state("review-panel-contents", "With View > Show Contents: the contents card at the top right of the text, left of the panel",
                        panel && driver.editor(status).contentsCard?.isHidden == false, "no panel or no card")
            PlainEditorView.showsContents = false
            await appearance(true)
            await driver.pause(0.2)
            await state("review-panel-dark", "The same, dark", panel, "no panel")
            await appearance(false)
            // Mid-motion: Return keeps the first block, Delete puts the next one back; each undone after.
            await driver.press(.returnKey)
            await state("review-panel-keeping", "Return, a moment in: the kept block fading out with a blur, its room closing, the next one selected; in the text the green light running across the paragraph, left to right",
                        panel, "no panel", settle: 0.02)
            await driver.pause(0.5)
            await driver.press(.delete)
            await state("review-panel-putting-back", "Delete, a moment in: the block leaving; in the text the old words coming back out of a blur, a red light running right to left",
                        panel, "no panel", settle: 0.02)
            await driver.pause(0.5)
            await driver.press("z", [.command])
            await driver.press("z", [.command])
            await driver.pause(0.3)
            Fonts.choose(.mono)
            status.editorController?.closeReviewPanel(animated: false)
            await driver.drain()
            // The dash of a line the agent took out, under the pointer.
            let label = driver.editor(status).changeMarks.showLabel(removal: 0)
            await state("changes-hover", "The red dash of a removed line under the pointer: the label with the line that was taken out", label, "no removed line")
            await hover(at: NSPoint(x: 5, y: 5), in: status)
            // Send to Agent: one that went plays the wave over the page; one that did not, the pill.
            func pill(_ words: String) -> Bool { HandoffToast.current?.words == words }
            // A bar appears beside the line the user changed once it was sent.
            let sentWork = status.beginSend()
            let shown = driver.editor(status).textView.string as NSString
            sentWork.marks?.setRanges([shown.lineRange(for: shown.range(of: "Faster opening"))])
            status.showSent("Sent to Claude", agent: "claude", detail: "3 changes · 2 notes")
            await driver.pause(0.2)
            await state("sent-wave", "⇧⌘D sent to Claude: mid-wave, the lines lifting from the top, the page soft, the band of orange running down, no pill",
                        SentWave.current != nil, "no wave")
            await driver.pause(1)
            await state("agent-working", "Claude at work on it: Clawd after the name, mid-step, the pale light partway over the name; an orange bar beside the line he changed, \"Faster opening\"",
                        status.agentWork != nil, "not at work")
            await appearance(true)
            await driver.pause(0.6)
            await state("agent-working-dark", "The same, dark", status.agentWork != nil, "not at work")
            await appearance(false)
            status.agentWrote()
            await appearance(true)
            status.showHandoff("Claude is waiting on a question in its pane. Nothing sent: answer it, then press again.", .warning)
            await driver.pause(0.4)
            await state("sent-pill-held-dark", "A send held: the amber dot, no check, dark",
                        pill("Claude is waiting on a question in its pane. Nothing sent: answer it, then press again."), "no pill")
            await appearance(false)
            status.showHandoff("Nothing to send: no change saved since the agent last wrote this file, and no note.", .quiet)
            await driver.pause(0.4)
            await state("sent-pill-nothing", "Nothing to send: the grey dot, no check, light",
                        pill("Nothing to send: no change saved since the agent last wrote this file, and no note."), "no pill")
            HandoffToast.current?.leave()
            await close(status)
        } else {
            for slug in ["changes", "changes-dark", "review-card", "review-card-wide", "review-card-wide-dark", "review-card-dark",
                         "changes-list", "changes-list-dark", "changes-hover", "sent-wave", "agent-working", "agent-working-dark", "sent-pill-held-dark",
                         "sent-pill-nothing"] { miss(slug, "release-notes.md did not open") }
        }

        // 7. Merge an unsaved edit with the agent's changes on other lines, then show a conflict
        // when both sides change the same word.
        let mergeURL = driver.write("tour/merge.md", Self.plan)
        if let merge = await driver.open(mergeURL) {
            await front(merge)
            let margins = driver.index(of: "Decide on margins", in: merge, offset: 17)
            await caret(at: margins, in: merge)
            await driver.type(", A4 first")
            let theirs = Self.plan.replacingOccurrences(of: "| Review | Sam | Day 3 |", with: "| Review | Sam | Day 4 |")
                .replacingOccurrences(of: "- Should links stay clickable in the PDF?",
                                      with: "- Should links stay clickable in the PDF?\n- Which page size by default, A4 or Letter?")
            driver.rewrite(mergeURL, theirs, byRename: true)
            let mine = theirs.replacingOccurrences(of: "Decide on margins", with: "Decide on margins, A4 first")
            await driver.until(4) { merge.content.string == mine && self.driver.editor(merge).changeMarks.isCurrent }
            // The end of the file shows the agent's two lines and the user's edit.
            await caret(at: (merge.content.string as NSString).length, in: merge)
            await state("merged", "Unsaved edit (\", A4 first\") and an agent's write on other lines: merged, the agent's lines marked, \"\(bar(merge))\"",
                        merge.content.string == mine && merge.isDocumentEdited, "not merged, bar \"\(bar(merge))\"")
            await close(merge)
        } else {
            miss("merged", "merge.md did not open")
        }
        let conflictURL = driver.write("tour/conflict.md", Self.plan)
        if let conflict = await driver.open(conflictURL) {
            await front(conflict)
            await caret(at: driver.index(of: "Monday", in: conflict), in: conflict)
            await driver.type("next ")
            // Claude's write, as its hook records it (in the check run's own folder): the box names it.
            let tuesday = Self.plan.replacingOccurrences(of: "Monday", with: "Tuesday")
            Writers.append([WriterRecord(path: SeenStore.path(of: conflictURL), agent: "claude", session: "tour", cwd: "/tmp",
                                         time: Date().timeIntervalSince1970, fingerprint: Handoff.fingerprint(tuesday))])
            driver.rewrite(conflictURL, tuesday, byRename: true)
            await driver.until(4) { conflict.conflicts.count == 1 }
            await state("conflict-idle", "An agent's write on the word he is editing: an amber bar left of his line, his words that differ underlined, both lines in a box under it as a word diff; the text has the keys, \"\(bar(conflict))\"",
                        conflict.conflicts.count == 1, "no conflict, bar \"\(bar(conflict))\"")
            driver.editor(conflict).nextConflict(nil)
            await state("conflict", "Gone to with the conflict count: the box takes ↩ (Keep yours, selected) and ⌥↩ (Take Claude's)",
                        conflict.conflicts.count == 1 && driver.editor(conflict).conflictBoxes.active != nil, "no conflict, or its box not active")
            await appearance(true)
            await state("conflict-dark", "The same, dark", conflict.conflicts.count == 1, "no conflict")
            await appearance(false)
            await driver.press("s", [.command])
            let sheet = await driver.sheet(on: conflict)
            await state("save-question", "Then ⌘S with the conflict open: the one question, keep his lines and save, or cancel", sheet != nil, "⌘S asked nothing")
            await appearance(true)
            await state("save-question-dark", "The same, dark", sheet != nil, "⌘S asked nothing")
            await appearance(false)
            if sheet != nil { await driver.press(.returnKey) }
            _ = await driver.sheetGone(on: conflict)
            await close(conflict)
        } else {
            for slug in ["conflict", "conflict-dark", "save-question", "save-question-dark"] { miss(slug, "conflict.md did not open") }
        }

        // 8. Find, the shortcuts, Welcome, About, a code block's copy button.
        await front(plan)
        await caret(at: 0, in: plan)
        await driver.press("f", [.command])
        await driver.pause(0.3)
        await driver.type("page")
        await driver.press(.returnKey)
        await driver.pause(0.3)
        await state("find", "⌘F with \"page\" typed: the find bar and the matches", driver.editor(plan).isFindBarVisible,
                    "no find bar")
        await driver.press(.escape)
        await front(plan)
        await driver.press("/", [.command])
        await driver.until(2) { Shortcuts.popover.isShown }
        await state("shortcuts", "⌘/: the list of shortcuts, light", Shortcuts.popover.isShown, "⌘/ showed no list")
        // A popover closes when the appearance changes: shown again in dark.
        await driver.press("/", [.command])
        await driver.until(2) { !Shortcuts.popover.isShown }
        await appearance(true)
        await driver.press("/", [.command])
        await driver.until(2) { Shortcuts.popover.isShown }
        await state("shortcuts-dark", "The same, dark", Shortcuts.popover.isShown, "⌘/ showed no list")
        await driver.press("/", [.command])
        await driver.until(2) { !Shortcuts.popover.isShown }
        await appearance(false)

        _ = Welcome.show()
        await driver.until(2) { self.driver.documents.contains { $0.displayName == "Welcome" && NSApp.keyWindow === self.driver.window($0) } }
        let welcome = driver.documents.first { $0.displayName == "Welcome" }
        await state("welcome", "Help > Welcome to Plain: the Welcome tab", welcome != nil, "no Welcome tab")
        if let welcome { await close(welcome) }

        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        _ = await driver.choose("About Plain", in: "Plain")
        var panel: NSWindow?
        await driver.until(2) {
            panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
            return panel != nil
        }
        await state("about", "Plain > About Plain, over the window", panel != nil, "no About panel")
        panel?.close()
        await front(sample)

        let blocks = sample.content.codeBlocks
        if let block = blocks.first {
            await caret(at: block.range.location, in: sample)
            await caret(at: driver.index(of: "Underlined heading", in: sample), in: sample)
            let sampleView = driver.textView(sample)
            let rect = sampleView.copyButtonRect(for: block)
            if let rect { await hover(at: sampleView.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), in: sample) }
            await driver.pause(0.3)
            await state("copy-hover", "The pointer over a code block's copy button", rect != nil, "the block has no copy button")
            await hover(at: NSPoint(x: 5, y: 5), in: sample)
        } else {
            miss("copy-hover", "elements.md has no code block")
        }

        // 9. A YAML file; an untitled empty tab.
        let yamlURL = driver.write("tour/config.yaml", Self.yaml)
        if let yaml = await driver.open(yamlURL) {
            await front(yaml)
            await caret(at: 0, in: yaml)
            await state("yaml", "config.yaml: a YAML file", NSApp.keyWindow === driver.window(yaml), "config.yaml not in front")
            await close(yaml)
        } else {
            miss("yaml", "config.yaml did not open")
        }
        let count = driver.documents.count
        await driver.press("n", [.command])
        await driver.until(2) { self.driver.documents.count == count + 1 }
        let untitled = driver.documents.first { $0.fileURL == nil }
        await state("untitled", "⌘N: an untitled empty tab", untitled != nil && NSApp.keyWindow === untitled.flatMap(driver.window),
                    "⌘N opened no tab")

        // Last, so the pictures before keep their numbers.
        // A table with two long columns: a grid in a wide and a narrow window, each cell wrapping in its column.
        let wideURL = driver.write("tour/wide-table.md", Self.wideTable)
        if let wide = await driver.open(wideURL) {
            await front(wide)
            await caret(at: 0, in: wide)
            let grids = wide.content.grids.count
            await state("wide-table", "A table with two long columns (invented), 1100 pt: a grid, short columns at their width, the long ones wrapping in theirs",
                        grids == 1, "\(grids) grids")
            await state("wide-table-narrow", "The same in a window 700 pt wide", grids == 1, "\(grids) grids",
                        size: NSSize(width: 700, height: Self.size.height))
            let target = driver.index(of: "restart", in: wide)
            await driver.click(on: target, in: wide)
            await state("wide-table-caret", "A click on a wrapped line of a long cell, 700 pt: the caret there, the row's pipes shown",
                        driver.caret(wide) == target, "caret at \(driver.caret(wide)), want \(target)",
                        size: NSSize(width: 700, height: Self.size.height))
            await close(wide)
        } else {
            miss("wide-table", "tour/wide-table.md did not open")
        }

        // View > Bigger and Smaller: every element at 18 pt, light and dark, and at 11 pt.
        await front(sample)
        await caret(at: driver.index(of: "# Heading one\n", in: sample, offset: 14), in: sample)
        Fonts.resize(to: 18)
        await driver.pause(0.3)
        await state("size-18-light", "View > Bigger to 18 pt: the same column of 80 characters, every element in step, light",
                    Theme.fontSize == 18, "the size is \(Theme.fontSize)")
        await appearance(true)
        await state("size-18-dark", "The same, dark", Theme.fontSize == 18, "the size is \(Theme.fontSize)")
        await appearance(false)
        Fonts.resize(to: 11)
        await driver.pause(0.3)
        await state("size-11-light", "View > Smaller to 11 pt, light", Theme.fontSize == 11, "the size is \(Theme.fontSize)")
        Fonts.resize(to: Theme.actualSize)

        // ⌘K and /: the palette with Agent first, and the / menu, in light and dark.
        // The tour records Claude as the file's last writer.
        if let url = sample.fileURL {
            Writers.append([WriterRecord(path: SeenStore.path(of: url), agent: "claude", session: "tour", cwd: "/", home: nil,
                                         rexSession: nil, rexBlock: nil, pid: nil, time: 1, fingerprint: nil)])
        }
        await caret(at: driver.index(of: "# Heading one\n", in: sample, offset: 14), in: sample)
        var palette: Commands.Palette? { Commands.shown?.isShown == true ? Commands.shown : nil }
        await driver.press(keyCode: 40, [.maskCommand])
        await driver.until(2) { palette != nil }
        let rows = (palette?.headers ?? []).joined(separator: ", ")
        await state("palette-light", "⌘K: the palette, \(palette?.titles.first ?? "no row") first, sections \(rows), light",
                    palette != nil, "⌘K showed no palette")
        await appearance(true)
        await state("palette-dark", "The same, dark", palette != nil, "the palette closed")
        await driver.press(.escape)
        await driver.until(2) { palette == nil }
        await driver.type("/")
        await driver.until(2) { driver.editor(sample).slash != nil }
        await state("slash-dark", "/ at the start of a line: the / menu, dark", driver.editor(sample).slash != nil, "/ opened no menu")
        await appearance(false)
        await state("slash-light", "The same, light", driver.editor(sample).slash != nil, "the / menu closed")
        await driver.press(.escape)
        await driver.press("z", [.command])
        await contents()
        await tabRow()
        await mediaDrop()
        await settings()
        await phone()
    }

    /// Two pictures dropped from Finder on a note: copied next to it, each on its own line.
    private func mediaDrop() async {
        let url = driver.write("tour/media/trip.md", "# Trip notes\n\nThe two views from the ridge, before and after the fog.\n\n")
        let first = driver.write("tour/elsewhere/ridge morning.png", Array(driver.picture(width: 640, height: 360)))
        let second = driver.write("tour/elsewhere/ridge noon.png", Array(driver.picture(width: 480, height: 320)))
        guard let note = await driver.open(url), let window = driver.window(note) else { return miss("media-drop", "trip.md did not open") }
        await front(note)
        let view = driver.textView(note)
        let end = (view.string as NSString).length
        let line = view.firstRect(forCharacterRange: NSRange(location: end, length: 0), actualRange: nil)
        let board = NSPasteboard(name: NSPasteboard.Name("plain-tour-drop-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([first as NSURL, second as NSURL])
        _ = view.performDragOperation(MediaDrop(pasteboard: board, location: window.convertPoint(fromScreen: NSPoint(x: line.minX + 2, y: line.midY)),
                                                window: window))
        func drawn() -> Bool {
            let places = view.diagrams.rects(in: view.bounds)
            return places.count == 2 && places.allSatisfy { $0.reason == nil }
        }
        await driver.until(3) { drawn() }
        await caret(at: 0, in: note)
        print("TOUR: media places \(view.diagrams.rects(in: view.bounds).map { "\($0.shape.destination) \($0.rect) \($0.reason ?? "drawn")" })")
        await state("media-drop", "Two pictures dropped from Finder on trip.md: copied next to it, each on its own line, light",
                    drawn(), "\(note.content.snapshot().debugDescription)", settle: 1)
        await appearance(true)
        await state("media-drop-dark", "The same, dark", drawn(), "the pictures went", settle: 1)
        await appearance(false)
        await close(note)
    }

    /// A table of contents, the contents card and Go to Section.
    private func contents() async {
        let url = driver.write("tour/contents/plan.md", SelfTest.contentsText)
        guard let plan = await driver.open(url) else { return miss("toc-slash-light", "plan.md did not open") }
        await front(plan)
        let blank = driver.index(of: "Intro.\n\n", in: plan, offset: 8)
        await caret(at: blank, in: plan)
        await driver.type("/toc h1-h4")
        let slash = driver.editor(plan).slash
        await state("toc-slash-light", "/toc h1-h4: the table of contents alone, H1–H4 at the right, light",
                    slash?.titles == ["Table of Contents"], "rows \(slash?.titles ?? [])")
        await appearance(true)
        await state("toc-slash-dark", "The same, dark", driver.editor(plan).slash != nil, "the / menu closed")
        await appearance(false)
        for _ in 0..<6 { await driver.press(.delete) }
        await driver.press(.returnKey)
        let list = plan.content.string.contains("<!-- toc h2-h3 -->")
        let line = driver.index(of: "[Steps](#steps)", in: plan, offset: 2)
        await caret(at: line, in: plan)
        await state("toc-list", "/toc then Return: the marker and the list, H2 and H3, the caret on one of its lines showing its link",
                    list, "no list written")
        PlainEditorView.showsContents = true
        let read = driver.index(of: "### Read the rows", in: plan)
        driver.textView(plan).goToLine(at: read)
        await driver.pause(0.3)
        let card = driver.editor(plan).contentsCard
        await state("card-light", "View > Show Contents: the card at the top right, Read the rows marked, light",
                    card?.isHidden == false, "the card is hidden")
        await appearance(true)
        await state("card-dark", "The same, dark", card?.isHidden == false, "the card is hidden")
        await appearance(false)
        Fonts.choose(.sans)
        await driver.pause(0.3)
        await state("card-sans", "The same in System Sans", card?.isHidden == false, "the card is hidden")
        Fonts.choose(.mono)
        PlainEditorView.showsContents = false
        var palette: Commands.Palette? { Commands.shown?.isShown == true ? Commands.shown : nil }
        await caret(at: driver.index(of: "Line 3 of the part.", in: plan), in: plan)
        await driver.press(keyCode: 40, [.maskCommand])
        await driver.until(2) { palette != nil }
        await driver.type("go")
        await state("palette-go", "⌘K, go: Go to Section… under Navigate, its keys as caps and a chevron, light",
                    palette?.titles.first == "Go to Section…", "rows \(palette?.titles ?? [])")
        await driver.type(" to r")
        await state("goto-light", "Go to Section, r typed: the sections, the rest of the first in grey, light",
                    palette?.inSections == true, "not in the sections")
        await appearance(true)
        await state("goto-dark", "The same, dark", palette?.inSections == true, "the list closed")
        await appearance(false)
        await driver.press(.escape)
        await driver.until(2) { palette == nil }
        await close(plan)
    }

    /// Four tabs, three with an agent's write recorded by the tour, and the pointer over the fourth.
    /// Then one tab, with just the title.
    private func tabRow() async {
        for document in NSDocumentController.shared.documents.compactMap({ $0 as? Document }) { await close(document) }
        let names = ["launch-plan.md", "notes.md", "api-spec.yml", "README.md"]
        let before = ["# Launch plan\n\nWe ship to ten people.\n\nWrite the notes.\nSign the app.\n",
                      "# Notes\n\nOne.\n", "name: api\nversion: 1\npaths: []\nservers: []\n", "# Readme\n\nInvented text.\n"]
        let after = ["# Launch plan\n\nWe ship to twenty people.\n\nWrite the release notes.\nBuild, sign and notarize the app.\nCollect the reports.\nAsk.\n",
                     "# Notes\n\nOne.\nTwo.\nThree.\nFour.\nFive.\nSix.\nSeven.\n",
                     "name: api\nversion: 2\npaths:\n  - /a\n  - /b\n  - /c\nservers:\n  - one\n  - two\n  - three\n  - four\n  - five\n  - six\n  - seven\n  - eight\n", before[3]]
        let urls = zip(names, before).map { driver.write("tour/tabs/\($0)", $1) }
        var documents: [Document] = []
        for url in urls { if let document = await driver.open(url) { documents.append(document) } }
        guard documents.count == 4, let first = documents.first else { return miss("tabs-light", "the four files did not open") }
        for (index, writer) in ["claude", "claude", "codex"].enumerated() {
            driver.rewrite(urls[index], after[index], byRename: true)
            let document = documents[index]
            await driver.until(4) { document.content.string == after[index] && self.driver.editor(document).changeMarks.isCurrent }
            document.writerAgent = writer
            document.editorController?.showChanges()
        }
        await front(first)
        await driver.pause(0.3)
        let strip = first.editorController?.tabStrip
        let shown = strip?.showsTabs == true && Tabs.windows(of: driver.window(first)).count == 4
        if let strip { let rect = strip.rect(ofTab: 3); strip.hover(at: NSPoint(x: rect.midX - 30, y: rect.midY)) }
        let why = "tabs shown \(strip?.showsTabs == true), \(Tabs.windows(of: driver.window(first)).count) tabs"
        await state("tabs-light", "Four tabs in the title row: launch-plan.md in front with its counts (Claude), two back tabs with Claude's and Codex's counts faded, README.md under the pointer with its ×, then +",
                    shown, why)
        await appearance(true)
        await state("tabs-dark", "The same, dark", shown, why)
        await appearance(false)
        strip?.hover(at: nil)
        for document in documents.dropFirst() { await close(document) }
        await front(first)
        let alone = strip?.showsTabs == false && strip?.title.isHidden == false
        await state("tab-one-light", "One tab: the title alone, the file's name then the logo and +N \u{2212}M, on one line",
                    alone, "the row still shows tabs")
        await appearance(true)
        await state("tab-one-dark", "The same, dark", alone, "the row still shows tabs")
        await appearance(false)
        await close(first)
    }

    /// A right click in a table cell. The menu tracks the mouse in a loop of its own, so its picture is
    /// taken from a timer that runs in that loop; its items go in index.txt too.
    private func tableMenu(_ document: Document) async {
        guard let window = driver.window(document) else { return miss("table-menu", "no window") }
        let cell = driver.index(of: "Déjà vu |", in: document, offset: 2)
        await caret(at: cell, in: document)
        await menu("table-menu", "A right click in a table cell: its menu", at: driver.point(of: cell, in: document), in: window,
                   .rightMouseDown, .rightMouseUp)
    }

    /// The menu a click there opens.
    func menu(_ slug: String, _ what: String, at target: NSPoint, in window: NSWindow,
              _ down: NSEvent.EventType = .leftMouseDown, _ up: NSEvent.EventType = .leftMouseUp) async {
        final class Shown: @unchecked Sendable { var taken = false; var items: [String] = []; var menu: NSMenu? }
        let shown = Shown()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                                              queue: nil) { note in
            MainActor.assumeIsolated {
                // A right click makes the menu bar begin tracking first: skip it.
                guard let menu = note.object as? NSMenu, menu !== NSApp.mainMenu, shown.menu == nil else { return }
                shown.menu = menu
                let timer = Timer(timeInterval: 0.6, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        shown.items = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
                        shown.taken = self.shoot(slug, what + ". Items: " + shown.items.joined(separator: ", "))
                        menu.cancelTracking()
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        driver.postMouse(down, at: target, in: window)
        driver.postMouse(up, at: target, in: window)
        await driver.drain()
        await driver.until(3) { shown.menu != nil && !shown.items.isEmpty }
        await driver.drain()
        if shown.menu == nil { miss(slug, "the click showed no menu") }
    }

    // MARK: The files shown

    /// Invented, with the shape of a real table: short columns, then two long ones.
    static let wideTable = """
    # Agent sessions

    | # | Date | Agent | Project | What happened | What it did |
    |---|---|---|---|---|---|
    | 1 | 2026-09-17 | codex | garden-api | Sync stopped showing accents in file names on a slow network, and dropped the last row of each batch for users with more than fifty items. | Moved the check into `validate()` and added a test that fails on the old code; then asked for the real file and fixed the encoding in `readName`. |
    | 2 | 2026-11-21 | claude | pebble | A nightly job silently rewrote the time zone of a meeting after a restart of the worker. | Replaced the manual loop with **one query**, then compared the counts before and after. |
    | 3 | 2026-10-02 | gemini | lantern | Login refused to load archived projects only on the staging server, once the cache was warm. | Kept the old path behind `--legacy` and wrote a “before / after” note in the PR. |
    | 4 | 2026-10-11 | claude | atlas-web | Short. | Rolled back the change and opened a smaller one with a clear “done when” line, then read the logs and found the race in `queue.drain`. |

    After the table.

    """

    static let plan = """
        ---
        status: draft
        owner: agent
        ---

        # Plan: export notes to PDF

        ## Goal

        Let people export the open file as a PDF that looks like the window, with notes left out. Done when **File > Export as PDF…** writes a file that opens in Preview and matches the text on screen.

        ## What exists

        - `Document.swift` reads and writes the text; it has no export.
        - The styler draws headings, lists, tables and code; printing would reuse it.
        - [The print guide](https://developer.apple.com/documentation/appkit/printing) covers page setup.

        ## Steps

        1. Add the menu item and its shortcut (⇧⌘E).
        2. Lay the text out on pages of the chosen size.
        3. Leave notes and change marks out of the pages.
        4. Write the file, then open it in Preview.

        ### Plumbing

        The export goes through `NSPrintOperation` with a PDF destination:

        ```swift
        let operation = NSPrintOperation(view: pageView, printInfo: info)
        operation.showsPrintPanel = false
        operation.run()
        ```

        ## Rollout plan

        Ship on Monday to the beta group, then to everyone a week later.

        | Step | Owner | When |
        |---|---|---|
        | Menu and shortcut | agent | Day 1 |
        | Page layout | agent | Day 2 |
        | Review | Sam | Day 3 |

        ## Risks

        > A long table may split badly across pages. Test with the largest file we have, and with a table wider than a page.

        - [x] Read the print guide
        - [ ] Try a 300-page file
        - [ ] Decide on margins

        ## Open questions

        - Should links stay clickable in the PDF?
        - Do we replace the share menu's PDF item or keep both?

        """

    static let handoff = """
        # Handoff: export to PDF

        The menu item is in place<!-- note: name the shortcut here --> and pages lay out at A4 and Letter.

        ## Left to do

        - Margins are fixed at 2 cm<!-- note: make this a setting? -->.
        - Tables wider than a page are cut at the edge.

        Tested on three files; the largest took 4 s.<!-- note: on which Mac? -->

        """

    static let notesBefore = """
        # Release notes

        ## Version 1.2

        - Export to PDF from the File menu.
        - Faster opening of large files.
        - The find bar remembers the last search.

        Known issue: printing a table wider than the page cuts it at the edge.

        """

    static let notesAfter = """
        # Release notes

        ## Version 1.3

        - Export to PDF from the File menu, with notes left out.
        - Faster opening of large files.

        Known issue: printing a table wider than the page cuts it at the edge. A fix is planned for 1.4.

        """

    static let yaml = """
        # Settings of the export job
        name: export-pdf
        pages:
          size: A4
          margins: 2cm
        include:
          - headings
          - tables
          - code
        notes: false   # left out of the pages

        """
}
