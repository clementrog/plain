import AppKit
import PlainKit

/// `/` at the start of a line opens the blocks to insert, ⌘K opens every Format and Table
/// command, and ⇧⌘K makes a link. Through real keys and clicks.
extension SelfTest {
    private func slash(_ document: Document) -> Slash? { editor(document).slash }

    private var palette: Commands.Palette? {
        Commands.shown?.isShown == true ? Commands.shown : nil
    }

    func testCommands() async {
        let fixture = "---\ntitle: x\n---\nIntro line.\n\n```\ncode\n```\n\n"
        let url = write("commands/commands.md", fixture)
        guard let document = await open(url), let tab = window(document) else {
            check("commands: opens", false)
            return
        }
        guard await keysArrive(in: document, "commands") else { return }
        let view = textView(document)
        func now() -> String { document.content.snapshot() }
        func caretAtEnd() { view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0)) }
        let all = Commands.blocks.map(\.title)

        // `/` at the start of a line: the blocks, under the `/`, the keyboard still in the text.
        caretAtEnd()
        await type("/")
        await until(2) { self.slash(document) != nil }
        let list = slash(document)?.list
        check("commands: / opens the list of blocks, under it", slash(document)?.titles == all && list?.panel.isVisible == true,
              "\(slash(document)?.titles ?? []) visible \(list?.panel.isVisible ?? false)")
        check("commands: with /, the keyboard stays in the text", NSApp.keyWindow === tab && tab.firstResponder === view)
        if let panel = list?.panel, let layout = view.layoutManager {
            let at = (view.string as NSString).length - 1
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at), effectiveRange: nil)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let onScreen = tab.convertToScreen(view.convert(line, to: nil))
            check("commands: the / list sits just under its line, without covering it",
                  !panel.frame.intersects(onScreen.insetBy(dx: 0, dy: 1)) && abs(panel.frame.maxY - onScreen.minY) < 8,
                  "list \(panel.frame) line \(onScreen)")
        }

        // Typing filters, ↓ moves, Return makes the block, one ⌘Z gives back what was typed.
        await type("h")
        check("commands: typing after / filters", slash(document)?.titles == ["Heading 1", "Heading 2", "Heading 3", "Divider"],
              "\(slash(document)?.titles ?? [])")
        await press(.down)
        check("commands: ↓ moves in the / list", slash(document)?.selectedTitle == "Heading 2", slash(document)?.selectedTitle ?? "none")
        await press(.returnKey)
        check("commands: Return on Heading 2 makes the line a heading 2, the caret after its #",
              now() == fixture + "## " && slash(document) == nil && caret(document) == (fixture as NSString).length + 3, now().debugDescription)
        await press("z", [.command])
        check("commands: one ⌘Z gives back the / and what was typed", now() == fixture + "/h" && slash(document) == nil, now().debugDescription)

        // Escape closes it and leaves the text as typed; a space after no match closes it too.
        caretAtEnd()
        await press(.delete)
        await press(.delete)
        await type("/co")
        let opened = slash(document)?.titles == ["Code Block", "Table of Contents"]
        await press(.escape)
        check("commands: Escape closes the / list and leaves what was typed", opened && slash(document) == nil && now() == fixture + "/co",
              now().debugDescription)
        await type("de")
        check("commands: typing on after Escape does not open it again", slash(document) == nil)
        await type("\n/zz")
        let noMatch = slash(document)?.titles == [] && slash(document)?.list.panel.isVisible == true
        await type(" ")
        check("commands: a space after a query that matches nothing closes the list", noMatch && slash(document) == nil)
        await type("\n/ ")
        check("commands: a blank right after / closes it", slash(document) == nil)
        await type("\n- /todo\n")
        let typed = fixture + "/code\n/zz \n/ \n- [ ] "
        check("commands: / after a list marker, todo and Return make a task", now() == typed, now().debugDescription)

        // A click on a row picks it. ⇧Return: Return on the empty task would end the list in its place.
        await press(.returnKey, [.shift])
        await type("/")
        await until(2) { self.slash(document) != nil }
        if let shown = slash(document), let row = shown.titles.firstIndex(of: "Quote") {
            let table = shown.list.table
            let rect = table.rect(ofRow: row)
            await click(at: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), in: shown.list.panel)
        }
        check("commands: a click on Quote makes the line a quote", now() == typed + "\n> " && slash(document) == nil, now().debugDescription)

        // `/table` and Return, the list open, make exactly what they made before there was a list.
        await type("\n\n/table")
        let before = view.string as NSString
        let styled = Styler.style(before as String)
        let expected = TableEdit.slashTable(selection: NSRange(location: before.length, length: 0), text: before, styles: styled.styles,
                                            tables: styled.tables, body: styled.body)
        let made = expected.flatMap { change in change.range.map { before.replacingCharacters(in: $0, with: change.text) } }
        check("commands: /table shows the Table block first", slash(document)?.titles == ["Table", "Table of Contents"]
              && slash(document)?.selectedTitle == "Table", "\(slash(document)?.titles ?? [])")
        await press(.returnKey)
        check("commands: /table then Return makes the same table as before, byte for byte, the caret in its first cell",
              made != nil && now() == made && caret(document) == expected?.caret, "\(now().debugDescription) caret \(caret(document))")

        // Not in code nor front matter.
        let afterTable = now()
        for (label, needle) in [("a code block", "code\n```"), ("front matter", "title")] {
            view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: needle).location, length: 0))
            view.breakUndoCoalescing()
            await type("/")
            check("commands: no / list in \(label)", slash(document) == nil)
            await press("z", [.command])
        }
        check("commands: the text is as typed", now() == afterTable, now().debugDescription)

        // ⌘K: the palette at the caret, the keyboard in its field; typing filters, Return runs on the caret's line.
        let intro = (now() as NSString).range(of: "Intro line.")
        view.setSelectedRange(NSRange(location: intro.location + 3, length: 0))
        await drain()
        await press(keyCode: 40, [.maskCommand])
        await until(2) { self.palette != nil }
        let shownTitles = palette?.titles ?? []
        check("commands: ⌘K shows every Format and Table command that is on here", shownTitles.contains("Bold")
              && shownTitles.contains("Heading 2") && shownTitles.contains("Insert Table") && !shownTitles.contains("Add Row Below"),
              "\(shownTitles)")
        check("commands: the palette's sections in order, Agent first, its one row Send My Edits, Bold selected, not the Agent row",
              palette?.headers == ["Agent", "Text", "Blocks", "Table", "View"] && shownTitles.first == "Send My Edits to Agent…"
                  && shownTitles.filter { $0.hasPrefix("Send My Edits") }.count == 1 && palette?.selectedTitle == "Bold",
              "\(palette?.headers ?? []) \(shownTitles.prefix(2)) selected \(palette?.selectedTitle ?? "none")")
        if let panel = palette?.panel {
            check("commands: the palette floats at the caret, over the window, no popover", panel.parent === tab && panel.isKeyWindow
                  && !(panel.className.contains("Popover")) && panel.frame.width == 440, "\(panel.className) \(panel.frame)")
        }
        let keyed = await until(2) {
            guard let shown = self.palette, let window = shown.view.window else { return false }
            // The popover's window takes the keys without being the app's key window.
            return (window.firstResponder as? NSText)?.delegate === shown.field
        }
        check("commands: the keyboard goes to the palette's field", keyed,
              "key \(String(describing: NSApp.keyWindow)) popover \(String(describing: palette?.view.window)) "
                + "responder \(String(describing: palette?.view.window?.firstResponder))")
        check("commands: the palette's footer says what Return does at the caret: Bold, then Close",
              palette?.footerText == ["At the caret", "Bold \u{21B5}", "Close esc"], "\(palette?.footerText ?? [])")
        await type("head 2")
        check("commands: typing in the palette filters it, the header of what is left above it",
              palette?.titles == ["Heading 2"] && palette?.headers == ["Blocks"], "\(palette?.titles ?? []) \(palette?.headers ?? [])")
        check("commands: the footer names Heading 2 once it is the pick", palette?.footerText == ["At the caret", "Heading 2 \u{21B5}", "Close esc"],
              "\(palette?.footerText ?? [])")
        await press(.returnKey)
        await until(2) { self.palette == nil }
        let heading = afterTable.replacingOccurrences(of: "Intro line.", with: "## Intro line.")
        check("commands: Return runs Heading 2 on the caret's line, the keyboard back in the text",
              now() == heading && palette == nil && tab.firstResponder === view && caret(document) == intro.location + 6,
              "\(now().debugDescription) caret \(caret(document)) responder \(String(describing: tab.firstResponder))")
        await press("z", [.command])
        check("commands: one ⌘Z takes the palette's command back", now() == afterTable, now().debugDescription)

        // On a selection: Bold, as ⌘B. Escape leaves the text and the selection.
        view.setSelectedRange(intro)
        await drain()
        await press(keyCode: 40, [.maskCommand])
        await until(2) { self.palette != nil }
        check("commands: on a selection within a line, the footer says so", palette?.footerText.first == "On the selection",
              "\(palette?.footerText ?? [])")
        await type("bo")
        await press(.escape)
        await until(2) { self.palette == nil }
        check("commands: Escape closes the palette, the text, the selection and the keyboard as they were",
              palette == nil && now() == afterTable && view.selectedRange() == intro && tab.firstResponder === view,
              "selection \(view.selectedRange()) responder \(String(describing: tab.firstResponder))")
        await press(keyCode: 40, [.maskCommand])
        await until(2) { self.palette != nil }
        await type("bold")
        await press(.returnKey)
        await until(2) { self.palette == nil }
        check("commands: Bold from the palette on a selection makes it bold, still selected",
              now() == afterTable.replacingOccurrences(of: "Intro line.", with: "**Intro line.**")
                  && view.selectedRange() == NSRange(location: intro.location + 2, length: intro.length), now().debugDescription)
        await press("z", [.command])

        // A window 800 pt high at the bottom of the screen, the caret in its middle: no room under the caret
        // in the window. It goes where the screen has room, on the screen, its field and footer shown (the
        // list is cut only when neither side of the screen has room, which a 1080 pt screen always has).
        if let screen = tab.screen?.visibleFrame {
            let before = tab.frame
            tab.setFrame(NSRect(x: before.minX, y: screen.minY, width: before.width, height: min(800, screen.height)), display: true)
            await drain()
            let middle = view.characterIndexForInsertion(at: NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY))
            view.setSelectedRange(NSRange(location: middle, length: 0))
            await drain()
            await press(keyCode: 40, [.maskCommand])
            await until(2) { self.palette != nil }
            let frame = palette?.panel?.frame ?? .zero
            let selected = palette.map { $0.table.visibleRect.intersects($0.table.rect(ofRow: $0.table.selectedRow)) } ?? false
            check("commands: in a window at the bottom of the screen, the palette stays on the screen, Bold selected and shown",
                  palette != nil && screen.contains(frame) && palette?.selectedTitle == "Bold" && selected,
                  "panel \(frame) screen \(screen)")
            await press(.escape)
            await until(2) { self.palette == nil }
            tab.setFrame(before, display: true)
            await drain()
        }

        // A new text from elsewhere, as an agent's write reloads it, closes the palette.
        await press(keyCode: 40, [.maskCommand])
        await until(2) { self.palette != nil }
        document.content.load(fixture)
        await until(2) { self.palette == nil }
        check("commands: a new text closes the palette", palette == nil)
        await press(.escape)

        // ⇧⌘K makes a link from the selection.
        view.setSelectedRange((fixture as NSString).range(of: "Intro"))
        await drain()
        await press(keyCode: 40, [.maskCommand, .maskShift])
        check("commands: ⇧⌘K makes a link", now().contains("[Intro]() line."), now().debugDescription)

        await testAgentRow(document, url: url)
    }

    /// The Agent row of ⌘K runs Send to Agent as ⇧⌘D does. Delivery is the checks' own: Codex is
    /// answered "not open" and its folder is gone, so it cannot be resumed; the sheet is answered Cancel,
    /// nothing starts and nothing is typed anywhere.
    private func testAgentRow(_ document: Document, url: URL) async {
        let view = textView(document)
        guard let tab = window(document) else { return }
        let path = SeenStore.path(of: url)
        Writers.append([WriterRecord(path: path, agent: "codex", session: "codex-thread-1", cwd: "/gone",
                                     home: nil, rexSession: nil, rexBlock: nil, pid: nil, time: 1, fingerprint: nil)])
        var started: [String] = []
        Delivery.runner = { command in
            started.append(command.tool)
            return Result(status: 1, output: "", error: "not in the self-test")
        }
        let rex = Rex.executable
        Rex.executable = { "/unused/rex" }
        CodexThreads.isOpen = { _, _ in false }
        var asked: (reason: String, session: String?)?
        Document.sheetAnswer = { reason, writer in
            asked = (reason, writer?.session)
            return nil
        }
        defer {
            Delivery.runner = { $0.run() }
            Rex.executable = rex
            CodexThreads.isOpen = { CodexThreads.probe($0, home: $1) }
            Document.sheetAnswer = nil
        }

        let titleBar = tab.titlebarAccessoryViewControllers.flatMap { $0.view.subviews }
        check("commands: no Send to Agent button in the title bar",
              !titleBar.contains { ($0 as? NSControl)?.action == #selector(Document.sendToAgent(_:)) }, "\(titleBar)")

        // Opening stays instant with a full record of writers: about 1,500 writes of other files.
        let others = (0..<1500).map { WriterRecord(path: "/elsewhere/file-\($0).md", agent: "claude", session: "s\($0)", cwd: "/elsewhere",
                                                    home: nil, rexSession: "session:s", rexBlock: "block:b", pid: 1, time: 1,
                                                    fingerprint: "0123456789abcdef0123456789abcdef") }
        Writers.append(others)
        var lookups: [Double] = []
        for _ in 0..<5 {
            let start = Date()
            _ = document.agentCommand
            lookups.append(Date().timeIntervalSince(start))
        }
        var opens: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            view.showCommands(nil)
            opens.append(Date().timeIntervalSince(start))
            await press(.escape)
            await until(2) { self.palette == nil }
        }
        let lookup = lookups.sorted()[2], open = opens.sorted()[1]
        print(String(format: "SPEED: ⌘K palette opened in %.1f ms, its Agent row found in %.1f ms (1,500 writes recorded); first open %.1f ms",
                     open * 1000, lookup * 1000, opens[0] * 1000))
        check("commands: ⌘K opens in under 50 ms with 1,500 writes recorded, the Agent row found in under 10 ms",
              open < 0.05 && lookup < 0.01, String(format: "%.1f ms, %.1f ms", open * 1000, lookup * 1000))

        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        await type("\nA line of mine.")
        await press(keyCode: 40, [.maskCommand])
        await until(2) { self.palette != nil }
        let first = palette?.titles.first
        check("commands: the Agent row names the agent that last wrote the file, with ⇧⌘D", first == "Send My Edits to Codex",
              first ?? "no palette")
        // "code" finds the Codex row too, but Return must run Code without sending the user's edits.
        await type("code")
        check("commands: \"code\" selects Code, not the Agent row", palette?.selectedTitle == "Code", palette?.selectedTitle ?? "none")
        for _ in 0..<4 { await press(.delete) }
        await type("send")
        check("commands: the Agent row filters like any other row", palette?.titles == ["Send My Edits to Codex"]
              && palette?.headers == ["Agent"] && palette?.selectedTitle == "Send My Edits to Codex", "\(palette?.titles ?? [])")
        Document.shown = []
        await press(.returnKey)
        await until(2) { self.palette == nil }
        await until(5) { !Document.shown.isEmpty }
        check("commands: Return on the Agent row runs Send to Agent: saved, then the Codex session asked for, and the sheet",
              !document.isDocumentEdited && asked?.session == "codex-thread-1"
                  && asked?.reason == "The Codex session that wrote this file is not open."
                  && Document.shown.last == "Nothing sent. The handoff file is kept.",
              "edited \(document.isDocumentEdited) asked \(String(describing: asked)) shown \(Document.shown)")
        check("commands: nothing started, nothing typed into any pane", started.isEmpty, "\(started)")
        await testSentPill(document)
    }

    /// What Send to Agent shows. Nothing sent: the pill at the bottom centre of the window, over the
    /// text, the keyboard still in the text; a click closes it. Sent: no pill, the wave over the page.
    private func testSentPill(_ document: Document) async {
        let view = textView(document)
        let page = editor(document)
        guard let tab = window(document), let content = tab.contentView else { return }
        func atBottomCentre(_ pill: HandoffToast?) -> Bool {
            guard let pill, pill.superview === content else { return false }
            let bottom = content.isFlipped ? content.bounds.maxY - pill.frame.maxY : pill.frame.minY
            return abs(pill.frame.midX - content.bounds.midX) <= 1 && abs(bottom - HandoffToast.gap) <= 1
        }
        func pills() -> Int { content.subviews.filter { $0 is HandoffToast }.count }

        await pause(0.4)
        let quiet = HandoffToast.current
        check("commands: \"Nothing sent\" shows in the pill at the bottom centre, a grey dot, the keyboard in the text",
              quiet?.words == "Nothing sent. The handoff file is kept." && quiet?.tone == .quiet
                  && atBottomCentre(quiet) && tab.firstResponder === view,
              "\(quiet?.words ?? "no pill") \(String(describing: quiet?.tone)) at \(quiet?.frame ?? .zero) in \(content.bounds), first responder \(String(describing: tab.firstResponder))")

        var before = view.string
        await type("x")
        check("commands: typing while the pill shows goes to the text", view.string.count == before.count + 1 && HandoffToast.current === quiet,
              "\(view.string.count - before.count) characters typed")
        await press(.delete)

        let size = tab.frame.size
        tab.setContentSize(NSSize(width: content.bounds.width - 200, height: content.bounds.height))
        await drain()
        check("commands: the pill stays at the bottom centre when the window resizes", atBottomCentre(quiet), "\(quiet?.frame ?? .zero) in \(content.bounds)")
        tab.setFrame(NSRect(origin: tab.frame.origin, size: size), display: true)
        await drain()

        if let quiet {
            await click(at: quiet.convert(NSPoint(x: quiet.bounds.midX, y: quiet.bounds.midY), to: nil), in: tab)
        }
        await until(1) { HandoffToast.current == nil }
        check("commands: a click on the pill closes it, the keyboard still in the text",
              HandoffToast.current == nil && pills() == 0 && tab.firstResponder === view, "\(pills()) pills")

        // A send that went: the failure pill still showing goes, no pill comes, the wave plays.
        document.showHandoff("Claude is waiting on a question in its pane. Nothing sent: answer it, then press again.", .warning)
        await pause(0.3)
        let waves = SentWave.played
        document.showSent("Sent to Claude", agent: "claude", detail: "2 changes · 1 note")
        await pause(0.12)
        let wave = SentWave.current
        let lifting = wave?.lifting == true
        let edges = wave?.edges ?? []
        let height = page.contentView.bounds.height
        check("commands: a send that went plays the wave over the page, cut at the lines' tops, the keyboard in the text",
              SentWave.played == waves + 1 && wave?.superview === page && wave?.frame == page.contentView.frame
                  && edges.count > 2 && edges.first == 0 && abs((edges.last ?? 0) - height) < 0.5
                  && zip(edges, edges.dropFirst()).allSatisfy { $0 < $1 } && lifting && tab.firstResponder === view,
              "played \(SentWave.played - waves), \(wave?.frame ?? .zero) over \(page.contentView.frame), edges \(edges), lifting \(lifting)")
        await until(1.5) { SentWave.current == nil && HandoffToast.current == nil }
        check("commands: then no pill, the failure's gone too, and the wave is gone within a second",
              SentWave.current == nil && wave?.superview == nil && HandoffToast.current == nil && pills() == 0,
              "wave \(SentWave.current != nil), \(pills()) pills")

        // What was sent: a bar beside it in the margin, where the agent's change bars sit; it follows the
        // text when a line is typed above it, and goes when the agent writes.
        let sentLine = (view.string as NSString).lineRange(for: NSRange(location: (view.string as NSString).length / 2, length: 0))
        let work = document.beginSend()
        work.marks?.setRanges([sentLine])
        document.showSent("Sent to Claude", agent: "claude", detail: "1 change")
        await until(1.5) { SentWave.current == nil }
        let bar = view.sentMarks?.bars().first
        let lineTop = view.layoutManager.map { $0.lineFragmentUsedRect(forGlyphAt: $0.glyphIndexForCharacter(at: sentLine.location), effectiveRange: nil).minY } ?? 0
        check("commands: what was sent gets a bar in the margin, where the agent's change bars sit, beside its line",
              bar != nil && bar?.minX == ChangeMarks.barX(in: view) && abs((bar?.minY ?? 0) - (lineTop + view.textContainerOrigin.y + 1)) < 1,
              "bar \(String(describing: bar)) line top \(lineTop)")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await type("Above.\n")
        let lower = view.sentMarks?.bars().first
        check("commands: a line typed above moves the bar down with its line", (lower?.minY ?? 0) > (bar?.minY ?? .infinity),
              "\(String(describing: bar)) then \(String(describing: lower))")
        document.agentWrote()
        check("commands: once the agent wrote, the bar goes", view.sentMarks == nil)
        await press("z", [.command])

        // A key during the wave ends it at once, and goes to the text.
        document.showSent("Sent to Claude", agent: "claude", detail: "1 change")
        await pause(0.1)
        let second = SentWave.current
        before = view.string
        await type("x")
        check("commands: a key during the wave ends it at once and is typed",
              second != nil && second?.superview == nil && SentWave.current == nil && view.string.count == before.count + 1,
              "wave \(second != nil), still \(SentWave.current != nil), \(view.string.count - before.count) typed")
        await press(.delete)
    }
}
