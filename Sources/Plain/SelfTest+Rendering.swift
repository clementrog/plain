import AppKit
import PlainKit

/// Text drawn without its markers must still edit like plain text.
/// Every assertion is on source positions and on the bytes of the text.
extension SelfTest {
    nonisolated static let editingText = """
        # Notes é

        First **bold** word and [a long link text that wraps onto the next visual line for sure, because it holds a good many words](https://example.com/a/very/long/path/that/goes/on/and/on?query=1) end.
        Déjà **très** vu 👍 ici.
        Third line plain.
        Fourth **line** here.

        """

    // MARK: Helpers

    func editor(_ document: Document) -> PlainEditorView { document.editorController!.editor }

    /// Position of the first character of `needle`, plus `offset`.
    func index(of needle: String, in document: Document, offset: Int = 0) -> Int {
        (document.content.string as NSString).range(of: needle).location + offset
    }

    /// The source line (without its line ending) that holds a position.
    func sourceLine(_ document: Document, at position: Int) -> Int {
        let text = document.content.string as NSString
        var line = 0
        var index = 0
        while index < min(position, text.length) {
            if text.character(at: index) == 10 { line += 1 }
            index += 1
        }
        return line + 1
    }

    /// A point inside the drawn glyph of a character, in window coordinates.
    func point(of character: Int, in document: Document, across fraction: CGFloat = 0.2) -> NSPoint {
        let view = textView(document)
        let layout = view.layoutManager!
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: view.textContainer!)
        let inView = NSPoint(x: rect.minX + rect.width * fraction + view.textContainerOrigin.x,
                             y: rect.midY + view.textContainerOrigin.y)
        return view.convert(inView, to: nil)
    }

    func click(on character: Int, in document: Document, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) async {
        guard let window = window(document) else { return }
        let target = point(of: character, in: document)
        for count in 1...clicks {
            postMouse(.leftMouseDown, at: target, in: window, modifiers, clicks: count)
            postMouse(.leftMouseUp, at: target, in: window, modifiers, clicks: count)
        }
        await drain()
    }

    func caret(_ document: Document) -> Int { textView(document).selectedRange().location }

    func drawn(_ document: Document) -> [Dump.Line] { Dump.lines(of: editor(document)) }

    func openEditingFixture(_ name: String) async -> Document? {
        let url = write("render/\(name).md", Self.editingText)
        guard let document = await open(url) else {
            check("\(name): the fixture opens", false)
            return nil
        }
        return document
    }

    // MARK: on open, and reveal

    func testReveal() async {
        guard let document = await openEditingFixture("reveal") else { return }
        let source = Self.editingText
        var lines = drawn(document)
        check("on open nothing is revealed",
              textView(document).revealedLine == nil && lines.count == 6 && lines[0].visible == "Notes é"
                && lines[2].hiddenCount > 60 && lines[3].visible == "Déjà très vu 👍 ici." && lines[5].visible == "Fourth line here.",
              lines.map { "\($0.hiddenCount)" }.joined(separator: ","))
        check("after styling, the text is the source", document.content.snapshot() == source)

        guard await keysArrive(in: document, "reveal") else { return }
        // keysArrive typed at the caret (start of line 1) and undid it: line 1 is now the caret's line.
        lines = drawn(document)
        check("after a key press, only the caret's line shows its markers",
              lines[0].visible == "# Notes é" && lines[2].hiddenCount > 60 && lines[3].hiddenCount == 4 && lines[5].hiddenCount == 4,
              lines.map { "\($0.hiddenCount)" }.joined(separator: ","))

        let target = index(of: "très", in: document, offset: 2)
        await click(on: target, in: document)
        lines = drawn(document)
        check("right after a click in a bold word, its markers wait: nothing moves under the pointer",
              caret(document) == target && lines[3].visible == "Déjà très vu 👍 ici.", "\(lines[3].visible)")
        await pause(EditorTextView.calmDelay + 0.3)
        lines = drawn(document)
        check("once the caret rests in a bold word, its markers show, only on the caret's line",
              caret(document) == target && lines[0].visible == "Notes é" && lines[3].visible == "Déjà **très** vu 👍 ici."
                && lines[2].hiddenCount > 60 && lines[5].hiddenCount == 4,
              "caret \(caret(document)) want \(target); \(lines.map { "\($0.hiddenCount)" }.joined(separator: ","))")
        check("after moving the caret, the text is the source", document.content.snapshot() == source && !document.isDocumentEdited)
    }

    // MARK: the editing proof

    func testEditingProof() async {
        guard let document = await openEditingFixture("proof") else { return }
        let source = Self.editingText
        let view = textView(document)
        guard await keysArrive(in: document, "proof") else { return }

        // 1. A click inside a word on a line with hidden markers puts the caret on that character.
        for (word, offset) in [("word and", 2), ("sure, because", 1), ("end.", 1), ("vu 👍", 1), ("line** here", 2)] {
            // Park the caret on the plain line first, so the target line has its markers hidden when clicked.
            await click(on: index(of: "Third", in: document, offset: 2), in: document)
            let target = index(of: word, in: document, offset: offset)
            let hiddenBefore = drawn(document)[sourceLine(document, at: target) - 1].hiddenCount
            await click(on: target, in: document)
            check("click inside \"\(word.prefix(4))\" on a line with \(hiddenBefore) hidden characters puts the caret on that character",
                  caret(document) == target && view.selectedRange().length == 0 && hiddenBefore > 0,
                  "caret \(caret(document)) want \(target)")
        }

        // A double click selects the word that was under the pointer, though its line is revealed by the first click.
        await click(on: index(of: "Third", in: document, offset: 2), in: document)
        let bold = (source as NSString).range(of: "bold")
        await click(on: bold.location + 1, in: document, clicks: 2)
        check("double click on a bold word selects that word", view.selectedRange() == bold, "selection \(view.selectedRange())")

        // 2. ← and → move one source character per press, across markers and across a line end.
        let afterTres = index(of: "très**", in: document, offset: 6) // right after the closing **
        await click(on: index(of: "vu 👍", in: document), in: document)
        var positions: [Int] = [caret(document)]
        for _ in 0..<9 {
            await press(.left)
            positions.append(caret(document))
        }
        let start = index(of: "vu 👍", in: document)
        check("← moves one source character per press, through the markers",
              positions == (0...9).map { start - $0 } && positions.contains(afterTres), "\(positions)")
        positions = []
        for _ in 0..<9 {
            await press(.right)
            positions.append(caret(document))
        }
        check("→ moves one source character per press, through the markers", positions == (1...9).map { start - 9 + $0 }, "\(positions)")
        // Over the emoji: one character, two UTF-16 units.
        let emoji = index(of: "👍", in: document)
        view.setSelectedRange(NSRange(location: emoji, length: 0))
        await press(.right)
        check("→ steps over an emoji as one character", caret(document) == emoji + 2, "caret \(caret(document))")
        await press(.left)
        check("← steps back over the emoji", caret(document) == emoji, "caret \(caret(document))")
        // Across a line end, both ways.
        let lineEnd = index(of: "ici.", in: document, offset: 4)
        view.setSelectedRange(NSRange(location: lineEnd, length: 0))
        await press(.right)
        check("→ at the end of a line goes to the start of the next", caret(document) == lineEnd + 1
            && view.revealedLine == (source as NSString).paragraphRange(for: NSRange(location: lineEnd + 1, length: 0)),
              "caret \(caret(document))")
        await press(.left)
        check("← at the start of a line goes to the end of the one above", caret(document) == lineEnd, "caret \(caret(document))")
        let lineStart = index(of: "Déjà", in: document)
        view.setSelectedRange(NSRange(location: lineStart, length: 0))
        await press(.left)
        check("← from the line below the long link lands at its end", caret(document) == lineStart - 1, "caret \(caret(document))")

        // ↑ and ↓ reach the line above and below.
        await click(on: index(of: "Third", in: document, offset: 3), in: document)
        let third = sourceLine(document, at: caret(document))
        await press(.up)
        // On the caret's line, the bold the caret is not next to stays hidden.
        check("↑ reaches the line above", sourceLine(document, at: caret(document)) == third - 1
            && view.revealedLine.map { NSLocationInRange(caret(document), $0) } == true
            && drawn(document)[third - 2].hiddenCount == 4, "line \(sourceLine(document, at: caret(document)))")
        await press(.down)
        await press(.down)
        check("↓ twice reaches the line below", sourceLine(document, at: caret(document)) == third + 1
            && view.revealedLine.map { NSLocationInRange(caret(document), $0) } == true
            && drawn(document)[third].hiddenCount == 4 && drawn(document)[third - 2].hiddenCount == 4,
              "line \(sourceLine(document, at: caret(document)))")
        await press(.up)
        await press(.up)
        await press(.up)
        check("↑ from the line under the long link goes into it", sourceLine(document, at: caret(document)) == third - 2,
              "line \(sourceLine(document, at: caret(document)))")
        check("moving the caret changed no byte", document.content.snapshot() == source && !document.isDocumentEdited)

        // 3. A shift-arrow selection over three lines selects the expected source range and reveals nothing.
        let from = index(of: "ici.", in: document, offset: 1)
        await click(on: from, in: document)
        await press(.right, [.shift])
        await press(.right, [.shift])
        check("a selection inside one line keeps that line revealed, not the bold it does not touch",
              view.selectedRange() == NSRange(location: from, length: 2) && view.revealedLine != nil
                && drawn(document)[3].hiddenCount == 4, "selection \(view.selectedRange())")
        for _ in 0..<24 { await press(.right, [.shift]) }
        let expected = NSRange(location: from, length: 26)
        let spans = sourceLine(document, at: NSMaxRange(expected)) - sourceLine(document, at: from)
        var lines = drawn(document)
        check("shift-→ over three lines selects the expected source range", view.selectedRange() == expected && spans == 2,
              "selection \(view.selectedRange()) spans \(spans + 1) lines")
        check("a selection that spans lines reveals nothing",
              view.revealedLine == nil && lines[3].hiddenCount == 4 && lines[5].hiddenCount == 4 && lines[0].visible == "Notes é",
              lines.map { "\($0.hiddenCount)" }.joined(separator: ","))
        await click(on: from, in: document)
        await press(.down, [.shift])
        await press(.down, [.shift])
        check("shift-↓ twice selects from the caret into the second line below",
              view.selectedRange().location == from && sourceLine(document, at: NSMaxRange(view.selectedRange())) == 6
                && view.revealedLine == nil, "selection \(view.selectedRange())")

        // A mouse drag over three lines. Nothing is revealed before it, during it, or after it.
        if let window = window(document) {
            let dragFrom = index(of: "très", in: document, offset: 2)
            let dragTo = index(of: "here.", in: document, offset: 2)
            let down = point(of: dragFrom, in: document, across: 0.1)
            let up = point(of: dragTo, in: document, across: 0.1)
            let middle = point(of: index(of: "Third", in: document, offset: 4), in: document)
            postMouse(.leftMouseDown, at: down, in: window)
            postMouse(.leftMouseDragged, at: middle, in: window)
            postMouse(.leftMouseDragged, at: up, in: window)
            await pause(0.3)
            let during = view.selectedRange()
            let revealedDuring = view.revealedLine
            postMouse(.leftMouseUp, at: up, in: window)
            await drain()
            lines = drawn(document)
            check("a mouse drag over three lines selects the expected source range",
                  view.selectedRange() == NSRange(location: dragFrom, length: dragTo - dragFrom),
                  "selection \(view.selectedRange()) want {\(dragFrom), \(dragTo - dragFrom)}, during the drag \(during)")
            check("the drag reveals nothing, during it and after it",
                  revealedDuring == nil && view.revealedLine == nil && lines[3].hiddenCount == 4 && lines[5].hiddenCount == 4,
                  "during \(String(describing: revealedDuring)) after \(String(describing: view.revealedLine))")

            // What is revealed never changes while the button is down.
            await click(on: index(of: "vu 👍", in: document), in: document)
            let fourth = view.revealedLine
            let inSixth = point(of: index(of: "Fourth", in: document, offset: 2), in: document)
            postMouse(.leftMouseDown, at: inSixth, in: window)
            await pause(0.3)
            let whileDown = view.revealedLine
            postMouse(.leftMouseUp, at: inSixth, in: window)
            await drain()
            check("what is revealed does not change while the mouse button is down, and follows the caret on release",
                  fourth != nil && whileDown == fourth && view.revealedLine != fourth
                    && sourceLine(document, at: caret(document)) == 6,
                  "before \(String(describing: fourth)) down \(String(describing: whileDown)) after \(String(describing: view.revealedLine))")
        }
        check("selecting changed no byte", document.content.snapshot() == source && !document.isDocumentEdited)

        // 4. Backspace next to a marker deletes one source character, and undo brings the bytes back.
        await click(on: index(of: "vu 👍", in: document), in: document)
        await press(.left) // now right after the closing ** of très
        check("the caret sits right after the closing marker", caret(document) == afterTres, "caret \(caret(document))")
        await press(.delete)
        let withoutStar = (source as NSString).replacingCharacters(in: NSRange(location: afterTres - 1, length: 1), with: "")
        check("Backspace after a closing marker deletes one source character",
              document.content.snapshot() == withoutStar && caret(document) == afterTres - 1 && document.isDocumentEdited,
              document.content.snapshot().debugDescription)
        await press("z", [.command])
        check("undo brings the bytes back", document.content.snapshot() == source && !document.isDocumentEdited
            && Array(document.bytesForSave()) == Array(source.utf8))
        let afterOpening = index(of: "**très", in: document, offset: 2)
        view.setSelectedRange(NSRange(location: afterOpening, length: 0))
        await press(.delete)
        let withoutOpening = (source as NSString).replacingCharacters(in: NSRange(location: afterOpening - 1, length: 1), with: "")
        check("Backspace after an opening marker deletes one source character", document.content.snapshot() == withoutOpening,
              document.content.snapshot().debugDescription)
        await press("z", [.command])
        check("undo brings the bytes back again, and nothing is left to undo",
              document.content.snapshot() == source && document.undoManager?.canUndo == false && !document.isDocumentEdited)
        await pause(0.1)
        lines = drawn(document)
        check("after the undo the line is styled as before",
              StyleChecks.runs(lines[3]) == "plain:Déjà ¦dim:**¦bold:très¦dim:**¦plain: vu ¦otherfont:👍¦plain: ici.", StyleChecks.runs(lines[3]))
    }

    // MARK: typing

    func testTyping() async {
        let url = write("render/typing.md", "start\n\nlast line\n")
        guard let document = await open(url) else {
            check("typing: opens", false)
            return
        }
        let view = textView(document)
        guard await keysArrive(in: document, "typing") else { return }
        view.setSelectedRange(NSRange(location: 5, length: 0))
        await type(" **word*")
        await pause(0.1)
        var lines = drawn(document)
        check("an open marker is not bold yet", StyleChecks.runs(lines[0]).contains("bold") == false, StyleChecks.runs(lines[0]))
        await type("*")
        await pause(0.1)
        lines = drawn(document)
        check("**word** turns bold when it is closed, with its markers shown on the caret's line",
              document.content.snapshot() == "start **word**\n\nlast line\n"
                && StyleChecks.runs(lines[0]) == "plain:start ¦dim:**¦bold:word¦dim:**", StyleChecks.runs(lines[0]))
        await click(on: index(of: "last", in: document, offset: 2), in: document)
        lines = drawn(document)
        check("with the caret elsewhere the markers are hidden", lines[0].visible == "start word"
            && StyleChecks.runs(lines[0]) == "plain:start ¦bold:word", StyleChecks.runs(lines[0]))
        check("after an edit, the text is exactly what was typed", document.content.snapshot() == "start **word**\n\nlast line\n")

        // No smart typing: quotes and dashes stay as typed. Return goes on with the list, the one
        // exception besides tables, and ⇧Return does not.
        view.setSelectedRange(NSRange(location: (document.content.string as NSString).length, length: 0))
        await type("- item \"q\" -- 'a' ...")
        await press(.returnKey, [.shift])
        await type("(c) 1/2\n")
        check("no smart quotes, no smart dashes, no replacement, no list continuation after ⇧Return",
              document.content.snapshot() == "start **word**\n\nlast line\n- item \"q\" -- 'a' ...\n(c) 1/2\n",
              document.content.snapshot().debugDescription)

        // Styling never adds an undo step: undo walks back through the typing only.
        var steps = 0
        while document.undoManager?.canUndo == true && steps < 60 {
            await press("z", [.command])
            steps += 1
        }
        check("undo takes back the typing and nothing else", document.content.snapshot() == "start\n\nlast line\n"
            && !document.isDocumentEdited && steps < 60, "\(steps) steps, text \(document.content.snapshot().debugDescription)")
        await pause(0.1)
        check("the file was never written", text(url) == "start\n\nlast line\n")
    }

    // MARK: find

    func testFind() async {
        guard let document = await openEditingFixture("find") else { return }
        let view = textView(document)
        guard let window = window(document) else { return }
        guard await keysArrive(in: document, "find") else { return }
        let source = Self.editingText as NSString

        await press("f", [.command])
        await until(2) { window.firstResponder !== view }
        await pause(0.3)
        let field = window.firstResponder as? NSTextView
        check("⌘F opens the find bar and puts the keyboard in it", field != nil && field !== view,
              String(describing: window.firstResponder))
        guard field != nil, field !== view else { return }

        func search(_ query: String) async -> Bool {
            await press("a", [.command])
            await type(query)
            let typed = (window.firstResponder as? NSTextView)?.string == query
            await press(.returnKey)
            await pause(0.2)
            return typed
        }

        // A word inside the text of the link.
        var typed = await search("wraps")
        check("find: control, the typed query lands in the find bar", typed, String(describing: (window.firstResponder as? NSTextView)?.string))
        check("find next lands on a word inside a link's text", view.selectedRange() == source.range(of: "wraps"),
              "selection \(view.selectedRange()) want \(source.range(of: "wraps"))")

        // Part of the hidden URL: the match is selected, and its line shows it.
        typed = await search("very/long")
        let hidden = source.range(of: "very/long")
        await pause(EditorTextView.calmDelay) // the link's markers show once the selection rests
        let lines = drawn(document)
        check("find next lands on part of a hidden URL", typed && view.selectedRange() == hidden,
              "selection \(view.selectedRange()) want \(hidden)")
        check("the link of the match shows its address, so the match can be seen; the bold on its line stays hidden",
              view.revealedLine == source.paragraphRange(for: hidden) && lines[2].hiddenCount == 4 && lines[3].hiddenCount == 4,
              "revealed \(String(describing: view.revealedLine))")
        await press(.escape)
        await until(2) { window.firstResponder === view }
        check("Escape closes the find bar and gives the keyboard back to the text", window.firstResponder === view)
        check("finding changed no byte", document.content.snapshot() == Self.editingText && !document.isDocumentEdited)
    }

    // MARK: links

    func testLinks() async {
        let other = write("links/other.md", "# Other\n")
        let script = write("links/run.command", "#!/bin/sh\necho hi\n")
        chmod(script.path, 0o755)
        write("links/data.csv", "a,b\n")
        write("links/unknown.zzz9", "?\n")
        let text = "A [web link](https://example.com/page?x=1) and [the other file](other.md#part) and https://bare.example.org/x here.\n"
            + "A [script](run.command), some [data](data.csv), a [missing file](nope.md) and [an anchor](#top).\n"
            + "An [app link](x-apple.systempreferences:com.apple.preference) and a [strange file](unknown.zzz9).\n"
        let url = write("links/main.md", text)
        guard let document = await open(url) else {
            check("links: opens", false)
            return
        }
        var external: [URL] = [], revealed: [URL] = []
        let openExternally = LinkOpener.openExternally, showInFinder = LinkOpener.showInFinder
        LinkOpener.openExternally = { external.append($0) }
        LinkOpener.showInFinder = { revealed.append($0) }
        defer {
            LinkOpener.openExternally = openExternally
            LinkOpener.showInFinder = showInFinder
        }
        guard await keysArrive(in: document, "links") else { return }
        let view = textView(document)

        // A plain click places the caret and opens nothing.
        let inWeb = index(of: "web link", in: document, offset: 3)
        await click(on: index(of: "A [script", in: document), in: document)
        await click(on: inWeb, in: document)
        check("a plain click on a link places the caret and opens nothing",
              caret(document) == inWeb && external.isEmpty && documents.count == 1, "caret \(caret(document)) opened \(external)")

        // ⌘-click: web link to the browser. The caret does not move.
        await click(on: index(of: "A [script", in: document), in: document)
        let parked = view.selectedRange()
        await click(on: inWeb, in: document, [.command])
        check("⌘-click on a web link opens it in the browser",
              external.map(\.absoluteString) == ["https://example.com/page?x=1"] && view.selectedRange() == parked,
              "opened \(external), caret \(view.selectedRange())")
        await click(on: index(of: "bare.example", in: document, offset: 2), in: document, [.command])
        check("⌘-click on a bare URL opens it", external.last?.absoluteString == "https://bare.example.org/x" && external.count == 2,
              "opened \(external)")

        // ⌘-click: a link to another Markdown file opens it in a new tab.
        await click(on: index(of: "the other file", in: document, offset: 4), in: document, [.command])
        await until(3) { self.document(at: other)?.editorController?.window?.isVisible == true }
        await drain()
        let opened = self.document(at: other)
        check("⌘-click on a link to another .md file opens it in a new tab",
              opened != nil && documents.count == 2 && tabs(window(document)).count == 2
                && frontTab(window(document)) === opened.flatMap { window($0) } && external.count == 2,
              "documents \(documents.count)")
        window(document)?.makeKeyAndOrderFront(nil)
        await drain()

        // Anything else opens with its default app, but nothing is ever run from a link.
        await click(on: index(of: "A [web", in: document), in: document)
        await click(on: index(of: "data](", in: document, offset: 1), in: document, [.command])
        check("⌘-click on a link to another kind of file hands it to its default app",
              external.count == 3 && external.last?.lastPathComponent == "data.csv", "opened \(external)")
        await click(on: index(of: "script](", in: document, offset: 2), in: document, [.command])
        check("⌘-click on a link to a script shows it in Finder and does not run it",
              external.count == 3 && revealed.map(\.lastPathComponent) == ["run.command"], "opened \(external) shown \(revealed)")
        await click(on: index(of: "missing file", in: document, offset: 2), in: document, [.command])
        await click(on: index(of: "an anchor", in: document, offset: 2), in: document, [.command])
        check("⌘-click on a missing file or a bare anchor does nothing", external.count == 3 && revealed.count == 1 && documents.count == 2)
        await click(on: index(of: "app link", in: document, offset: 2), in: document, [.command])
        check("⌘-click on a link that is neither web nor mail nor a file does nothing", external.count == 3 && revealed.count == 1,
              "opened \(external)")
        await click(on: index(of: "strange file", in: document, offset: 2), in: document, [.command])
        check("⌘-click on a file of an unknown kind shows it in Finder", external.count == 3
            && revealed.map(\.lastPathComponent) == ["run.command", "unknown.zzz9"], "shown \(revealed)")
        check("links: no byte changed", document.content.snapshot() == text && !document.isDocumentEdited)
    }
}
