import AppKit
import PlainKit

/// File > Rename… and a double-click on the tab's title rename the file on disk.
extension SelfTest {
    private func path(_ document: Document) -> String? { document.fileURL.map { FileCodec.resolve($0).path } }

    /// The field, open and taking the keys.
    private func renameField() async -> Rename? {
        guard await until(2, { Rename.current?.popover.isShown == true }), let rename = Rename.current else { return nil }
        await until(2) { rename.field.currentEditor() != nil && NSApp.keyWindow === rename.field.window }
        await pause(0.2)
        return rename
    }

    private func renameGone() async -> Bool {
        let gone = await until(2) { Rename.current == nil }
        await pause(0.2)
        await drain()
        return gone
    }

    /// Two clicks on a view of the title bar, the second a double-click, as the mouse makes them.
    private func doubleClick(_ view: NSView, in rect: NSRect? = nil) async {
        guard let window = view.window else { return }
        let rect = rect ?? view.bounds
        let point = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        for clicks in [1, 2] {
            postMouse(.leftMouseDown, at: point, in: window, clicks: clicks)
            postMouse(.leftMouseUp, at: point, in: window, clicks: clicks)
        }
        await drain()
    }

    func testRename() async {
        let url = write("rename/plan.md", "# Plan\n\nOne.\n")
        let other = write("rename/other.md", "Other.\n")
        let taken = write("rename/taken.md", "Someone else's.\n")
        guard let document = await open(url) else { return check("rename: opens", false) }
        guard await keysArrive(in: document, "rename") else { return }
        let original = bytes(url)
        let item = NSApp.mainMenu?.items.first { $0.submenu?.title == "File" }?.submenu?.items.first { $0.title == "Rename…" }
        check("rename: File > Rename… is there, on ⌃⌘R", item?.keyEquivalent == "r" && item?.keyEquivalentModifierMask == [.control, .command])

        // File > Rename…, one tab, no unsaved edits. Escape first: nothing changes.
        check("rename: File > Rename… can be chosen", await choose("Rename…", in: "File"))
        guard let field = await renameField() else { return check("rename: File > Rename… opens a field", false) }
        let selected = field.field.currentEditor()?.selectedRange
        check("rename: the field holds the name, the part before the extension selected",
              field.field.stringValue == "plan.md" && selected == NSRange(location: 0, length: 4),
              "\(field.field.stringValue) \(String(describing: selected))")
        await type("nothing")
        await press(.escape)
        check("rename: Escape closes the field and changes nothing", await renameGone()
              && path(document) == url.path && bytes(url) == original && window(document)?.title == "plan.md")
        check("rename: after Escape the keys go to the text again", NSApp.keyWindow === window(document)
              && window(document)?.firstResponder === textView(document))

        // Return renames: the extension stays, the bytes stay.
        _ = await choose("Rename…", in: "File")
        guard await renameField() != nil else { return check("rename: the field opens again", false) }
        await type("roadmap")
        await press(.returnKey)
        let roadmap = url.deletingLastPathComponent().appendingPathComponent("roadmap.md")
        check("rename: Return renames the file on disk, the extension kept", await renameGone()
              && path(document) == roadmap.path && bytes(roadmap) == original && !FileManager.default.fileExists(atPath: url.path),
              "at \(path(document) ?? "nil")")
        check("rename: the tab's title is the new name", window(document)?.title == "roadmap.md", window(document)?.title ?? "nil")

        // Two tabs: a double-click on the name of the tab in front, with unsaved edits.
        guard let second = await open(other), let window = window(document) else { return check("rename: a second tab", false) }
        window.makeKeyAndOrderFront(nil)
        await until(2) { NSApp.keyWindow === window }
        await drain()
        textView(document).setSelectedRange(NSRange(location: 0, length: 0))
        await type("U")
        let anchor = Rename.titleAnchor(in: window)
        check("rename: the name on the tab in front is found in the row of tabs", anchor.view is TabStrip
              && anchor.view.convert(anchor.rect, to: nil).minX < 110,
              "\(Swift.type(of: anchor.view)) \(anchor.view.convert(anchor.rect, to: nil))")
        await pause(0.3)
        await doubleClick(anchor.view, in: anchor.rect)
        guard await renameField() != nil else {
            return check("rename: a double-click on the tab's title opens the field", false,
                         "key \(NSApp.keyWindow?.title ?? "none"), front \(frontTab(window)?.title ?? "none")")
        }
        check("rename: a double-click on the tab's title opens the field", true)
        await type("taken")
        await press(.returnKey)
        let refusedShown = Rename.current?.message.stringValue == "“taken.md” already exists in this folder. Choose another name."
        check("rename: a name that exists is refused with a plain message, the field stays open",
              refusedShown && Rename.current?.popover.isShown == true && !(Rename.current?.message.isHidden ?? true),
              Rename.current?.message.stringValue ?? "no field")
        check("rename: refused, nothing changes", text(taken) == "Someone else's.\n" && path(document) == roadmap.path
              && bytes(roadmap) == original && document.isDocumentEdited)
        // The name is typed again over the whole field.
        await press("a", [.command])
        await type("road map")
        await press(.returnKey)
        let spaced = url.deletingLastPathComponent().appendingPathComponent("road map.md")
        check("rename: with unsaved edits, renamed, the edits kept and still unsaved", await renameGone()
              && path(document) == spaced.path && bytes(spaced) == original && document.isDocumentEdited
              && document.content.string == "U# Plan\n\nOne.\n" && !FileManager.default.fileExists(atPath: roadmap.path),
              "at \(path(document) ?? "nil")")
        check("rename: the other tab is left alone", path(second) == other.path && text(other) == "Other.\n")

        // ⌘S writes at the new name only, with no question.
        await press("s", [.command])
        let asked = await sheet(on: document, timeout: 0.6)
        await until(2) { !document.isDocumentEdited }
        check("rename: ⌘S after writes at the new name only, asking nothing",
              asked == nil && text(spaced) == "U# Plan\n\nOne.\n" && !FileManager.default.fileExists(atPath: url.path)
                && !FileManager.default.fileExists(atPath: roadmap.path) && listing(url.deletingLastPathComponent()) == ["other.md", "road map.md", "taken.md"],
              "asked \(asked.map { labels(in: $0) } ?? "nothing"), files \(listing(url.deletingLastPathComponent()))")
        if asked != nil { await press(.escape); _ = await sheetGone(on: document) }

        // Plain --changes on the new name, as an agent runs it.
        SeenStore.flush()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--changes", spaced.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["PLAIN_STORE": SeenStore.folder.path]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        check("rename: Plain --changes on the new name still answers", process.terminationStatus == 0
              && out.contains("+++ \(spaced.path)") && out.contains("+U# Plan"), out)

        // One tab, no tab bar: a double-click on the title in the title bar. To .yml: shown as typed.
        second.updateChangeCount(.changeCleared)
        second.close()
        await until(2) { self.tabs(window).count == 1 }
        await drain()
        let title = Rename.titleAnchor(in: window).view
        check("rename: with one tab, the title in the title bar is found", (title as? NSTextField)?.stringValue == "road map.md",
              String(describing: Swift.type(of: title)))
        await doubleClick(title)
        guard await renameField() != nil else { return check("rename: a double-click on the title opens the field", false) }
        // Over the whole name: typed over the part before `.md` only, it would be `roadmap.yml.md`, as in Finder.
        await press("a", [.command])
        await type("roadmap.yml")
        await press(.returnKey)
        let yml = url.deletingLastPathComponent().appendingPathComponent("roadmap.yml")
        check("rename: to .yml, the tab shows the file as typed", await renameGone() && path(document) == yml.path
              && document.content.isYAML && document.fileType == DocumentController.yamlType && window.title == "roadmap.yml",
              "at \(path(document) ?? "nil")")
        // A double-click in the text is still a double-click in the text.
        await click(on: 3, in: document)
        let view = textView(document)
        let point = view.convert(view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: 3, length: 1), in: view.textContainer!).origin, to: nil)
        for clicks in [1, 2] {
            postMouse(.leftMouseDown, at: NSPoint(x: point.x + 2, y: point.y - 4), in: window, clicks: clicks)
            postMouse(.leftMouseUp, at: NSPoint(x: point.x + 2, y: point.y - 4), in: window, clicks: clicks)
        }
        await drain()
        check("rename: a double-click in the text opens no field", Rename.current == nil)

        // An untitled tab asks where to save, as Save As does.
        await closeAll()
        _ = await choose("New", in: "File")
        guard let untitled = documents.first(where: { $0.fileURL == nil }) else { return check("rename: a new tab", false) }
        _ = await choose("Rename…", in: "File")
        let panel = await sheet(on: untitled)
        check("rename: an untitled tab asks where to save", panel is NSSavePanel && Rename.current == nil,
              String(describing: panel.map { Swift.type(of: $0) }))
        if let panel, let window = self.window(untitled) { window.endSheet(panel) }
        _ = await sheetGone(on: untitled)
        await closeAll()
    }
}
