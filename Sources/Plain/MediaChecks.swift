import AppKit
import PlainKit

/// Adding a picture, a movie or a drawing to a note: the line written and the caret, the path
/// written and that Plain reads it back as that file, where the file goes, the `/` rows and the
/// palette item, and which pastes become files. Files only in a temporary folder.
extension StyleChecks {
    private static func mediaCaret(_ string: String) -> (text: String, caret: Int) {
        let text = string as NSString
        let at = text.range(of: "‸")
        return (text.replacingCharacters(in: at, with: ""), at.location)
    }

    /// `lines` put at the caret, or in place of the `/` before it and what follows, and the text
    /// and caret after, `‸` for the caret; "none" when nothing goes.
    private static func embedded(_ lines: [String], _ before: String, slash: Bool = false, typed: String? = nil) -> String {
        let (text, at) = mediaCaret(before)
        let source = text as NSString
        var range = NSRange(location: at, length: 0)
        if slash { range = source.range(of: "/", options: .backwards, range: NSRange(location: 0, length: at)); range.length = at - range.location }
        guard let change = Media.change(lines, replacing: range, typed: typed ?? source.substring(with: range), in: source) else { return "none" }
        let result = source.replacingCharacters(in: change.range, with: change.text) as NSString
        return result.replacingCharacters(in: NSRange(location: change.selection.location, length: 0), with: "‸")
    }

    private static func expectEmbed(_ name: String, _ lines: [String], _ before: String, _ after: String, slash: Bool = false) {
        let got = embedded(lines, before, slash: slash)
        var shown = true
        if after != "none" {
            // Each line is what Plain shows as an embed, read by the styler on the whole result.
            let text = after.replacingOccurrences(of: "‸", with: "")
            let found = Styler.style(text).diagrams.map { (text as NSString).substring(with: $0.range) }
            shown = lines.allSatisfy(found.contains)
        }
        record("media: \(name)", got == after && shown, "got \(got.debugDescription), want \(after.debugDescription), shown \(shown)")
    }

    static func media() {
        let a = "![shot](shot.png)", b = "![clip](clip.mov)"
        // Where the line goes, and the caret: on the line after it.
        expectEmbed("on an empty note, just the embed, the caret on the line after", [a], "‸", a + "\n‸")
        expectEmbed("on an empty line between paragraphs, just the embed", [a], "one\n\n‸\n\ntwo", "one\n\n" + a + "\n‸\ntwo")
        expectEmbed("on the empty last line after text, just the embed", [a], "Intro.\n‸", "Intro.\n" + a + "\n‸")
        expectEmbed("in the middle of a paragraph, on its own line after the caret's", [a], "one two‸ three\nnext\n",
                    "one two three\n" + a + "\n‸next\n")
        expectEmbed("at the end of the last line, a line after it for the caret", [a], "one‸", "one\n" + a + "\n‸")
        expectEmbed("in a list item, after it with a blank line, out of the list", [a], "- item‸\n- two\n",
                    "- item\n\n" + a + "\n‸- two\n")
        expectEmbed("on an empty list item, in its place, out of the list", [a], "- one\n- ‸\n", "- one\n\n" + a + "\n‸")
        expectEmbed("in a quote, after it with a blank line", [a], "> quoted‸\n\nafter", "> quoted\n\n" + a + "\n‸\nafter")
        expectEmbed("after a table row, with a blank line", [a], "| a |\n|---|\n| b‸ |\n", "| a |\n|---|\n| b |\n\n" + a + "\n‸")
        expectEmbed("above a --- line, a blank after it, so it is no heading", [a], "‸\n---\n", a + "\n‸\n---\n")
        expectEmbed("with \\r\\n line endings, \\r\\n", [a], "one\r\n‸\r\ntwo", "one\r\n" + a + "\r\n‸two")
        expectEmbed("in the middle of a \\r\\n paragraph", [a], "one‸ two\r\nthree", "one two\r\n" + a + "\r\n‸three")
        expectEmbed("several files: one line each, in order", [a, b], "‸", a + "\n" + b + "\n‸")
        expectEmbed("several files in a paragraph", [a, b], "one‸\ntwo", "one\n" + a + "\n" + b + "\n‸two")
        expectEmbed("not in a code block", [a], "```\ncode‸\n```\n", "none")
        expectEmbed("not in front matter", [a], "---\ntitle: x‸\n---\nText\n", "none")
        // From the `/` menu: what was typed goes.
        expectEmbed("/ alone on its line: the embed takes its place", [a], "Intro.\n\n/pic‸", "Intro.\n\n" + a + "\n‸", slash: true)
        expectEmbed("/ after a list marker: the line goes, out of the list", [a], "- one\n- /img‸\n", "- one\n\n" + a + "\n‸", slash: true)
        expectEmbed("/ before text: the text stays, the embed after it", [a], "/pic‸word\n", "word\n" + a + "\n‸", slash: true)
        let (typedText, typedAt) = mediaCaret("/pix‸\n")
        let moved = Media.change([a], replacing: NSRange(location: 0, length: typedAt), typed: "/pic", in: typedText as NSString)
        record("media: what was typed changed since: it stays, the embed goes in after it",
               moved.map { (typedText as NSString).replacingCharacters(in: $0.range, with: $0.text) } == "/pix\n" + a + "\n", "\(String(describing: moved))")

        // The path written, read back by the embed reader as that very file.
        let folder = FileCodec.resolve(FileManager.default.temporaryDirectory.appendingPathComponent("plain-media-\(UUID().uuidString.prefix(8))"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("note.md")
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("sub dir"), withIntermediateDirectories: true)
        try? Data("# Note\n".utf8).write(to: note)
        for (name, written) in [("plain.png", "plain.png"), ("a shot.png", "a%20shot.png"), ("shot (1).png", "shot%20%281%29.png"),
                                ("café é.png", "café%20é.png"), ("#1.png", "%231.png"), ("why?.mov", "why%3F.mov"), ("100%.png", "100%25.png"),
                                ("a:b.png", "a%3Ab.png"), ("x&amp;y.excalidraw", "x%26amp;y.excalidraw"), ("[x].png", "%5Bx%5D.png"),
                                ("sub dir/in (here).png", "sub%20dir/in%20%28here%29.png")] {
            let file = folder.appendingPathComponent(name)
            try? Data([1, 2, 3]).write(to: file)
            let destination = Media.destination(name)
            let line = Media.line(alt: (name as NSString).deletingPathExtension, destination: destination)
            let shapes = Styler.style("Intro\n\n" + line + "\n").diagrams
            let read = shapes.first.flatMap { LinkOpener.file($0.destination, from: note) }
            record("media: \(name.debugDescription) is written \(written.debugDescription) and read back as that file",
                   destination == written && shapes.count == 1 && read?.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path
                       && read?.lastPathComponent == file.lastPathComponent && FileManager.default.fileExists(atPath: read?.path ?? ""),
                   "written \(destination) shapes \(shapes.count) read \(read?.path ?? "none")")
        }
        record("media: the alt text escapes brackets", Media.line(alt: "a [b] \\c", destination: "x.png") == "![a \\[b\\] \\\\c](x.png)", "")

        // Where a file goes.
        let outside = folder.appendingPathComponent("outside")
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        func write(_ url: URL, _ bytes: [UInt8]) { try? Data(bytes).write(to: url) }
        func bytes(_ url: URL) -> [UInt8]? { (try? Data(contentsOf: url)).map { [UInt8]($0) } }
        func listing(_ url: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
        let notes = folder.appendingPathComponent("notes")
        try? FileManager.default.createDirectory(at: notes.appendingPathComponent("shots"), withIntermediateDirectories: true)
        let inside = notes.appendingPathComponent("here.png"), below = notes.appendingPathComponent("shots/below.png")
        write(inside, [1]); write(below, [2])
        record("media: a file in the note's folder is linked where it is", (try? AddMedia.place(inside, in: notes)) == inside
               && AddMedia.relative(inside, from: notes) == "here.png" && listing(notes) == ["here.png", "shots"], "\(listing(notes))")
        record("media: a file below the note's folder is linked where it is, from the folder",
               (try? AddMedia.place(below, in: notes)) == below && AddMedia.relative(below, from: notes) == "shots/below.png", "")
        record("media: a file elsewhere has no path from the note's folder, never `..`", AddMedia.relative(outside, from: notes) == nil
               && AddMedia.relative(folder.appendingPathComponent("notes/../x.png"), from: notes) == nil, "")
        let original = outside.appendingPathComponent("pic.png")
        write(original, [7, 7])
        let copied = try? AddMedia.place(original, in: notes)
        record("media: a file from elsewhere is copied next to the note under its name, the original left where it was",
               copied?.lastPathComponent == "pic.png" && copied.flatMap(bytes) == [7, 7] && bytes(original) == [7, 7]
                   && listing(outside) == ["pic.png"], "\(String(describing: copied)) \(listing(notes))")
        let again = try? AddMedia.place(original, in: notes)
        record("media: the same name with the same bytes is used as it is, nothing copied", again == copied
               && listing(notes) == ["here.png", "pic.png", "shots"], "\(listing(notes))")
        let other = folder.appendingPathComponent("outside/b")
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let sameName = other.appendingPathComponent("pic.png")
        write(sameName, [8])
        let second = try? AddMedia.place(sameName, in: notes)
        record("media: the same name with other bytes is copied as name-2, the first left as it was",
               second?.lastPathComponent == "pic-2.png" && second.flatMap(bytes) == [8] && bytes(notes.appendingPathComponent("pic.png")) == [7, 7], "\(listing(notes))")
        record("media: dropped again, name-2 with the same bytes is used, no name-3", (try? AddMedia.place(sameName, in: notes)) == second
               && !listing(notes).contains("pic-3.png"), "\(listing(notes))")
        write(sameName, [9])
        record("media: other bytes again make name-3", (try? AddMedia.place(sameName, in: notes))?.lastPathComponent == "pic-3.png", "\(listing(notes))")
        let pasteNote = notes.appendingPathComponent("plan.md")
        write(notes.appendingPathComponent("plan-1.png"), [0])
        let firstPaste = try? AddMedia.savePicture(Data([5]), note: pasteNote)
        let secondPaste = try? AddMedia.savePicture(Data([6]), note: pasteNote)
        record("media: a pasted picture is <note>-<n>.png, n the first free, nothing replaced",
               firstPaste?.lastPathComponent == "plan-2.png" && secondPaste?.lastPathComponent == "plan-3.png"
                   && bytes(notes.appendingPathComponent("plan-1.png")) == [0] && firstPaste.flatMap(bytes) == [5], "\(listing(notes))")
        record("media: no half-written file is left", !listing(notes).contains { $0.hasSuffix(".part") }, "\(listing(notes))")
        // A folder that cannot be written to: nothing is made, the reason is given.
        let locked = folder.appendingPathComponent("locked")
        try? FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0o555)
        var reason = ""
        do { _ = try AddMedia.prepare(.files([original]), note: locked.appendingPathComponent("n.md")) } catch { reason = error.localizedDescription }
        do { _ = try AddMedia.prepare(.picture(Data([1])), note: locked.appendingPathComponent("n.md")) } catch { reason += " / " + error.localizedDescription }
        chmod(locked.path, 0o755)
        record("media: a copy that fails makes nothing and says so", reason.contains("pic.png") && reason.contains("the picture")
               && listing(locked).isEmpty && bytes(original) == [7, 7], "\(reason) \(listing(locked))")
        let prepared = (try? AddMedia.prepare(.files([inside, below, original]), note: notes.appendingPathComponent("plan.md")))
            .flatMap { try? AddMedia.paths($0, note: notes.appendingPathComponent("plan.md")) }
        record("media: several files keep their order, each with its path from the note's folder and its name as alt",
               prepared.map { $0.map(\.path) } == ["here.png", "shots/below.png", "pic.png"] && prepared.map { $0.map(\.alt) } == ["here", "below", "pic"], "\(String(describing: prepared))")
        var movedReason = ""
        do { _ = try AddMedia.paths([(alt: "pic", file: notes.appendingPathComponent("pic.png"))], note: outside.appendingPathComponent("plan.md")) }
        catch { movedReason = error.localizedDescription }
        record("media: a note moved to another folder meanwhile gets no path that is not in its folder", movedReason.contains("pic.png"), movedReason)
        record("media: the kinds are those Plain shows", MediaKind.of(URL(fileURLWithPath: "/a/b.PNG")) == .picture
               && MediaKind.of(URL(fileURLWithPath: "/a/b.mp4")) == .movie && MediaKind.of(URL(fileURLWithPath: "/a/b.excalidraw")) == .drawing
               && MediaKind.of(URL(fileURLWithPath: "/a/b.md")) == nil && MediaKind.of(URL(fileURLWithPath: "/a/b.txt")) == nil
               && MediaKind.of(URL(fileURLWithPath: "/a/b")) == nil, "")

        // At the end of a note of 1 MB: how long the line takes to place, read by the styler.
        if let sample = try? String(contentsOfFile: "samples/elements.md", encoding: .utf8) {
            var large = sample
            while (large as NSString).length < 1_000_000 { large += "\n\n" + sample }
            large += "\n\nLast paragraph."
            let start = Date()
            let change = Media.change([a], replacing: NSRange(location: (large as NSString).length, length: 0), typed: nil, in: large as NSString)
            print("SPEED media line at the end of \((large as NSString).length / 1000) KB: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            record("media: at the end of a large note the line goes in", change != nil, "")
        }

        MainActor.assumeIsolated { mediaInView(folder) }
    }

    @MainActor private static func mediaInView(_ folder: URL) {
        // The `/` rows and their words.
        func found(_ query: String) -> [String] {
            Commands.blocks.filter { Commands.matches(query, title: $0.title, aliases: $0.aliases) }.map(\.title)
        }
        for (query, expected) in [("pic", ["Picture"]), ("image", ["Picture"]), ("img", ["Picture"]), ("photo", ["Picture"]),
                                  ("screenshot", ["Picture"]), ("mov", ["Movie"]), ("video", ["Movie"]), ("clip", ["Movie"]),
                                  ("draw", ["Drawing"]), ("excalidraw", ["Drawing"]), ("diagram", ["Drawing"])] {
            record("media: /\(query) finds \(expected)", found(query) == expected, "\(found(query))")
        }
        let titles = Commands.blocks.map(\.title)
        record("media: Picture, Movie, Drawing come after Table", titles.firstIndex(of: "Picture") == (titles.firstIndex(of: "Table") ?? -9) + 1
               && Array(titles.drop { $0 != "Picture" }.prefix(3)) == ["Picture", "Movie", "Drawing"], "\(titles)")

        // The palette item, on only when a host places the files.
        let item = Commands.paletteItems.first { $0.title == "Insert Picture, Movie or Drawing\u{2026}" }
        let command = Commands.commands(Commands.paletteItems, agent: nil).first { $0.item === item }
        record("media: Format > Insert Picture, Movie or Drawing… is in the palette's Blocks, found by its words",
               command?.section == .blocks && Commands.matches("image", title: command?.title ?? "", aliases: command.map { Commands.aliases(of: $0.item!) } ?? [])
                   && Commands.matches("video", title: command?.title ?? "", aliases: command.map { Commands.aliases(of: $0.item!) } ?? []), "")
        let editor = PlainEditorView(frame: NSRect(x: 0, y: 0, width: 760, height: 400))
        editor.text = "Intro.\n"
        record("media: the item is off without a host", item.map { !editor.textView.validateMenuItem($0) } == true, "")
        var requests: [(MediaRequest, MediaPlace)] = []
        editor.onAddMedia = { requests.append(($0, $1)) }
        record("media: the item is on with one", item.map { editor.textView.validateMenuItem($0) } == true, "")

        // Pastes: which become files, on a pasteboard of the check's own.
        let board = NSPasteboard(name: NSPasteboard.Name("plain-media-check-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        editor.textView.pasteBoard = board
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
        func paste(_ fill: (NSPasteboard) -> Void) -> String {
            board.clearContents()
            fill(board)
            editor.text = "Intro.\n"
            editor.textView.setSelectedRange(NSRange(location: 7, length: 0))
            requests = []
            editor.textView.paste(nil)
            return editor.text
        }
        _ = paste { $0.setData(png, forType: .png) }
        if case .picture(let data)? = requests.first?.0 {
            record("media: a picture with no text pasted becomes a file to save, the text untouched until it is", data == png && editor.text == "Intro.\n", "")
        } else { record("media: a picture with no text pasted becomes a file to save", false, "\(requests.map(\.0))") }
        let mixed = paste { $0.declareTypes([.string, .png], owner: nil); $0.setString("words", forType: .string); $0.setData(png, forType: .png) }
        record("media: text and a picture paste the text, as before", mixed == "Intro.\nwords" && requests.isEmpty, mixed.debugDescription)
        let shot = folder.appendingPathComponent("finder shot.png"), page = folder.appendingPathComponent("page.txt")
        try? Data(png).write(to: shot)
        try? Data("x".utf8).write(to: page)
        _ = paste { $0.writeObjects([shot as NSURL]) }
        if case .files(let files)? = requests.first?.0 {
            record("media: a picture file copied in Finder goes in as a drop of it", files == [shot], "\(files)")
        } else { record("media: a picture file copied in Finder goes in as a drop of it", false, "\(requests.map(\.0))") }
        _ = paste { $0.writeObjects([shot as NSURL, page as NSURL]) }
        record("media: files that are not all pictures, movies or drawings paste as before", requests.isEmpty, "\(requests.map(\.0))")
        let tiff = NSImage(data: png)!.tiffRepresentation!
        _ = paste { $0.setData(tiff, forType: .tiff) }
        if case .picture(let data)? = requests.first?.0 {
            record("media: a TIFF picture with no text is saved as PNG", NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) != nil
                   && data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "")
        } else { record("media: a TIFF picture with no text is saved as PNG", false, "\(requests.map(\.0))") }
        _ = paste { $0.setString("https://example.com/a.png", forType: .URL) }
        record("media: a link to a picture is not fetched as one", requests.isEmpty, "\(requests.map(\.0))")
        let plain = paste { $0.setString("just text", forType: .string) }
        record("media: text pastes as text", plain == "Intro.\njust text" && requests.isEmpty, plain.debugDescription)
        board.clearContents()
        board.setData(png, forType: .png)
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        record("media: Edit > Paste is on with a picture and no text, which a text view would not take", editor.textView.validateMenuItem(pasteItem), "")
        editor.onAddMedia = nil
        _ = paste { $0.setData(png, forType: .png) }
        record("media: without a host a picture paste does what it did", editor.text == "Intro.\n", editor.text.debugDescription)

        // A place follows the edits made before the file comes, and its line is one undo step.
        editor.onAddMedia = { requests.append(($0, $1)) }
        editor.text = "One.\n\nTwo.\n"
        editor.textView.setSelectedRange(NSRange(location: 5, length: 0))
        requests = []
        editor.textView.insertMedia(nil)
        guard let place = requests.first?.1 else { return record("media: Insert asks the host", false, "") }
        editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
        editor.textView.insertText("Zero. ", replacementRange: NSRange(location: 0, length: 0))
        let filled = place.fill([(alt: "a b", path: "a b.png")])
        record("media: typed before the place meanwhile, the line still goes where it was asked",
               filled && editor.text == "Zero. One.\n![a b](a%20b.png)\nTwo.\n", editor.text.debugDescription)
        record("media: a place is filled once", !place.fill([(alt: "x", path: "x.png")]), "")
    }
}
