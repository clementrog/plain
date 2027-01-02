import AppKit
import PlainKit

/// The checks the app carries with it. `./check.sh` runs them.
enum Checks {
    /// True in any check run: nothing is then remembered between launches.
    static var running = false

    /// Returns nil when the arguments are not a headless check.
    static func runHeadless(_ arguments: [String]) -> Int32? {
        guard let command = arguments.first else { return nil }
        let rest = Array(arguments.dropFirst())
        let check: ([String]) -> Int32
        switch command {
        case "--roundtrip": check = roundTrip
        case "--render": check = render
        case "--dump": check = dump
        case "--check-files": check = FileChecks.run
        case "--check-styles": check = StyleChecks.run
        case "--check-changes": check = ChangeChecks.run
        case "--check-seen": check = SeenChecks.run
        case "--check-merge": check = MergeChecks.run
        case "--check-handoff": check = HandoffChecks.run
        case "--check-phone": check = PhoneChecks.run
        case "--check-themes": check = ThemeChecks.run
        case "--render-shortcuts": check = renderShortcuts
        case "--feedback": check = About.printFeedback
        default: return nil
        }
        running = true
        return check(rest)
    }

    // MARK: The shortcuts list

    /// Draws the list of shortcuts, as the "?" button shows it, to a PNG, light or dark.
    @MainActor static func renderShortcuts(_ arguments: [String]) -> Int32 {
        guard let path = arguments.first else {
            print("usage: Plain --render-shortcuts out.png [--dark]")
            return 2
        }
        NSApp.mainMenu = AppDelegate().buildMenu()
        NSApp.appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)
        let controller = Shortcuts.ListController()
        let scroll = controller.view as! NSScrollView
        guard let document = scroll.documentView else { return 1 }
        document.layoutSubtreeIfNeeded()
        let size = NSSize(width: scroll.frame.width, height: document.fittingSize.height)
        document.frame = NSRect(origin: .zero, size: size)
        let back = NSView(frame: document.frame)
        back.wantsLayer = true
        back.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        back.addSubview(document)
        back.layoutSubtreeIfNeeded()
        guard let rep = back.bitmapImageRepForCachingDisplay(in: back.bounds) else { return 1 }
        back.cacheDisplay(in: back.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { print("cannot write \(path)"); return 1 }
        print("SHORTCUTS: \(path)  \(Int(size.width))x\(Int(size.height)) pt")
        return 0
    }

    // MARK: Round trip

    /// For every path in the list: load it the way a document opens, take the bytes a save
    /// would write, compare with the bytes on disk. Reads only.
    static func roundTrip(_ arguments: [String]) -> Int32 {
        guard let listPath = arguments.first,
              let list = try? String(contentsOfFile: listPath, encoding: .utf8) else {
            print("usage: Plain --roundtrip <file with one path per line>")
            return 2
        }
        var read = 0, identical = 0
        var mismatches: [String] = [], refused: [String] = [], gone: [String] = []
        for line in list.split(separator: "\n", omittingEmptySubsequences: true) {
            let path = String(line)
            autoreleasepool {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                    gone.append(path)
                    return
                }
                read += 1
                let document = Document()
                do {
                    try document.load(data, name: (path as NSString).lastPathComponent)
                } catch {
                    refused.append(path)
                    return
                }
                if document.bytesForSave() == data { identical += 1 } else { mismatches.append(path) }
            }
        }
        for path in mismatches { print("MISMATCH  \(path)") }
        for path in refused { print("REFUSED (not UTF-8)  \(path)") }
        for path in gone { print("NOT READ (gone or unreadable)  \(path)") }
        print("ROUNDTRIP: \(read) files read, \(identical) identical, \(mismatches.count) mismatches, "
              + "\(refused.count) refused as not UTF-8, \(gone.count) not read")
        // A file that could not be read was not checked: that is a failure, not a pass.
        return mismatches.isEmpty && gone.isEmpty && identical + refused.count == read ? 0 : 1
    }

    // MARK: Render and dump

    private static func option(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// A document and its editor with no window, at a fixed width.
    static func offscreen(path: String, width: CGFloat) -> (Document, PlainEditorView)? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            print("cannot read \(path)")
            return nil
        }
        let document = Document()
        document.content.isYAML = DocumentController.type(of: URL(fileURLWithPath: path)) == DocumentController.yamlType
        do {
            try document.load(data, name: (path as NSString).lastPathComponent)
        } catch {
            print("refused: \(error.localizedDescription)")
            return nil
        }
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 400))
        editor.onLinkClick = { _ in }
        editor.onEmbed = { LinkOpener.file($0, from: URL(fileURLWithPath: path)).map { DiagramFiles.file(at: $0.path) } ?? .missing }
        editor.onEmbedOpenTitle = { LinkOpener.openTitle($0, from: URL(fileURLWithPath: path)) }
        return (document, editor)
    }

    /// The changes since a baseline file, given with `--baseline old.md`. False when it cannot be read.
    private static func setBaseline(_ arguments: [String], on editor: PlainEditorView) -> Bool {
        guard let path = option("--baseline", in: arguments) else { return true }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            print("cannot read \(path)")
            return false
        }
        // Read as a document is, so a BOM or a line end is compared as the editor holds it.
        let document = Document()
        do { try document.load(data, name: (path as NSString).lastPathComponent) } catch {
            print("refused: \(error.localizedDescription)")
            return false
        }
        editor.baseline = document.content.snapshot()
        editor.changeMarks.computeNow()
        return true
    }

    /// The font of a picture or a dump: `serif`, `rounded` or the name of a family. `--size` is its size.
    private static func useFont(_ arguments: [String]) {
        if arguments.contains("--sans") { Theme.use(.sans) }
        if let name = option("--font", in: arguments) { Theme.use(Theme.Face(rawValue: name)) }
        if let size = option("--size", in: arguments).flatMap({ Double($0) }) { Theme.use(size: size) }
    }

    /// Plain --render in.md out.png [--caret N] [--dark] [--sans | --font name] [--width W] [--max-height H] [--top-line N]
    ///     [--baseline old.md [--hover N]] [--note N] [--embed N] [--theme file.plaintheme]
    static func render(_ arguments: [String]) -> Int32 {
        guard arguments.count >= 2 else {
            print("usage: Plain --render in.md out.png [--caret N] [--dark] [--sans | --font name] [--in-pane] [--width W] [--max-height H] [--top-line N] "
                  + "[--baseline old.md [--hover N]] [--note N] [--embed N] [--theme file.plaintheme]")
            return 2
        }
        useFont(arguments)
        Theme.inPane = arguments.contains("--in-pane")
        if let path = option("--theme", in: arguments) {
            do { PlainEditorView.theme = try ThemeFile(Data(contentsOf: URL(fileURLWithPath: path))) } catch {
                print("\((path as NSString).lastPathComponent): \((error as? ThemeFile.Problem)?.description ?? error.localizedDescription)")
                return 1
            }
        }
        let dark = arguments.contains("--dark")
        let width = CGFloat(Double(option("--width", in: arguments) ?? "") ?? 760)
        let maxHeight = CGFloat(Double(option("--max-height", in: arguments) ?? "") ?? 2400)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        NSApp.appearance = appearance
        guard let (document, editor) = offscreen(path: arguments[0], width: width) else { return 1 }
        guard setBaseline(arguments, on: editor) else { return 1 }
        let textView = editor.textView
        textView.appearance = appearance
        let caret = option("--caret", in: arguments).flatMap { Int($0) }
        if let caret { textView.arm(caret: caret) }
        editor.layoutManager.ensureLayout(for: editor.container)
        // The poster of a movie is made off the main queue: the picture waits for it.
        let patience = Date().addingTimeInterval(5)
        while textView.diagrams.isLoading, Date() < patience { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        editor.layoutManager.ensureLayout(for: editor.container)
        let used = editor.layoutManager.usedRect(for: editor.container)
        let fullHeight = ceil(used.height) + Theme.textInset.height * 2
        // --top-line N starts the picture at that source line, to look at something far down a file.
        var top: CGFloat = 0
        if let line = option("--top-line", in: arguments).flatMap({ Int($0) }), line > 1 {
            let text = document.content.string as NSString
            var start = 0
            for _ in 1..<line where start < text.length {
                start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
            }
            if start < text.length {
                let glyph = editor.layoutManager.glyphIndexForCharacter(at: start)
                top = editor.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            }
        }
        let height = min(fullHeight - top, maxHeight)
        textView.frame = NSRect(x: 0, y: 0, width: width, height: fullHeight)
        // The whole text in view: what the pointer can reach is what is on screen.
        editor.setFrameSize(NSSize(width: width, height: fullHeight))
        // --hover N shows what the Nth red mark from the top holds, as the pointer over it does.
        if let hover = option("--hover", in: arguments).flatMap({ Int($0) }), !editor.changeMarks.showLabel(removal: hover) {
            print("no red mark \(hover) in the first \(Int(editor.frame.height)) pt")
            return 1
        }
        // --embed N shows the Open pill of the Nth picture or drawing from the top, as the pointer over it does.
        if let embed = option("--embed", in: arguments).flatMap({ Int($0) }) {
            let places = textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: width, height: fullHeight))
            guard embed >= 1, embed <= places.count, textView.diagrams.hover(at: NSPoint(x: places[embed - 1].rect.midX, y: places[embed - 1].rect.midY)),
                  textView.diagrams.hovered != nil else {
                print("no picture or drawing \(embed) to point at in the first \(Int(editor.frame.height)) pt")
                return 1
            }
        }
        // --note N shows the text of the Nth note mark from the top, as the pointer over it does.
        if let note = option("--note", in: arguments).flatMap({ Int($0) }), !textView.noteMarks.showCard(note: note) {
            print("no note mark \(note) in the first \(Int(editor.frame.height)) pt")
            return 1
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: Int(height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        bitmap.size = NSSize(width: width, height: height)
        appearance.performAsCurrentDrawingAppearance {
            textView.cacheDisplay(in: NSRect(x: 0, y: top, width: width, height: height), to: bitmap)
            // No window, so no blinking caret: draw a bar where it would be.
            if caret != nil, let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                let bar = editor.caretRect().offsetBy(dx: 0, dy: -top)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                NSColor.systemRed.setFill()
                NSRect(x: bar.minX, y: height - bar.maxY, width: 1.5, height: bar.height).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return 1 }
        do {
            try png.write(to: URL(fileURLWithPath: arguments[1]))
        } catch {
            print("cannot write \(arguments[1]): \(error.localizedDescription)")
            return 1
        }
        let changes = editor.baseline == nil ? "" : "\(editor.changeCount) changes  "
        let unchanged = document.bytesForSave() == (try? Data(contentsOf: URL(fileURLWithPath: arguments[0])))
        print("RENDER: \(arguments[1])  \(Int(width))x\(Int(height)) pt  \(dark ? "dark" : "light")  \(Theme.face.rawValue)  "
              + changes + "text unchanged \(unchanged)")
        return unchanged ? 0 : 1
    }

    /// Plain --dump in.md [--caret N] [--width W] [--sans | --font name] [--baseline old.md]
    /// Line by line: the text left visible, then the style of each run. With a baseline, then each change:
    /// its lines, the text tinted green (+) and what each red mark holds (-), at its place and length.
    static func dump(_ arguments: [String]) -> Int32 {
        guard let path = arguments.first else {
            print("usage: Plain --dump in.md [--caret N] [--width W] [--sans | --font name] [--baseline old.md]")
            return 2
        }
        useFont(arguments)
        let width = CGFloat(Double(option("--width", in: arguments) ?? "") ?? 760)
        guard let (document, editor) = offscreen(path: path, width: width) else { return 1 }
        if let caret = option("--caret", in: arguments).flatMap({ Int($0) }) { editor.textView.arm(caret: caret) }
        guard setBaseline(arguments, on: editor) else { return 1 }
        for line in Dump.lines(of: editor) { print(line.description) }
        for (index, note) in editor.textView.content?.notes.enumerated() ?? [].enumerated() {
            // A note on a block: the characters it marks, which are underlined. On words: the ones on a tint.
            let marked = note.marked.map { " marks \($0.location)/\($0.length)" + (note.isOnWholeBlock ? " (the whole block)" : "") }
                ?? note.words.map { " on \($0.location)/\($0.length)" } ?? ""
            print("NOTE \(index + 1): at \(note.range.location)/\(note.range.length) \(note.text.debugDescription)\(marked)")
        }
        if editor.baseline != nil {
            let text = document.content.string as NSString
            var lineStarts = [0]
            for index in 0..<text.length where text.character(at: index) == 10 { lineStarts.append(index + 1) }
            func number(_ position: Int) -> Int {
                var low = 0, high = lineStarts.count
                while low < high {
                    let middle = (low + high) / 2
                    if lineStarts[middle] <= position { low = middle + 1 } else { high = middle }
                }
                return low
            }
            for (index, block) in editor.changeMarks.blocks.enumerated() {
                let lines = block.lines.length == 0 ? "removed before line \(number(block.lines.location))"
                    : "lines \(number(block.lines.location))-\(number(NSMaxRange(block.lines) - 1))"
                let added = block.added.map { "+\(text.substring(with: $0).debugDescription)" }
                let removed = block.removed.map { "-\($0.text.debugDescription)@\($0.range.location)/\($0.range.length)" }
                print("CHANGE \(index + 1): \(lines)  " + (added + removed).joined(separator: " "))
            }
            print("CHANGES: \(editor.changeCount)")
        }
        let unchanged = document.bytesForSave() == (try? Data(contentsOf: URL(fileURLWithPath: path)))
        print("DUMP: text unchanged \(unchanged)")
        return unchanged ? 0 : 1
    }
}
