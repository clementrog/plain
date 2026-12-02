import AppKit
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
    }
}
