import AppKit
import AVKit
import PlainKit

/// An Excalidraw drawing in a live window: clicks on it, the caret on its line, and an agent
/// changing its file while the text is scrolled.
extension SelfTest {
    func testDiagrams() async {
        func drawing(height: Int) -> String {
            "{\"type\":\"excalidraw\",\"elements\":[{\"type\":\"rectangle\",\"id\":\"a\",\"x\":0,\"y\":0,\"width\":300,\"height\":\(height),\"backgroundColor\":\"#a5d8ff\"}]}"
        }
        let file = write("diagrams/flow.excalidraw", drawing(height: 100))
        let text = "Intro line.\n\n![Flow](flow.excalidraw)\n\n" + (1...120).map { "Line \($0).\n" }.joined()
        let url = write("diagrams/page.md", text)
        guard let document = await open(url), let window = window(document) else { return check("diagrams: opens", false) }
        var external: [URL] = []
        let openExternally = LinkOpener.openExternally, opens = LinkOpener.opensDiagrams
        LinkOpener.openExternally = { external.append($0) }
        LinkOpener.opensDiagrams = { _ in true }
        defer {
            LinkOpener.openExternally = openExternally
            LinkOpener.opensDiagrams = opens
        }
        guard await keysArrive(in: document, "diagrams") else { return }
        let view = textView(document)
        func place() -> NSRect? { view.diagrams.rects(in: view.bounds).first?.rect }
        guard let first = place() else { return check("diagrams: drawn", false) }
        check("diagrams: drawn at its size", abs(first.width / first.height - 320 / 120) < 0.2, "\(first)")

        let middle = view.convert(NSPoint(x: first.midX, y: first.midY), to: nil)
        await click(at: middle, in: window)
        let line = (text as NSString).range(of: "![Flow](flow.excalidraw)")
        check("diagrams: a click puts the caret on its line and opens nothing",
              external.isEmpty && caret(document) >= line.location && caret(document) <= NSMaxRange(line), "caret \(caret(document))")
        await until(2) { view.subviews.contains { $0 is NSTextInsertionIndicator } }
        let indicators = view.subviews.compactMap { $0 as? NSTextInsertionIndicator }
        check("diagrams: the caret is as tall as a line, not as the drawing", !indicators.isEmpty && indicators.allSatisfy { $0.frame.height < 2 * Theme.lineHeight },
              "\(indicators.map(\.frame))")
        for count in 1...2 {
            postMouse(.leftMouseDown, at: middle, in: window, clicks: count)
            postMouse(.leftMouseUp, at: middle, in: window, clicks: count)
        }
        await drain()
        check("diagrams: a double-click opens the file, once", external.map(\.lastPathComponent) == ["flow.excalidraw"], "\(external)")
        await click(at: middle, in: window, [.command])
        check("diagrams: a ⌘-click opens it too", external.count == 2, "\(external)")

        // An agent makes it taller while the text under it is being read: the text stays where it is.
        let reading = index(of: "Line 80.", in: document)
        view.scrollRangeToVisible(NSRange(location: view.string.utf16.count, length: 0))
        await drain()
        func onScreen() -> CGFloat {
            let layout = view.layoutManager!
            let rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: reading), effectiveRange: nil)
            return rect.minY - view.visibleRect.minY
        }
        let before = onScreen()
        try? Data(drawing(height: 500).utf8).write(to: file)
        await until(3) { (place()?.height ?? 0) > first.height + 100 }
        await drain()
        check("diagrams: a file an agent changed is drawn again", (place()?.height ?? 0) > first.height + 100, "\(String(describing: place()))")
        check("diagrams: the text in view stays where it is", abs(onScreen() - before) < 1, "\(before) \(onScreen())")
        // The top of the window inside the drawing, text in view under it.
        if let now = place() {
            view.scroll(NSPoint(x: 0, y: now.midY))
            await drain()
            let under = index(of: "Line 3.", in: document)
            func underOnScreen() -> CGFloat {
                let layout = view.layoutManager!
                return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: under), effectiveRange: nil).minY - view.visibleRect.minY
            }
            let was = underOnScreen()
            check("diagrams: control, the text under the drawing is in view", was > 0 && was < view.visibleRect.height, "\(was)")
            try? Data(drawing(height: 700).utf8).write(to: file)
            await until(3) { (place()?.height ?? 0) > now.height + 100 }
            await drain()
            check("diagrams: with the window's top in the drawing, the text under it stays where it is", abs(underOnScreen() - was) < 1, "\(was) \(underOnScreen())")
        }
        check("diagrams: the text is as typed and the tab not edited", document.content.snapshot() == text && !document.isDocumentEdited)
        check("diagrams: the text's file was never written", self.text(url) == text)
        await longSource(drawing(height: 100))
        await embedStates(drawing(height: 100))
        await movies()
    }

    /// A local movie in a live window (12 Dec 2026): Play swaps in the Mac's own player where the
    /// poster is and moves nothing, it pauses scrolled away or behind another tab, another clip
    /// takes its place, it ends on its poster, and a closed tab plays no more. Invented movies.
    private func movies() async {
        let text = "Intro line.\n\n![One](one.mov \"The first clip\")\n\nBetween.\n\n![Two](two.mp4)\n\n" + (1...120).map { "Line \($0).\n" }.joined()
        let url = write("movies/page.md", text)
        let folder = url.deletingLastPathComponent()
        guard StyleChecks.writeMovie(to: folder.appendingPathComponent("one.mov"), seconds: 20),
              StyleChecks.writeMovie(to: folder.appendingPathComponent("two.mp4"), width: 240, height: 120, seconds: 4) else {
            return check("movies: the test's own movies are written", false)
        }
        // Larger than a picture may be: it is played from its file all the same.
        StyleChecks.pad(movie: folder.appendingPathComponent("one.mov"), to: 21_000_000)
        var external: [URL] = []
        let openExternally = LinkOpener.openExternally
        LinkOpener.openExternally = { external.append($0) }
        defer { LinkOpener.openExternally = openExternally }
        guard let document = await open(url), let window = window(document) else { return check("movies: opens", false) }
        guard await keysArrive(in: document, "movies") else { return }
        let view = textView(document)
        func places() -> [Diagrams.Place] { view.diagrams.rects(in: view.bounds) }
        func inWindow(_ rect: NSRect) -> NSPoint { view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil) }
        func players() -> [AVPlayerView] { view.subviews.compactMap { $0 as? AVPlayerView } }
        func top(of words: String) -> CGFloat {
            let layout = view.layoutManager!
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index(of: words, in: document)), effectiveRange: nil).minY
        }
        await until(8) { !view.diagrams.isLoading && places().count == 2 }
        await drain()
        await click(on: 3, in: document)
        guard places().count == 2, let one = places().first, let two = places().last, let onePlay = one.play, let twoPlay = two.play else {
            return check("movies: two posters, each with its Play", false, "\(places())")
        }
        check("movies: each shows its first frame at its size, and its length",
              one.rect.size == CGSize(width: 160, height: 90) && two.rect.size == CGSize(width: 240, height: 120) && one.movie?.poster != nil
              && one.movie?.length == "0:20" && two.movie?.length == "0:04", "\(one.rect) \(two.rect) \(one.movie?.length ?? "nil") \(two.movie?.length ?? "nil")")

        // Play, with the mouse: the player is where the poster was, and nothing else changed.
        let between = top(of: "Between.")
        await click(at: inWindow(onePlay), in: window)
        guard let first = view.diagrams.playback else { return check("movies: a click on Play starts the player", false, "\(players())") }
        check("movies: Play puts the Mac's own player exactly where the poster is", first.view.frame == one.rect && players().count == 1 && first.view.superview === view,
              "\(first.view.frame) for \(one.rect)")
        check("movies: Play keeps the caret, moves no text and opens nothing",
              caret(document) == 3 && top(of: "Between.") == between && places().first?.rect == one.rect && external.isEmpty
              && window.firstResponder === view && document.content.snapshot() == text,
              "caret \(caret(document)), Between at \(top(of: "Between.")) for \(between), \(external.count) opened")
        await until(8) { first.player.timeControlStatus == .playing && first.player.currentTime().seconds > 0.3 }
        check("movies: it plays, a file of 21 MB", first.player.rate == 1 && first.player.currentTime().seconds > 0.3, "rate \(first.player.rate) at \(first.player.currentTime().seconds) s")
        await until(3) { first.view.isReadyForDisplay && first.view.alphaValue == 1 }
        check("movies: the player shows once it has a frame", first.view.isReadyForDisplay && first.view.alphaValue == 1,
              "ready \(first.view.isReadyForDisplay) alpha \(first.view.alphaValue)")

        // Scrolled out of view it pauses, and stays paused, where it was, when it comes back.
        view.scrollRangeToVisible(NSRange(location: view.string.utf16.count, length: 0))
        await until(3) { first.player.rate == 0 }
        check("movies: scrolled out of view, it pauses", first.player.rate == 0 && !first.view.frame.intersects(view.visibleRect), "rate \(first.player.rate)")
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        await drain()
        await pause(0.3)
        check("movies: back in view it stays paused, in its place", first.player.rate == 0 && view.diagrams.playback === first && first.view.frame == one.rect,
              "rate \(first.player.rate)")

        // Another clip: the one player of the view is its own, the first is back on its poster.
        await click(at: inWindow(twoPlay), in: window)
        guard let second = view.diagrams.playback, second !== first else { return check("movies: Play on another clip starts it", false) }
        check("movies: a second Play takes the player, and the first is paused on its poster",
              second.destination == "two.mp4" && second.view.frame == two.rect && first.player.rate == 0 && players().count == 1 && places().first?.play != nil,
              "\(second.destination) \(second.view.frame), first rate \(first.player.rate), \(players().count) players")
        // It plays to its end: the poster and Play are back, and Play plays it again from its start.
        await until(10) { view.diagrams.playback == nil }
        check("movies: at its end the poster and its Play are back", view.diagrams.playback == nil && players().isEmpty && places().last?.play == twoPlay,
              "\(players().count) players")
        await click(at: inWindow(twoPlay), in: window)
        let again = view.diagrams.playback
        await until(5) { (again?.player.currentTime().seconds ?? 0) > 0.2 }
        check("movies: Play plays it again from its start", again != nil && again?.player.rate == 1 && (again?.player.currentTime().seconds ?? 9) < 3,
              "at \(again?.player.currentTime().seconds ?? -1) s")

        // Another tab in front: this one pauses. Closed while it plays: it plays no more.
        await click(at: inWindow(onePlay), in: window)
        guard let last = view.diagrams.playback else { return check("movies: Play again", false) }
        await until(5) { last.player.currentTime().seconds > 0.2 }
        let other = write("movies/other.md", "Another tab.\n")
        let otherDocument = await open(other)
        await until(3) { last.player.rate == 0 }
        check("movies: another tab in front, it pauses", last.player.rate == 0 && view.diagrams.playback === last, "rate \(last.player.rate)")
        otherDocument?.close()
        await drain()
        await until(3) { self.frontTab(window) === window }
        last.player.play()
        await until(5) { last.player.timeControlStatus == .playing }
        check("movies: control, it plays again before its tab closes", last.player.rate == 1, "rate \(last.player.rate)")
        check("movies: the text is as typed, the tab not edited, the file never written",
              document.content.snapshot() == text && !document.isDocumentEdited && self.text(url) == text)
        document.close()
        await drain()
        check("movies: its tab closed, it plays no more", last.player.rate == 0 && view.diagrams.playback == nil && last.view.superview == nil, "rate \(last.player.rate)")
    }

    /// What every embed does, whatever its file (12 Dec 2026): the Open pill under the pointer, ⌘Return
    /// anywhere on its line, a click on its caption, and the block of a file that is not there yet.
    private func embedStates(_ drawing: String) async {
        _ = write("diagrams/day.excalidraw", drawing)
        let text = "Intro line.\n\n![](day.excalidraw \"What the day looks like\")\n\nBetween.\n\n![Later](later.excalidraw)\n\nAfter it.\n"
        let url = write("diagrams/states.md", text)
        var external: [URL] = []
        let openExternally = LinkOpener.openExternally, opens = LinkOpener.opensDiagrams, appName = LinkOpener.appName
        LinkOpener.openExternally = { external.append($0) }
        LinkOpener.opensDiagrams = { _ in true }
        LinkOpener.appName = { _ in "Excalidraw" }
        defer {
            LinkOpener.openExternally = openExternally
            LinkOpener.opensDiagrams = opens
            LinkOpener.appName = appName
        }
        guard let document = await open(url), let window = window(document) else { return check("diagrams: the states open", false) }
        guard await keysArrive(in: document, "diagrams states") else { return }
        let view = textView(document)
        func places() -> [Diagrams.Place] { view.diagrams.rects(in: view.bounds) }
        func inWindow(_ rect: NSRect) -> NSPoint { view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil) }
        func point(at place: NSPoint) {
            // Posting a move does not move the test Mac's pointer into AppKit's tracking area.
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            view.mouseMoved(with: event)
        }
        await click(on: 0, in: document)
        guard places().count == 2, let rest = places().first, let pill = rest.pill else {
            return check("diagrams: a drawing and a block, the drawing with a pill", false, "\(places())")
        }
        // The pointer on the drawing: the pill, named after the app, and nothing moves.
        point(at: inWindow(rest.rect))
        await drain()
        check("diagrams: the pointer on a drawing shows Open in its app, and nothing moves",
              view.diagrams.hovered == rest.shape.range.location && rest.open == "Open in Excalidraw" && places().first?.rect == rest.rect && caret(document) == 0,
              "\(String(describing: view.diagrams.hovered)) \(rest.open ?? "nil") \(String(describing: places().first?.rect)) caret \(caret(document))")
        point(at: inWindow(pill))
        await click(at: inWindow(pill), in: window)
        check("diagrams: a click on the pill opens the file and leaves the caret", external.map(\.lastPathComponent) == ["day.excalidraw"] && caret(document) == 0,
              "\(external) caret \(caret(document))")
        // ⌘Return on its line, its alt empty: the same Open.
        await click(at: inWindow(rest.rect), in: window)
        let line = (text as NSString).range(of: "![](day.excalidraw \"What the day looks like\")")
        await press(.returnKey, [.command])
        check("diagrams: ⌘Return on the line of a drawing with no alt opens it",
              external.count == 2 && NSLocationInRange(caret(document), NSRange(location: line.location, length: line.length + 1)) && document.content.snapshot() == text,
              "\(external.count) opened, caret \(caret(document))")
        // A click on the caption: the caret at the end of the title.
        await click(on: 0, in: document)
        if let caption = places().first?.caption {
            await click(at: view.convert(NSPoint(x: caption.minX + 30, y: caption.maxY - 6), to: nil), in: window)
            let title = (text as NSString).range(of: "What the day looks like")
            check("diagrams: a click on a caption puts the caret at the end of its title", caret(document) == NSMaxRange(title) && external.count == 2,
                  "caret \(caret(document)) for \(NSMaxRange(title))")
        }
        // The file that is not there: a block. A click on it goes to the path, and the drawing
        // appears by itself when an agent writes the file.
        await click(on: 0, in: document)
        guard let block = places().last, block.reason != nil else { return check("diagrams: a missing file has a block", false, "\(places())") }
        await click(at: view.convert(NSPoint(x: block.rect.minX + 30, y: block.rect.minY + 8), to: nil), in: window)
        let path = (text as NSString).range(of: "later.excalidraw")
        check("diagrams: a click on the block of a missing file puts the caret at the end of its path",
              block.reason?.hasPrefix("Not found next to this note.") == true && block.button == nil && caret(document) == NSMaxRange(path) && external.count == 2,
              "\(block.reason ?? "nil") caret \(caret(document)) for \(NSMaxRange(path))")
        _ = write("diagrams/later.excalidraw", drawing)
        await until(3) { places().last?.reason == nil }
        await drain()
        check("diagrams: the file written later, its drawing takes the block's place by itself",
              places().count == 2 && places().last?.reason == nil && places().last?.open == "Open in Excalidraw", "\(String(describing: places().last))")
        check("diagrams: the states, the text is as typed and the file never written",
              document.content.snapshot() == text && !document.isDocumentEdited && self.text(url) == text)
    }

    /// A source too long for its row wraps when its line is revealed, and moves the drawing down
    /// (12 Dec 2026). Invented words.
    private func longSource(_ drawing: String) async {
        _ = write("diagrams/tour.excalidraw", drawing)
        let alt = "Storyboard of the onboarding tour, frame by frame: the welcome card, the first note typed by hand, a drawing dropped beside it, the caret walking through its source, and the last frame where everything settles back into place before the reader moves on"
        let source = "![\(alt)](tour.excalidraw)"
        let text = "Intro line.\n\n\(source)\n\nAfter it.\n" + (1...12).map { "Below \($0).\n" }.joined()
        let url = write("diagrams/tour.md", text)
        guard let document = await open(url), let window = window(document) else { return check("diagrams: a long source opens", false) }
        var external: [URL] = []
        let openExternally = LinkOpener.openExternally, opens = LinkOpener.opensDiagrams
        LinkOpener.openExternally = { external.append($0) }
        LinkOpener.opensDiagrams = { _ in true }
        defer {
            LinkOpener.openExternally = openExternally
            LinkOpener.opensDiagrams = opens
        }
        guard await keysArrive(in: document, "diagrams long source") else { return }
        let view = textView(document), layout = view.layoutManager!
        func place() -> NSRect? { view.diagrams.rects(in: view.bounds).first?.rect }
        let line = (text as NSString).range(of: source)
        await click(on: 0, in: document)
        guard let rest = place() else { return check("diagrams: a long source, drawn", false) }
        // A double-click at the top edge of the drawing: the first click reveals the source, which
        // wraps and moves the drawing down from under the pointer. The second still opens it.
        let edge = view.convert(NSPoint(x: rest.midX, y: rest.minY + 4), to: nil)
        await click(at: edge, in: window)
        let moved = (place()?.minY ?? 0) - rest.minY
        check("diagrams: a long source wraps on its line and moves the drawing down by its rows",
              moved >= Theme.lineHeight && moved.truncatingRemainder(dividingBy: Theme.lineHeight) < 0.5, "\(rest) moved \(moved)")
        postMouse(.leftMouseDown, at: edge, in: window, clicks: 2)
        postMouse(.leftMouseUp, at: edge, in: window, clicks: 2)
        await drain()
        check("diagrams: a double-click at its first edge opens the drawing, once", external.map(\.lastPathComponent) == ["tour.excalidraw"], "\(external)")
        // A click on its last wrapped row puts the caret there, opens nothing, and the drawing stays under it.
        let closing = layout.glyphIndexForCharacter(at: NSMaxRange(line) - 1)
        var lastRow = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: closing, effectiveRange: &lastRow)
        let glyph = layout.boundingRect(forGlyphRange: NSRange(location: closing, length: 1), in: view.textContainer!)
        let target = NSPoint(x: glyph.midX + view.textContainerOrigin.x, y: glyph.midY + view.textContainerOrigin.y)
        await click(at: view.convert(target, to: nil), in: window)
        let rowCharacters = layout.characterRange(forGlyphRange: lastRow, actualGlyphRange: nil)
        check("diagrams: a click on the last wrapped row puts the caret there",
              rowCharacters.location > line.location && NSLocationInRange(caret(document), NSRange(location: rowCharacters.location, length: rowCharacters.length + 1))
              && external.count == 1 && abs((place()?.minY ?? 0) - rest.minY - moved) < 0.5,
              "caret \(caret(document)), row \(rowCharacters), \(external.count) opened, \(String(describing: place()))")
        await until(2) { view.subviews.contains { $0 is NSTextInsertionIndicator } }
        let indicators = view.subviews.compactMap { $0 as? NSTextInsertionIndicator }
        check("diagrams: on the last wrapped row the caret is as tall as a line", !indicators.isEmpty && indicators.allSatisfy { $0.frame.height < 2 * Theme.lineHeight },
              "\(indicators.map(\.frame))")
        // A double-click on a word of a later row selects that word: the source stays as drawn.
        let word = (text as NSString).range(of: "settles")
        var firstRow = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: line.location), effectiveRange: &firstRow)
        let firstRowEnd = NSMaxRange(layout.characterRange(forGlyphRange: firstRow, actualGlyphRange: nil))
        await click(on: word.location + 3, in: document, clicks: 2)
        check("diagrams: a double-click on a word of a wrapped row selects it",
              word.location >= firstRowEnd && view.selectedRange() == word && external.count == 1,
              "\(view.selectedRange()) for \(word), first row ends at \(firstRowEnd)")
        // Its source still shown, a double-click on a word under the drawing selects that word.
        let after = (text as NSString).range(of: "After")
        await click(on: after.location + 2, in: document, clicks: 2)
        check("diagrams: with the source shown, a double-click under the drawing selects the word there",
              view.selectedRange() == after, "\(view.selectedRange()) for \(after)")
        await click(on: index(of: "After it.", in: document), in: document)
        check("diagrams: the caret gone, the drawing is back where it was", place() == rest, "\(rest) \(String(describing: place()))")
        check("diagrams: a long source, the text is as typed and the file never written",
              document.content.snapshot() == text && !document.isDocumentEdited && self.text(url) == text)
    }
}
