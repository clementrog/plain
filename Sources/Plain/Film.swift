import AppKit
import ImageIO
import os
import PlainKit

/// Plays one document's review and merge in the real app and records it for the product video.
@MainActor final class Film {
    nonisolated static func refusal(_ arguments: [String]) -> String? {
        guard (1...2).contains(arguments.count), !arguments[0].isEmpty, arguments.count == 1 || Take(rawValue: arguments[1]) != nil else {
            return "usage: Plain --film <empty folder> [write|agent|story]"
        }
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0, present == 1 else {
            return "Plain --film runs only in a test Mac: scripts/testmac.sh <log> --film <folder>"
        }
        guard Bundle.main.bundleIdentifier == "com.clementrog.plain.dev" else {
            return "Plain --film runs only on the dev build (./build.sh --dev)"
        }
        if let inside = try? FileManager.default.contentsOfDirectory(atPath: arguments[0]), !inside.isEmpty {
            return "Plain --film: \(arguments[0]) is not empty, give it a new folder"
        }
        return nil
    }

    /// One shot of the film, recorded on its own: the editor itself, the work with an agent, or the
    /// whole story in one take.
    enum Take: String {
        case write, agent, story
        var fontSize: CGFloat {
            switch self {
            case .write: 40
            case .agent: 38
            case .story: 30
            }
        }
        var text: String {
            switch self {
            case .write: ""
            case .agent: Film.plan
            case .story: Film.opening
            }
        }
    }

    private let out: URL
    private let take: Take
    private let driver = SelfTest(only: [])
    private var scenes: [(time: Double, name: String)] = []

    init(folder: String, take: String?) {
        out = URL(fileURLWithPath: folder).standardizedFileURL
        self.take = take.flatMap(Take.init(rawValue:)) ?? .agent
        UserDefaults.standard.register(defaults: ["NSTextInsertionPointBlinkPeriodOn": 1_000_000.0,
                                                  "NSTextInsertionPointBlinkPeriodOff": 0.0,
                                                  "AppleShowScrollBars": "WhenScrolling"])
    }

    func start() {
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 600)
        watchdog.setEventHandler {
            print("FILM: TIMEOUT after 600 s")
            exit(1)
        }
        watchdog.resume()
        driver.listen()
        Task { @MainActor in
            do {
                let count = try await run()
                watchdog.cancel()
                print("FILM: \(count) frames in \(out.path)")
                exit(0)
            } catch {
                watchdog.cancel()
                print("FILM: failed at \(error)")
                exit(1)
            }
        }
    }

    private func run() async throws -> Int {
        defer {
            try? FileManager.default.removeItem(at: driver.folder)
            try? FileManager.default.removeItem(at: SeenStore.folder)
        }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)
        guard await driver.until(4, { NSApp.isActive }) else { throw FilmFailure("activate Plain") }
        await driver.closeAll()
        try await setDisplayMode()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Text far larger than View > Bigger allows, so the close shots stay sharp in a 4K film.
        PlainEditorView.fontSize = take.fontSize

        let url = driver.write("plan.md", take.text)
        guard let document = await driver.open(url), let window = driver.window(document), let screen = window.screen,
              let primary = NSScreen.screens.first else { throw FilmFailure("open plan.md") }
        // As tall as the screen allows, so the note field under the last lines stays inside the window.
        let visible = screen.visibleFrame
        let margin: CGFloat = 16
        let size = NSSize(width: 1440, height: min(940, (visible.height - 2 * margin).rounded(.down)))
        guard visible.width >= size.width + 2 * margin, size.height >= 840 else {
            throw FilmFailure("fit the recording window on the test Mac's screen (\(Int(visible.width))x\(Int(visible.height)) pt free)")
        }
        let frame = NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                           width: size.width, height: size.height)
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(driver.textView(document))
        let path = SeenStore.path(of: url)
        guard await driver.keysArrive(in: document, "film"), document.content.string == take.text else {
            throw FilmFailure("type in plan.md")
        }
        if take == .agent, !(await driver.until(3, { SeenStore.read(path)?.seen == Self.plan })) {
            throw FilmFailure("prepare the seen copy of plan.md")
        }
        await select(NSRange(location: 0, length: 0), in: document)
        await driver.pause(0.3)
        guard window.frame == frame else { throw FilmFailure("set the recording window's frame") }

        // Window Server uses points with the origin at the primary screen's top left.
        let screenFrame = NSRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        let capture = try FilmCapture(window: window.windowNumber, frame: screenFrame, margin: margin, scale: screen.backingScaleFactor,
                                      spool: driver.folder.appendingPathComponent("frames"), out: out)
        let start = try await warmUp(capture)
        scene("Read", at: start)
        do {
            switch take {
            case .write: try await write(document)
            case .agent: try await play(document, at: url)
            case .story: try await story(document, at: url)
            }
            guard window.frame == frame else { throw FilmFailure("keep the recording window's frame") }
        } catch {
            print("FILM: could not reach \(error)")
            _ = try? await capture.finish(scenes)
            throw error
        }
        return try await capture.finish(scenes)
    }

    /// Give the recording window room at 2× before AppKit places it.
    private func setDisplayMode() async throws {
        let display = CGMainDisplayID()
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]
        guard let mode = modes?.first(where: {
            $0.width == 1920 && $0.height == 1080 && $0.pixelWidth == 3840 && $0.pixelHeight == 2160
        }) else { throw FilmFailure("find the test Mac's 1920x1080 HiDPI display mode") }
        let result = CGDisplaySetDisplayMode(display, mode, nil)
        guard result == .success else { throw FilmFailure("set the test Mac's HiDPI display mode (Core Graphics error \(result.rawValue))") }
        guard await driver.until(5, {
            guard let screen = NSScreen.main else { return false }
            return screen.frame.size == NSSize(width: 1920, height: 1080) && screen.backingScaleFactor == 2
        }) else { throw FilmFailure("wait for the test Mac to report 1920x1080 at 2x") }
    }

    /// Let the test Mac settle while the capture timer runs without saving frames.
    private func warmUp(_ capture: FilmCapture) async throws -> Double {
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        await driver.pause(5)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let start = capture.startIfReady() { return start }
            await driver.pause(0.2)
        }
        throw FilmFailure("warm up capture to 140 grabs in five seconds (last five seconds: \(capture.recentGrabs))")
    }

    /// One read, annotation, send, review and merge, with each result checked before continuing.
    private func play(_ document: Document, at url: URL) async throws {
        let editor = driver.editor(document)
        let marks = editor.changeMarks

        let source = Self.plan as NSString
        func moveDown(to phrase: String) async throws {
            let target = source.lineRange(for: source.range(of: phrase))
            for _ in 0..<7 {
                await driver.press(.down)
                let caret = NSRange(location: driver.caret(document), length: 0)
                if source.lineRange(for: caret) == target { return }
            }
            throw FilmFailure("move the caret onto \(phrase)")
        }
        await driver.pause(2)
        try await moveDown(to: "1. Invite a small group.")
        await driver.pause(0.8)

        scene("Notes")
        let notes = [("a small group", "invite 50 beta testers"), ("start the pilot", "set a day this week")]
        var annotated = Self.plan
        for (phrase, note) in notes {
            let selection = (annotated as NSString).range(of: phrase)
            guard selection.location != NSNotFound else { throw FilmFailure("find \(phrase) to annotate") }
            await select(selection, in: document)
            await driver.pause(0.65)
            await driver.press("m", [.command, .option])
            guard await driver.until(2, { Notes.field?.isShown == true }) else { throw FilmFailure("open the note on \(phrase)") }
            await driver.pause(0.35)
            await type(note)
            await driver.pause(0.65)
            await driver.press(.returnKey)
            let comment = NSRange(location: NSMaxRange(selection), length: 0)
            annotated = (annotated as NSString).replacingCharacters(in: comment, with: Notes.comment("\"\(phrase)\": " + note))
            guard await driver.until(2, { Notes.field?.isShown != true && document.content.string == annotated }) else {
                throw FilmFailure("add the note on \(phrase)")
            }
            await driver.pause(0.7)
        }
        await select(NSRange(location: 0, length: 0), in: document)
        guard document.isDocumentEdited, driver.text(url) == Self.plan,
              await driver.until(2, { driver.textView(document).noteMarks.visibleMarks().count == 2 }) else {
            throw FilmFailure("show both unsaved notes")
        }
        await driver.pause(1.25)

        scene("Send back")
        // Send to Agent saves first. The delivery itself is played by the recorder.
        try await save(document, at: url, text: annotated, step: "save the notes before sending")
        let text = annotated as NSString
        let work = document.beginSend()
        work.marks?.setRanges(document.content.notes.map { text.lineRange(for: $0.range) })
        // The test Mac is in light mode: without this the wave's cover takes the light page's colour.
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            document.showSent("Sent to Claude", agent: "claude", detail: "2 notes")
        }
        guard SentWave.current != nil, document.agentWork === work else { throw FilmFailure("show the send wave and Claude at work") }
        await driver.pause(1.5)

        // Keep typing while Claude works: an unsaved edit on a line it leaves alone.
        scene("Keep typing")
        await select((annotated as NSString).range(of: "noon"), in: document)
        await driver.pause(0.6)
        await type("5 pm")
        let mine = annotated.replacingOccurrences(of: "noon", with: "5 pm")
        guard document.content.string == mine, document.isDocumentEdited else { throw FilmFailure("leave 5 pm as an unsaved edit") }
        await driver.pause(1.2)

        // What Claude Code wrote for these two notes, in the session recorded for this film.
        scene("Claude's changes arrive")
        rewrite(Self.claude, at: url)
        let merged = Self.claude.replacingOccurrences(of: "noon", with: "5 pm")
        guard await driver.until(5, {
            document.content.string == merged && document.content.notes.isEmpty && document.writerAgent == "claude"
                && marks.isCurrent && !marks.blocks.isEmpty
        }), document.agentWork == nil else { throw FilmFailure("merge Claude's write under the unsaved 5 pm") }
        await driver.pause(3)

        scene("Review")
        await select(NSRange(location: 0, length: 0), in: document)
        await driver.press(keyCode: 5, [.maskCommand, .maskAlternate])
        guard marks.focusIndex == 0, marks.card?.isHidden == false else { throw FilmFailure("show the first review card") }
        let count = marks.hunks.count
        await driver.pause(1.8)
        await driver.press(.returnKey)
        guard await driver.until(2, { marks.isCurrent && marks.hunks.count == count - 1 && document.content.string == merged }) else {
            throw FilmFailure("keep the first change")
        }
        await driver.pause(1.4)
        if marks.card?.isHidden == false {
            await driver.press(.returnKey)
            guard await driver.until(2, { marks.isCurrent && marks.hunks.count == count - 2 }) else { throw FilmFailure("keep the second change") }
            await driver.pause(1.2)
        }
        await driver.press(.escape)
        try await save(document, at: url, text: merged, step: "save the reviewed plan")
        if editor.baseline != nil { await driver.press(keyCode: 16, [.maskCommand, .maskAlternate]) }
        guard editor.baseline == nil else { throw FilmFailure("clear the final change marks") }
        await driver.pause(2)
    }

    /// The film in one take. Tasks and a table are typed with commands, never raw markers, so no line
    /// moves while it is typed. Then a switch to light, one note, the send, and Claude Code's answer.
    private func story(_ document: Document, at url: URL) async throws {
        let end = { NSRange(location: (document.content.string as NSString).length, length: 0) }
        await select(end(), in: document)
        await driver.pause(1.5)

        scene("Tasks")
        await driver.press("l", [.command, .shift])
        await driver.pause(0.5)
        await type("Write the plan")
        await driver.press(.returnKey)
        await type("Send the invites")
        await driver.pause(0.6)
        let first = (document.content.string as NSString).range(of: "Write the plan")
        await select(NSRange(location: NSMaxRange(first), length: 0), in: document)
        await driver.pause(0.4)
        await driver.press("u", [.command, .shift])
        await driver.pause(0.8)
        await select(end(), in: document)
        await driver.press(.returnKey)
        await driver.press(.returnKey)

        scene("Table")
        await type("/table")
        await driver.pause(1.0)
        await driver.press(.returnKey)
        await driver.pause(0.8)
        // No cell of the last row is wider than the cell above it, so typing it moves no column.
        for (index, cell) in ["Task", "Who", "When", "Draft", "Claude", "Monday", "Send", "You", "Friday"].enumerated() {
            if index > 0 { await driver.press(.tab) }
            await type(cell)
        }
        guard await driver.until(2, { document.content.string == Self.typed }) else {
            throw FilmFailure("type the tasks and the table: \(document.content.string.debugDescription)")
        }
        await driver.pause(1.5)

        scene("Light")
        NSApp.appearance = NSAppearance(named: .aqua)
        await driver.pause(1.8)

        scene("Note")
        let phrase = (Self.typed as NSString).range(of: "Send the invites")
        await select(phrase, in: document)
        await driver.pause(0.7)
        await driver.press("m", [.command, .option])
        guard await driver.until(2, { Notes.field?.isShown == true }) else { throw FilmFailure("open the note") }
        await driver.pause(0.35)
        await type(Self.note)
        await driver.pause(0.6)
        await driver.press(.returnKey)
        let annotated = (Self.typed as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(phrase), length: 0),
                                                                     with: Notes.comment("\"Send the invites\": " + Self.note))
        guard await driver.until(2, { Notes.field?.isShown != true && document.content.string == annotated }) else {
            throw FilmFailure("add the note")
        }
        // Rest the caret at the end of the paragraph: on the heading its # would show in the margin.
        await select(NSRange(location: NSMaxRange((annotated as NSString).range(of: "this week.")), length: 0), in: document)
        await driver.pause(1.2)

        scene("Send")
        try await save(document, at: url, text: annotated, step: "save the note before sending")
        let work = document.beginSend()
        work.marks?.setRanges(document.content.notes.map { (annotated as NSString).lineRange(for: $0.range) })
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            document.showSent("Sent to Claude", agent: "claude", detail: "1 note")
        }
        guard SentWave.current != nil, document.agentWork === work else { throw FilmFailure("show the send wave") }
        await driver.pause(2.2)

        // What Claude Code wrote for this note, in the session recorded for this film.
        scene("Claude")
        rewrite(Self.answer, at: url)
        guard await driver.until(5, {
            document.content.string == Self.answer && document.content.notes.isEmpty && document.writerAgent == "claude"
        }) else { throw FilmFailure("show Claude's write: \(document.content.string.debugDescription)") }
        await driver.pause(4)
    }

    /// Markdown as it is typed: a heading, bold, two tasks, then a table from /table.
    private func write(_ document: Document) async throws {
        await driver.pause(1.5)
        scene("Heading")
        await type("# Launch plan")
        await driver.pause(0.6)
        await driver.press(.returnKey)
        await driver.press(.returnKey)
        scene("Bold")
        await type("Ship Ternboard to **50 testers** this week.")
        await driver.pause(0.8)
        await driver.press(.returnKey)
        await driver.press(.returnKey)
        scene("Tasks")
        await type("- [x] Write the plan")
        await driver.press(.returnKey)
        await type("Send the invites")
        await driver.pause(0.6)
        await driver.press(.returnKey)
        await driver.press(.returnKey)
        scene("Table")
        await type("/table")
        await driver.pause(1.2)
        await driver.press(.returnKey)
        await driver.pause(1.0)
        guard document.content.string.contains("| ") else { throw FilmFailure("make a table from /table: \(document.content.string.debugDescription)") }
        let cells = ["Task", "Who", "When", "Draft", "Claude", "Today", "Review", "You", "Monday"]
        for (index, cell) in cells.enumerated() {
            if index > 0 { await driver.press(.tab) }
            await type(cell)
        }
        await driver.pause(0.8)
        await select(NSRange(location: 0, length: 0), in: document)
        await driver.pause(2)
        print("FILM: text \(document.content.string.debugDescription)")
    }

    private func scene(_ name: String, at time: Double = ProcessInfo.processInfo.systemUptime) {
        scenes.append((time, name))
        print("FILM: \(name)")
    }

    private func select(_ range: NSRange, in document: Document) async {
        let view = driver.textView(document)
        view.setSelectedRange(range)
        view.scrollRangeToVisible(range)
        await driver.drain()
    }

    /// Posts a key at a time, with about twelve characters arriving per second.
    private func type(_ text: String) async {
        for character in text {
            let start = ProcessInfo.processInfo.systemUptime
            await driver.type(String(character))
            await driver.pause(max(0, 1.0 / 12 - (ProcessInfo.processInfo.systemUptime - start)))
        }
    }

    private func save(_ document: Document, at url: URL, text: String, step: String) async throws {
        await driver.press("s", [.command])
        guard await driver.until(3, {
            !document.isDocumentEdited && document.content.string == text && driver.text(url) == text
        }) else { throw FilmFailure(step) }
    }

    /// The same record and atomic replacement as an agent's write.
    private func rewrite(_ text: String, at url: URL) {
        Writers.append([WriterRecord(path: SeenStore.path(of: url), agent: "claude", session: "film", cwd: driver.folder.path,
                                     time: Date().timeIntervalSince1970, fingerprint: Handoff.fingerprint(text))])
        driver.rewrite(url, text, byRename: true)
    }

    /// plan.md as Claude Code left it after the handoff with the two notes (recorded 30 Nov 2026).
    private static let claude = plan
        .replacingOccurrences(of: "1. Invite a small group.", with: "1. Invite 50 beta testers.")
        .replacingOccurrences(of: "- When do we start the pilot?", with: "- When do we start the pilot? Thursday, December 3.")

    /// The story take opens on this: the bold is already there, since `**` shows while it is typed.
    private nonisolated static let opening = "# Launch plan\n\nShip Ternboard to **50 testers** this week.\n\n"
    private static let typed = opening + "- [x] Write the plan\n- [ ] Send the invites\n\n| Task | Who | When |\n|---|---|---|\n"
        + "| Draft | Claude | Monday |\n| Send | You | Friday |"
    private static let note = "write the invite under the table, two sentences"
    /// plan.md as Claude Code left it after the handoff with that note (recorded 1 Dec 2026).
    private static let answer = typed + "\n\nYou're one of 50 people invited to try Ternboard before anyone else this week. "
        + "Reply to this email and we'll send your access link right away."

    private nonisolated static let plan = """
        # Launch plan

        1. Invite a small group.
        2. Post the announcement on Monday.
        3. Close the feedback form at noon.

        ## Open questions

        - When do we start the pilot?
        - Who reads the feedback?

        """
}

private struct FilmFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Grabs at up to 30 fps, copying pixels out of Window Server before the next tick. A few workers
/// spool the pixels with fast lossless compression. PNG encoding waits until the story is over.
private final class FilmCapture: @unchecked Sendable {
    private let window: Int
    private let bounds: CGRect
    private let spool: URL
    private let out: URL
    private let header: String
    private static let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    private let bitmap: CGContext
    private let width: Int
    private let height: Int
    private let space: CGColorSpace
    // Only the last 140 warm-up grabs matter. The recording starts with an empty frame list.
    private static let readyGrabs = 140
    private let warmup = OSAllocatedUnfairLock(initialState: (recent: [Double](), start: Double?.none))

    private let queue = DispatchQueue(label: "plain.film.capture", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let workers = DispatchQueue(label: "plain.film.spool", qos: .userInitiated, attributes: .concurrent,
                                        autoreleaseFrequency: .workItem)
    private let slots = DispatchSemaphore(value: 4)
    private let pending = DispatchGroup()
    // The capture queue owns the timer, bitmap, times and error.
    private let timer: DispatchSourceTimer
    private var times: [Double] = []
    private var failure: FilmFailure?

    init(window: Int, frame: CGRect, margin: CGFloat, scale: CGFloat, spool: URL, out: URL) throws {
        self.window = window
        bounds = frame.insetBy(dx: -margin, dy: -margin)
        self.spool = spool
        self.out = out
        width = Int(bounds.width * scale)
        height = Int(bounds.height * scale)
        guard width >= 1600, width.isMultiple(of: 2), height.isMultiple(of: 2),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: space,
                                     bitmapInfo: Self.format.rawValue),
              Tour.fromArray != nil else { throw FilmFailure("prepare the \(width)x\(height) window capture") }
        self.bitmap = bitmap
        self.space = space
        header = "Plain --film, window \(Int(frame.width))x\(Int(frame.height)) pt, screen scale \(scale)x, frames \(width)x\(height) px"
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .nanoseconds(33_333_334), repeating: .nanoseconds(33_333_334), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.grab() }
        timer.resume()
    }

    /// Start the recording clock once the last five seconds contain enough successful grabs.
    func startIfReady() -> Double? {
        warmup.withLock { state in
            let now = ProcessInfo.processInfo.systemUptime
            guard state.recent.count == Self.readyGrabs, let oldest = state.recent.first, now - oldest <= 5 else { return nil }
            state.recent.removeAll()
            state.start = now
            return now
        }
    }

    /// How many grabs the last five seconds of warm-up held.
    var recentGrabs: Int {
        let now = ProcessInfo.processInfo.systemUptime
        return warmup.withLock { state in state.recent.filter { now - $0 <= 5 }.count }
    }

    private func grab() {
        guard failure == nil, slots.wait(timeout: .now()) == .success else { return }
        guard let fromArray = Tour.fromArray else { slots.signal(); return }
        let pid = Int(getpid())
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = all.compactMap { info in
            (info[kCGWindowOwnerPID as String] as? Int) == pid ? info[kCGWindowNumber as String] as? Int : nil
        }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = pointers.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) }
        let time = ProcessInfo.processInfo.systemUptime
        guard ids.contains(window), let array,
              let image = fromArray(bounds, array, [.bestResolution])?.takeRetainedValue(), let pixels = bitmap.data else {
            slots.signal()
            return
        }
        guard image.width == bitmap.width, image.height == bitmap.height else {
            failure = FilmFailure("capture: got \(image.width)x\(image.height) px, expected \(bitmap.width)x\(bitmap.height)")
            slots.signal()
            return
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        bitmap.clear(rect)
        bitmap.draw(image, in: rect)
        let recording = warmup.withLock { state in
            if let start = state.start { return time >= start }
            if state.recent.count == Self.readyGrabs { state.recent.removeFirst() }
            state.recent.append(time)
            return false
        }
        guard recording else { slots.signal(); return }
        let data = Data(bytes: pixels, count: bitmap.bytesPerRow * bitmap.height)
        let index = times.count
        times.append(time)
        pending.enter()
        workers.async {
            defer { self.slots.signal(); self.pending.leave() }
            do {
                try (data as NSData).compressed(using: .lz4).write(to: self.spool.appendingPathComponent("\(index)"))
            } catch {
                self.queue.async { self.failure = FilmFailure("spool frame \(index): \(error)") }
            }
        }
    }

    func finish(_ scenes: [(time: Double, name: String)]) async throws -> Int {
        let times: [Double] = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.timer.cancel()
                self.pending.notify(queue: self.queue) {
                    if let failure = self.failure { continuation.resume(throwing: failure) }
                    else { continuation.resume(returning: self.times) }
                }
            }
        }
        guard let start = warmup.withLock({ $0.start }), !times.isEmpty else {
            throw FilmFailure("capture a frame of plan.md")
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<3 {
                group.addTask {
                    for index in stride(from: worker, to: times.count, by: 3) {
                        try autoreleasepool { try self.encode(index) }
                    }
                }
            }
            try await group.waitForAll()
        }
        let frames = times.enumerated().map { (time: $0.element, line: "\(Self.name($0.offset))\t\(Self.seconds($0.element - start))") }
        let cues = scenes.map { (time: $0.time, line: "SCENE\t\(Self.seconds($0.time - start))\t\($0.name)") }
        let lines = [header] + (frames + cues).sorted { $0.time < $1.time }.map(\.line)
        try (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent("timeline.txt"), atomically: true, encoding: .utf8)
        return times.count
    }

    private static func name(_ index: Int) -> String { String(format: "%05d.png", index) }
    private static func seconds(_ time: Double) -> String { String(format: "%.3f", time) }

    private func encode(_ index: Int) throws {
        let name = Self.name(index)
        let data = try NSData(contentsOf: spool.appendingPathComponent("\(index)")).decompressed(using: .lz4)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: Self.format, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)
        else { throw FilmFailure("prepare \(name)") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FilmFailure("write \(name)") }
    }
}
