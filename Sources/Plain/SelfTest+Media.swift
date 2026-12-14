import AppKit
import PlainKit

/// A picture, a movie or a drawing put in a note: a paste of a screenshot through ⌘V, a paste with
/// text, a drop of two files from elsewhere, a `/` pick, a copy that fails, an untitled note. On
/// pasteboards of its own, with real keys; the drop and the file chooser are what the system would
/// give, handed to the functions they call.
extension SelfTest {
    func testMedia() async {
        let url = write("media/note.md", "Intro.\n\n")
        guard let document = await open(url), let tab = window(document) else { return check("media: opens", false) }
        guard await keysArrive(in: document, "media") else { return }
        let view = textView(document)
        let board = NSPasteboard(name: NSPasteboard.Name("plain-selftest-media-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        view.pasteBoard = board
        func now() -> String { document.content.snapshot() }
        func caretAtEnd() { view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0)) }
        func shown() -> [String] { document.content.diagrams.map(\.destination) }
        let folder = url.deletingLastPathComponent()
        let png = picture()

        // ⌘V with a screenshot on the pasteboard: a PNG next to the note, its line at the caret.
        caretAtEnd()
        board.clearContents()
        board.setData(png, forType: .png)
        await press("v", [.command])
        await until(3) { now().contains("![](note-1.png)") }
        await drain()
        check("media: a pasted picture is saved as note-1.png and its line goes at the caret, the caret after it",
              now() == "Intro.\n\n![](note-1.png)\n" && bytes(folder.appendingPathComponent("note-1.png")) == Array(png)
                  && view.selectedRange() == NSRange(location: (now() as NSString).length, length: 0), now().debugDescription)
        await until(3) { view.diagrams.rects(in: view.bounds).count == 1 }
        let drawn = view.diagrams.rects(in: view.bounds)
        check("media: Plain shows it at once, drawn under its line", shown() == ["note-1.png"] && drawn.count == 1 && drawn[0].reason == nil,
              "\(shown()) \(drawn.map { "\($0.rect) \($0.reason ?? "drawn")" })")
        check("media: the tab is marked edited", document.isDocumentEdited)
        await press("z", [.command])
        check("media: one ⌘Z takes the line back, the file stays", now() == "Intro.\n\n" && listing(folder).contains("note-1.png"),
              now().debugDescription)

        // Text and a picture: the text, as before.
        caretAtEnd()
        board.clearContents()
        board.declareTypes([.string, .png], owner: nil)
        board.setString("copied words", forType: .string)
        board.setData(png, forType: .png)
        await press("v", [.command])
        await drain()
        check("media: a paste of text and a picture pastes the text", now() == "Intro.\n\ncopied words"
              && !listing(folder).contains("note-2.png"), now().debugDescription)
        await press("z", [.command])

        // A drop of two files from elsewhere, on the empty line: copied next to the note, one line each, one ⌘Z.
        let first = write("elsewhere/first shot.png", Array(png)), second = write("elsewhere/second.png", Array(png))
        let drag = NSPasteboard(name: NSPasteboard.Name("plain-selftest-drag-\(UUID().uuidString)"))
        defer { drag.releaseGlobally() }
        drag.clearContents()
        drag.writeObjects([first as NSURL, second as NSURL])
        caretAtEnd()
        let end = (view.string as NSString).length
        let line = view.firstRect(forCharacterRange: NSRange(location: end, length: 0), actualRange: nil)
        let at = tab.convertPoint(fromScreen: NSPoint(x: line.minX + 2, y: line.midY))
        let drop = MediaDrop(pasteboard: drag, location: at, window: tab)
        let types = Set(view.registeredDraggedTypes)
        let entered = view.draggingEntered(drop), updated = view.draggingUpdated(drop)
        check("media: the text takes a drag of files from Finder as a copy", types.contains(.fileURL) && entered == .copy && updated == .copy,
              "registered \(types.map(\.rawValue)) entered \(entered.rawValue) updated \(updated.rawValue)")
        let page = write("elsewhere/page.md", "# Page\n")
        let other = NSPasteboard(name: NSPasteboard.Name("plain-selftest-drag-md-\(UUID().uuidString)"))
        defer { other.releaseGlobally() }
        other.clearContents()
        other.writeObjects([page as NSURL])
        let mdDrop = MediaDrop(pasteboard: other, location: at, window: tab)
        let mdAnswer = view.draggingUpdated(mdDrop)
        let mdOwn = other.availableType(from: view.ownDragTypes) != nil
        check("media: a drag of a .md file is answered as before Plain took files", mdOwn || mdAnswer == [],
              "answer \(mdAnswer.rawValue), the view's own types take it: \(mdOwn)")
        let dropped = view.performDragOperation(drop)
        await until(3) { now().contains("second.png") }
        await drain()
        let expected = "Intro.\n\n![first shot](first%20shot.png)\n![second](second.png)\n"
        check("media: a drop of two files puts both, in order, each on its own line where dropped", dropped && now() == expected,
              now().debugDescription)
        check("media: both are copied next to the note, the originals left where they were",
              bytes(folder.appendingPathComponent("first shot.png")) == Array(png) && bytes(folder.appendingPathComponent("second.png")) == Array(png)
                  && bytes(first) == Array(png) && bytes(second) == Array(png), "\(listing(folder))")
        check("media: both are shown", shown() == ["first%20shot.png", "second.png"], "\(shown())")
        await until(3) { view.diagrams.rects(in: view.bounds).count == 2 }
        let places = view.diagrams.rects(in: view.bounds)
        check("media: both are drawn, as pictures, under their lines",
              places.count == 2 && places.allSatisfy { $0.reason == nil && $0.rect.height > 10 },
              "\(places.map { "\($0.shape.destination) \($0.rect) \($0.reason ?? "drawn")" })")
        await press("z", [.command])
        check("media: one ⌘Z takes both lines back", now() == "Intro.\n\n", now().debugDescription)

        // `/pic`, Return: the chooser's file, here given as it would give it.
        Document.chooserAnswer = { kind in kind == .picture ? first : nil }
        defer { Document.chooserAnswer = nil }
        caretAtEnd()
        await type("/pic")
        await until(2) { view.slash?.titles == ["Picture"] }
        let rows = view.slash?.titles ?? []
        await press(.returnKey)
        await until(3) { now().contains("first%20shot.png") }
        await drain()
        check("media: /pic lists Picture, and Return puts the chosen file on that line",
              rows == ["Picture"] && now() == "Intro.\n\n![first shot](first%20shot.png)\n", "\(rows) \(now().debugDescription)")
        await press("z", [.command])
        check("media: one ⌘Z gives back what was typed", now() == "Intro.\n\n/pic", now().debugDescription)
        caretAtEnd()
        for _ in 0..<4 { await press(.delete) }

        // A folder that cannot be written to: nothing goes in, the reason shows as for a failed save.
        let failures = Document.mediaFailures.count
        chmod(folder.path, 0o555)
        caretAtEnd()
        board.clearContents()
        board.setData(png, forType: .png)
        await press("v", [.command])
        let alert = await sheet(on: document)
        chmod(folder.path, 0o755)
        check("media: a copy that fails shows why and puts nothing in", alert != nil && now() == "Intro.\n\n"
              && Document.mediaFailures.count == failures + 1 && !listing(folder).contains("note-2.png"),
              "\(now().debugDescription) \(Document.mediaFailures.suffix(1))")
        if alert != nil { await press(.returnKey) }
        _ = await sheetGone(on: document)

        // A note never saved: the Save panel first; cancelled, nothing happens.
        await closeAll()
        _ = await choose("New", in: "File")
        guard let untitled = documents.first(where: { $0.fileURL == nil }) else { return check("media: a new tab", false) }
        textView(untitled).pasteBoard = board
        board.clearContents()
        board.setData(png, forType: .png)
        await press("v", [.command])
        let panel = await sheet(on: untitled)
        check("media: in a note never saved, a pasted picture asks where to save the note first", panel is NSSavePanel,
              String(describing: panel.map { Swift.type(of: $0) }))
        if let panel, let window = self.window(untitled) { window.endSheet(panel, returnCode: .cancel) }
        _ = await sheetGone(on: untitled)
        await drain()
        check("media: cancelled, nothing goes in", untitled.content.snapshot().isEmpty, untitled.content.snapshot().debugDescription)
        await closeAll()
    }

    /// An invented picture: a sky over a ridge, drawn in sRGB.
    func picture(width: Int = 40, height: Int = 24) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let sky = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.55, green: 0.72, blue: 0.92, alpha: 1),
                                                          CGColor(srgbRed: 0.93, green: 0.86, blue: 0.78, alpha: 1)] as CFArray, locations: nil)!
        context.drawLinearGradient(sky, start: CGPoint(x: 0, y: height), end: .zero, options: [])
        context.setFillColor(CGColor(srgbRed: 0.27, green: 0.36, blue: 0.33, alpha: 1))
        context.move(to: .zero)
        context.addLine(to: CGPoint(x: Double(width) * 0.35, y: Double(height) * 0.55))
        context.addLine(to: CGPoint(x: Double(width) * 0.6, y: Double(height) * 0.35))
        context.addLine(to: CGPoint(x: Double(width) * 0.8, y: Double(height) * 0.5))
        context.addLine(to: CGPoint(x: Double(width), y: Double(height) * 0.3))
        context.addLine(to: CGPoint(x: Double(width), y: 0))
        context.fillPath()
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    }
}

/// What a drop from Finder hands the view: its pasteboard and where it is over the window.
final class MediaDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?

    init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
    }

    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 2
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
