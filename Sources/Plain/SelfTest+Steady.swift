import AppKit
import PlainKit

/// No frame of half-styled text (22 Dec 2026): real keys in the real window, and every frame the
/// text view draws from the key on. Each one is the page as it was before the key or as it is once
/// the text is styled, never anything in between.
extension SelfTest {
    func testSteady() async {
        let table = """
            | Area | What we saw in the test | What to do about it | Owner |
            |---|---|---|---|
            | Sign in | The **reset link** is sent twice when the user clicks fast, and the second one is the only one that works | Send one link per minute and say so next to the button, then check the mail queue for older ones | Ana |
            | Billing | Invoices show the old address until the next day, see [the ticket](https://example.com/tickets/1234) | Refresh the address when it is saved, not at night | Ben |

            | Name | Role | Notes |
            |---|---|---|
            | Alice | **Dev** | ok |
            | Bob | Design | fine |

            Some **bold**, `code` and [a link](https://example.com/a/long/address) then here <!-- note: check this --> and *more* words.

            Last line.

            """
        let page = "A plain line of text that is there to fill the page with words. "
        let above = (0..<1650).map { "\(page)\($0)\n\n" }.joined(), below = (0..<60).map { "\n\(page)\($0)\n" }.joined()
        guard let frames = Frames() else { return check("steady: the frames are recorded", false) }
        defer { frames.stop() }

        for (size, text) in [("", "# Steady\n\n" + table), (", in a text of \((above + table).utf16.count / 1000) KB", above + table + below)] {
            guard let document = await open(write("steady/\(size.isEmpty ? "small" : "large").md", text)), let window = window(document) else {
                check("steady: the file opens\(size)", false)
                return
            }
            let view = textView(document)
            window.setContentSize(NSSize(width: 960, height: 700))
            view.scrollRangeToVisible((text as NSString).range(of: "Last line."))
            await pause(0.3)
            await click(on: index(of: "Last line.", in: document, offset: 3), in: document)
            guard await keysArrive(in: document, "steady\(size)") else { return }

            /// What the text view draws from here on: only the page as it was, then as it ends up.
            func steady(_ what: String, _ act: () async -> Void) async {
                await pause(0.7) // what shows once the caret rests
                let before = Frames.picture(of: view)
                frames.start(view)
                await act()
                await until(5) { document.content.isStyled }
                await pause(0.3)
                let drawn = frames.drawn
                frames.view = nil
                let after = Frames.picture(of: view)
                let odd = drawn.indices.filter { drawn[$0] != before && drawn[$0] != after }
                check("steady: \(what)\(size): no frame but the page before and after",
                      before != nil && before != after && drawn.last == after && odd.isEmpty,
                      "frames \(odd) of \(drawn.count) are neither, the page \(before == after ? "did not change" : "changed")")
            }
            for (place, what) in [("per minute", "in a cell that wraps"), ("Design", "in a table that fits"), ("then here", "on a line with a link")] {
                await click(on: index(of: place, in: document, offset: (place as NSString).length), in: document)
                await steady("x typed \(what)") { await type("x") }
                await steady("another \(what)") { await type("y") }
                await steady("⌫ \(what)") { await press(.delete) }
                await steady("⌘Z \(what)") { await press("z", [.command]) }
                let board = NSPasteboard(name: NSPasteboard.Name("com.clementrog.plain.selftest.steady"))
                board.clearContents()
                board.setString(" and **one**", forType: .string)
                view.pasteBoard = board
                await steady("⌘V \(what)") { await press("v", [.command]) }
            }

            // ↓ and ↑ over the --- row of each table: what is below it never moves.
            let last = index(of: "Last line.", in: document)
            for (head, body) in [("What to do", "Send one"), ("Role", "Dev")] {
                await click(on: index(of: head, in: document, offset: 1), in: document)
                await pause(0.7)
                let place = editor(document).caretRect(at: last).minY
                var places: [CGFloat] = []
                frames.start(view) { places.append(self.editor(document).caretRect(at: last).minY) }
                await press(.down)
                let down = sourceLine(document, at: caret(document))
                await press(.up)
                await pause(0.3)
                frames.view = nil
                check("steady: ↓ then ↑ from \(head)\(size): the row under the --- row, and the text below stays",
                      down == sourceLine(document, at: index(of: body, in: document)) && !places.isEmpty && places.allSatisfy { $0 == place },
                      "line \(down), below at \(place) then \(places)")
            }

            // A window made narrower, then wider: no frame lined up for the old width.
            var odd: [String] = []
            for width: CGFloat in [860, 700, 1000] {
                frames.start(view)
                window.setContentSize(NSSize(width: width, height: 700))
                await pause(0.3)
                let drawn = frames.drawn
                frames.view = nil
                let after = Frames.picture(of: view)
                let stale = drawn.filter { $0 != after }.count
                if stale > 0 || drawn.isEmpty { odd.append("\(Int(width)): \(stale) of \(drawn.count) frames") }
            }
            check("steady: another width of the window\(size): no frame lined up for the old one", odd.isEmpty, odd.joined(separator: ", "))
        }
        await closeAll()
    }

    /// A file full of tables opens with its tables lined up once, for the width its window takes, and
    /// every frame from the first is the top of the page as it stays (22 Dec 2026).
    func testOpening() async {
        let row = "| Billing | Invoices show the old address until the next day, see [the ticket](https://example.com/tickets/1234) and "
            + "the mail about it | Refresh the address when it is saved, not at night, then look for the older ones | Ben |\n"
        let head = "# Opening\n\n| Name | Role |\n|---|---|\n| Alice | **Dev** |\n\n| Area | What we saw | What to do | Owner |\n|---|---|---|---|\n"
        guard let frames = Frames() else { return check("opening: the frames are recorded", false) }
        defer { frames.stop() }

        /// The second size is laid out in pieces.
        func opens(_ name: String, _ width: CGFloat, _ what: String, rows: Int) async {
            let what = "\(what), \(rows) rows"
            frames.startNext(after: documents.map(textView))
            guard let document = await open(write("opening/\(name)-\(rows).md", head + String(repeating: row, count: rows))),
                  let window = window(document) else { return check("opening \(what): the file opens", false) }
            await pause(0.3)
            let drawn = frames.drawn
            frames.view = nil
            let after = Frames.picture(of: textView(document)), odd = drawn.filter { $0 != after }.count
            check("opening \(what): the tables are lined up once", document.content.timesAligned == 1, "\(document.content.timesAligned) times")
            let top = textView(document).visibleRect.minY
            check("opening \(what): every frame is the top of the page as it stays",
                  window.frame.width == width && top == 0 && !drawn.isEmpty && odd == 0,
                  "window \(window.frame.width) wide for \(width), scrolled to \(top), \(odd) of \(drawn.count) frames differ")
        }

        let wide = NSSize(width: min(1400, NSScreen.main?.visibleFrame.width ?? 1400), height: 600)
        let name = "PlainWindowCheck"
        defer {
            EditorWindowController.frameName = nil
            NSWindow.removeFrame(usingName: name)
        }
        for rows in [40, 800] {
            await closeAll()
            EditorWindowController.frameName = nil
            await opens("first", Theme.defaultWindowSize.width, "in a window of the default size", rows: rows)
            guard let window = documents.first.flatMap(window) else { return }
            window.setContentSize(wide)
            await opens("tab", wide.width, "as a tab of a wide window", rows: rows)
            window.saveFrame(usingName: name)
            EditorWindowController.frameName = name
            await closeAll()
            await opens("saved", wide.width, "in a window that takes its saved size", rows: rows)
        }
    }
}

/// Every frame a text view draws, as the picture of its page at that moment.
@MainActor
private final class Frames {
    private typealias Draw = @convention(c) (NSView, Selector, NSRect) -> Void
    private static let selector = #selector(NSView.draw(_:))
    private static var original: Draw?

    private let method: Method
    private let implementation: IMP
    var view: NSView?
    private(set) var drawn: [Data?] = []
    private var also: () -> Void = {}
    /// The views to leave out while the next one to draw is waited for.
    private var others: [NSView]?

    init?() {
        guard let method = class_getInstanceMethod(EditorTextView.self, Self.selector) else { return nil }
        self.method = method
        implementation = method_getImplementation(method)
        Self.original = unsafeBitCast(implementation, to: Draw.self)
        let recorded: @convention(block) (NSView, NSRect) -> Void = { [weak self] view, rect in
            Frames.original?(view, Frames.selector, rect)
            if let self, let others = self.others, !others.contains(view) {
                self.others = nil
                self.view = view
            }
            guard let self, view === self.view else { return }
            self.drawn.append(Frames.picture(of: view))
            self.also()
        }
        method_setImplementation(method, imp_implementationWithBlock(recorded))
    }

    func start(_ view: NSView, also: @escaping () -> Void = {}) {
        drawn = []
        self.also = also
        self.view = view
    }

    /// The same, for the first view to draw that is not one of these: that of a file about to open.
    func startNext(after others: [NSView]) {
        drawn = []
        also = {}
        view = nil
        self.others = others
    }

    func stop() { method_setImplementation(method, implementation) }

    /// The page as the view draws it now.
    static func picture(of view: NSView) -> Data? {
        let page = view.visibleRect
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(page.width), pixelsHigh: Int(page.height), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.translateBy(x: -page.minX, y: page.maxY)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        original?(view, selector, page)
        return bitmap.bitmapData.map { Data(bytes: $0, count: bitmap.bytesPerRow * bitmap.pixelsHigh) }
    }
}
