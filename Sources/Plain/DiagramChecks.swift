import AppKit
import AVKit
import PlainKit

/// Pictures and drawings: what is read, where it goes, and how changes on disk show up. No window is shown; the waits run the main run loop.
extension StyleChecks {
    private static func file(_ elements: String, _ rest: String = "") -> Data {
        Data("{\"type\":\"excalidraw\",\"version\":2,\"elements\":[\(elements)]\(rest)}".utf8)
    }
    private static let box = ##"{"type":"rectangle","id":"a","x":10,"y":20,"width":200,"height":100,"strokeColor":"#1e1e1e","backgroundColor":"#a5d8ff","roughness":0}"##

    static func diagrams() {
        reading()
        shapes()
        places()
        wrapping()
        pictures()
        states()
        onDisk()
        links()
    }

    // MARK: Reading

    private static func reading() {
        func reason(_ data: Data) -> String {
            do { _ = try ExcalidrawDrawing(data); return "drawn" } catch { return (error as? ExcalidrawDrawing.Unreadable)?.reason ?? "?" }
        }
        for (name, data, expected) in [("not JSON", Data("{\"elements\": [".utf8), "is not JSON"),
                                       ("no elements", Data("{}".utf8), "has no list of elements"),
                                       ("none", file(""), "is empty"),
                                       ("only a deleted one", file(#"{"type":"rectangle","isDeleted":true,"width":5,"height":5}"#), "is empty"),
                                       ("too many bytes", Data(count: ExcalidrawDrawing.maxBytes + 1), "is too large to draw"),
                                       ("a box", file(box), "drawn")] {
            let got = reason(data)
            record("diagram: \(name)", got == expected, got)
        }
        // Values a program could not draw: left out or brought back to what can be, never a crash.
        let odd = file([
            #"{"type":"rectangle","id":"1","x":1e300,"y":-1e300,"width":-40,"height":1e9,"strokeWidth":-3,"opacity":900,"roughness":1e9}"#,
            #"{"type":"arrow","id":"2","points":[[0,0],[0,0]]}"#, #"{"type":"arrow","id":"3","points":[["x"],[1]]}"#,
            #"{"type":"line","id":"4","points":[[0,0],[5,5],[9,1]],"roundness":{"type":2},"angle":"x"}"#,
            #"{"type":"text","id":"5","text":"a\r\nb\u0000","fontSize":-8,"fontFamily":99,"lineHeight":1e9}"#,
            #"{"type":"freedraw","id":"6","points":[[0,0]]}"#, #"{"type":"image","id":"7","fileId":"none"}"#,
            #"{"type":"ellipse","id":"8","x":0,"y":0,"width":0,"height":0}"#, #"{"type":"new","id":"9"}"#, "{}",
            ##"{"type":"diamond","id":"10","width":99999,"height":99999,"fillStyle":"cross-hatch","backgroundColor":"#f00"}"##,
            #"{"type":"arrow","id":"11","elbowed":true,"points":[[0,0],[0,0],[50,0],[50,50]],"endArrowhead":"crowfoot_many","startArrowhead":"diamond"}"#,
        ].joined(separator: ","))
        let drawing = try? ExcalidrawDrawing(odd)
        record("diagram: odd values are drawn, without a crash", drawing?.image(dark: true, scale: 0.001) != nil, "\(String(describing: drawing?.bounds))")
        record("diagram: what is not drawn is said", drawing?.issues.filter { $0.contains("not drawn") }.count == 3, "\(drawing?.issues ?? [])")

        // A scribble that crosses itself thousands of times does not hold the window.
        var state: UInt32 = 7
        let scribble = (0..<5000).map { _ -> String in
            state = state &* 1664525 &+ 1013904223
            return "[\(state % 800),\(state / 800 % 800)]"
        }.joined(separator: ",")
        let began = Date()
        _ = (try? ExcalidrawDrawing(file("{\"type\":\"freedraw\",\"id\":\"f\",\"points\":[\(scribble)]}")))?.image(dark: false, scale: 1)
        let took = Date().timeIntervalSince(began)
        record("diagram: a long scribble is drawn in under a second", took < 1, "\(took)")

        // Filled, in both ways, the same scribble closed.
        for style in ["solid", "cross-hatch"] {
            let start = Date()
            _ = (try? ExcalidrawDrawing(file("{\"type\":\"freedraw\",\"id\":\"f\",\"fillStyle\":\"\(style)\",\"backgroundColor\":\"red\",\"points\":[[0,0],\(scribble),[0,0]]}")))?.image(dark: false, scale: 1)
            record("diagram: a long scribble filled \(style) is drawn in under a second", Date().timeIntervalSince(start) < 1, "\(Date().timeIntervalSince(start))")
        }
        // Many filled scribbles, each short enough to be filled whole, or just past it: refused, or drawn quickly.
        func scribbles(_ count: Int, points: Int, style: String) -> Data {
            file((0..<count).map { _ in
                let points = (0..<points).map { _ -> String in
                    state = state &* 1664525 &+ 1013904223
                    return "[\(state % 800),\(state / 800 % 800)]"
                }.joined(separator: ",")
                return "{\"type\":\"freedraw\",\"fillStyle\":\"\(style)\",\"backgroundColor\":\"red\",\"points\":[[0,0],\(points),[0,0]]}"
            }.joined(separator: ","))
        }
        for (count, points) in [(125, 398), (400, 98), (100, 98), (20, 2400)] {
            for style in ["solid", "cross-hatch"] {
                let data = scribbles(count, points: points, style: style), start = Date()
                let drawn = (try? ExcalidrawDrawing(data))?.image(dark: false, scale: 2) != nil
                let took = Date().timeIntervalSince(start)
                record("diagram: \(count) \(style) scribbles of \(points) points", took < 3, "\(drawn ? "drawn" : "refused") \(took)")
                print("SPEED diagram: \(count) \(style) scribbles of \(points) points, \(drawn ? "drawn" : "refused") in \(Int(took * 1000)) ms")
            }
        }
        // Little to read, endless to draw.
        for (name, element) in [("dots", #"{"type":"line","strokeStyle":"dotted","points":[[0,0],[90000,90000]]}"#),
                                ("hatching", #"{"type":"rectangle","width":90000,"height":90000,"fillStyle":"cross-hatch","backgroundColor":"red"}"#),
                                ("lines of text", #"{"type":"text","text":""# + String(repeating: "\\n", count: 200) + #""}"#)] {
            let start = Date()
            let got = reason(file(Array(repeating: element, count: 5000).joined(separator: ",")))
            record("diagram: endless \(name)", got == "is too large to draw" && Date().timeIntervalSince(start) < 5, "\(got) \(Date().timeIntervalSince(start))")
        }
        for (name, element) in [("fills piled up", #"{"type":"rectangle","width":900,"height":900,"backgroundColor":"red"}"#),
                                ("fades piled up", #"{"type":"rectangle","width":900,"height":900,"opacity":50}"#),
                                ("wide lines piled up", #"{"type":"line","strokeWidth":100,"points":[[0,0],[900,0]]}"#),
                                ("large letters piled up", #"{"type":"text","text":"a","fontSize":2000}"#),
                                ("wide dots piled up", #"{"type":"freedraw","strokeWidth":100,"points":[[0,0],[0,0]]}"#),
                                ("thin turned fades piled up", #"{"type":"line","angle":0.785,"opacity":50,"points":[[0,0],[2000,0]]}"#),
                                ("marks on one letter", "{\"type\":\"text\",\"fontSize\":500,\"text\":\"e\(String(repeating: "\u{301}", count: 120))\"}")] {
            let got = reason(file(Array(repeating: element, count: 2000).joined(separator: ",")))
            record("diagram: \(name)", got == "is too large to draw", got)
        }
        let apart = (0..<2000).map { #"{"type":"rectangle","width":90,"height":90,"backgroundColor":"red","x":\#($0 % 50 * 100),"y":\#($0 / 50 * 100)}"# }
        record("diagram: 2,000 filled shapes apart", reason(file(apart.joined(separator: ","))) == "drawn", reason(file(apart.joined(separator: ","))))
        let named = Date()
        record("diagram: a frame with a name of a million letters",
               reason(file("{\"type\":\"frame\",\"width\":90,\"height\":90,\"name\":\"\(String(repeating: "a", count: 1_000_000))\"},{\"type\":\"frame\",\"width\":90,\"height\":90,\"name\":\"e\(String(repeating: "\u{301}", count: 1_000_000))\"}")) == "drawn"
                && Date().timeIntervalSince(named) < 1, "\(Date().timeIntervalSince(named))")
        // A page colour on a drawing made narrower than its round corners.
        let thin = try? ExcalidrawDrawing(file(#"{"type":"rectangle","id":"a","x":0,"y":0,"width":1,"height":9000}"#, ###","appState":{"viewBackgroundColor":"#ffc9c9"}"###))
        record("diagram: a page colour on a very thin drawing", thin?.image(dark: false, scale: 0.02) != nil, "\(String(describing: thin?.bounds))")
        // One picture drawn many times is decoded once; many large ones are refused.
        func picture(_ side: Int) -> String {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
            return "{\"dataURL\":\"data:image/png;base64,\(png.base64EncodedString())\"}"
        }
        func images(_ count: Int, same: Bool, side pixels: Int = 4096) -> String {
            let side = picture(pixels)
            let elements = (0..<count).map { "{\"type\":\"image\",\"id\":\"\($0)\",\"x\":\($0 * 10),\"width\":9,\"height\":9,\"fileId\":\"\(same ? 0 : $0)\"}" }
            let pictures = (0..<(same ? 1 : count)).map { "\"\($0)\":\(side)" }
            return reason(file(elements.joined(separator: ","), ",\"files\":{\(pictures.joined(separator: ","))}"))
        }
        record("diagram: one large picture drawn 20 times", images(20, same: true) == "drawn", images(20, same: true))
        record("diagram: a small one drawn 2,000 times", images(2000, same: true, side: 64) == "drawn", "")
        record("diagram: a large one drawn 2,000 times", images(2000, same: true) == "is too large to draw", "")
        record("diagram: too many large pictures", images(6, same: false) == "is too large to draw", images(6, same: false))

        // A small file that unpacks to 81 million pixels is refused, from its header.
        let unpacked = reason(file(#"{"type":"image","id":"i","width":9,"height":9,"fileId":"f"}"#, ",\"files\":{\"f\":\(picture(9000))}"))
        record("diagram: a picture that unpacks to a huge one", unpacked == "is too large to draw", unpacked)

        func issues(_ elements: String) -> [String] { (try? ExcalidrawDrawing(file(elements)))?.issues ?? ["unreadable"] }
        record("diagram: a sound file has no issue", issues(box).isEmpty, "\(issues(box))")
        let label = issues(box.replacingOccurrences(of: #""roughness":0"#, with: #""label":{"text":"x"}"#))
        record("diagram: a label is said not to be in the format", label.count == 1 && label[0].contains("containerId"), "\(label)")
        func text(_ words: String) -> String { #"{"type":"text","id":"t","containerId":"a","x":20,"y":50,"width":80,"height":25,"text":""# + words + #"","fontSize":20}"# }
        record("diagram: text that fits its box", issues(box + "," + text("Short")).isEmpty, "\(issues(box + "," + text("Short")))")
        let wide = issues(box + "," + text("Words that are far too many for this box"))
        record("diagram: text too wide for its box is said", wide.count == 1 && wide[0].contains("needs"), "\(wide)")
        record("diagram: text in a shape that is not there", issues(text("x")).first?.contains("not there") == true, "\(issues(text("x")))")
    }

    // MARK: Colours and pixels

    private static func pixel(_ image: CGImage?, _ x: Int, _ y: Int) -> [Int] {
        guard let image, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return [] }
        let at = y * image.bytesPerRow + x * 4
        return (0..<3).map { Int(bytes[at + $0]) }
    }

    private static func shapes() {
        let drawing = try? ExcalidrawDrawing(file(box))
        let light = drawing?.image(dark: false, scale: 1), dark = drawing?.image(dark: true, scale: 1)
        // The middle of the box: its fill, as Excalidraw shows it in each theme.
        record("diagram: a fill", pixel(light, light!.width / 2, light!.height / 2) == [0xa5, 0xd8, 0xff], "\(pixel(light, light!.width / 2, light!.height / 2))")
        let night = pixel(dark, dark!.width / 2, dark!.height / 2)
        record("diagram: a fill in dark is dark blue", night.count == 3 && night[0] < 60 && night[2] > night[0] + 40 && night[2] < 140, "\(night)")
        record("diagram: around it, the page", pixel(light, 2, 2) == [255, 255, 255], "\(pixel(light, 2, 2))")
        let again = try? ExcalidrawDrawing(file(box.replacingOccurrences(of: #""roughness":0"#, with: #""roughness":2,"seed":42"#)))
        let one = again?.image(dark: false)?.dataProvider?.data, two = again?.image(dark: false)?.dataProvider?.data
        record("diagram: the same strokes at every drawing", one != nil && one == two, "")
    }

    // MARK: In the text

    private static func editor(_ text: String, width: CGFloat = 860, files: [String: Data]) -> (Document, PlainEditorView) {
        let document = Document()
        try? document.load(Data(text.utf8), name: "check.md")
        let editor = PlainEditorView(content: document.content, frame: NSRect(x: 0, y: 0, width: width, height: 900))
        editor.onDiagram = { files[$0] }
        editor.layoutManager.ensureLayout(for: editor.container)
        return (document, editor)
    }

    private static func top(_ editor: PlainEditorView, of words: String) -> CGFloat {
        editor.layoutManager.ensureLayout(for: editor.container)
        let at = (editor.content.string as NSString).range(of: words).location
        return editor.layoutManager.lineFragmentRect(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: at), effectiveRange: nil).minY
    }

    private static func places() {
        let files = ["a.excalidraw": file(box), "my%20flow.excalidraw": file(box), "broken.excalidraw": Data("{".utf8)]
        func drawn(_ text: String) -> Int { editor(text, files: files).1.content.diagrams.count }
        for (name, text, expected) in [("alone on its line", "x\n\n![T](a.excalidraw)\n\ny\n", 1),
                                       ("two lines, two drawings", "![T](a.excalidraw)\n![U](a.excalidraw)\n", 2),
                                       ("blanks around it, a title", "  ![T](a.excalidraw \"title\")  \n", 1),
                                       ("after front matter and accents", "---\na: b\n---\né👍\n\n![é👍](a.excalidraw)\n", 1),
                                       ("a reference", "![T][r]\n\n[r]: a.excalidraw\n", 1),
                                       ("with words", "see ![T](a.excalidraw)\n", 0), ("a link", "[T](a.excalidraw)\n", 0),
                                       ("in a list", "- ![T](a.excalidraw)\n", 0), ("in a quote", "> ![T](a.excalidraw)\n", 0),
                                       ("in code", "```\n![T](a.excalidraw)\n```\n", 0)] {
            record("diagram: \(name)", drawn(text) == expected, "\(drawn(text))")
        }
        let text = "before\n\n![Title](a.excalidraw)\n\nafter\n"
        let (document, view) = editor(text, files: files)
        let plain = editor(text, files: [:]).1
        plain.onDiagram = nil
        let room = top(view, of: "after") - top(plain, of: "after")
        let place = view.textView.diagrams.rects(in: view.textView.bounds.union(NSRect(x: 0, y: 0, width: 860, height: 900)))
        record("diagram: the text under it makes room", room > 80, "\(room)")
        let captionBottom = top(view, of: "Title") + 20, after = top(view, of: "after")
        let origin = view.textView.textContainerOrigin.y
        record("diagram: between its line and the text after", place.count == 1 && place[0].rect.minY - origin + 7.5 >= captionBottom - 0.5 // its margin of 10, at three quarters, is over the line
               && place[0].rect.maxY - origin <= after, "\(place.map(\.rect)) \(captionBottom) \(after)")
        record("diagram: the text is as typed", document.content.snapshot() == text && document.bytesForSave() == Data(text.utf8), "")
        // Nothing of the image shows but its drawing, until the caret is on its line: then its source, not as a link.
        func shown(_ view: PlainEditorView) -> Dump.Line { Dump.lines(of: view)[2] }
        record("diagram: nothing shows but the drawing", shown(view).visible.isEmpty, shown(view).visible)
        view.textView.arm(caret: 12)
        record("diagram: with the caret, its whole source", shown(view).visible == "![Title](a.excalidraw)" && shown(view).runs.allSatisfy { $0.style == "dim" },
               "\(shown(view).visible) \(runs(shown(view)))")
        view.textView.arm(caret: 0)
        record("diagram: the caret gone, nothing again", shown(view).visible.isEmpty && top(view, of: "after") == after, shown(view).visible)
        for (name, source) in [("no title", "![](a.excalidraw)"), ("a long title", "![\(String(repeating: "long ", count: 60))](a.excalidraw)"),
                               ("a title with bold", "![a **b** c](a.excalidraw)"), ("blanks around it", "  ![T](a.excalidraw)  ")] {
            let other = editor("before\n\n\(source)\n\nafter\n", files: files).1
            record("diagram: \(name), nothing shows", shown(other).visible.trimmingCharacters(in: .whitespaces).isEmpty && top(other, of: "after") == after,
                   "\(shown(other).visible) \(top(other, of: "after")) \(after)")
        }
        let missing = editor("before\n\n![Title](none.excalidraw)\n\nafter\n", files: files).1
        record("diagram: with no drawing, nothing shows but the block that says why", shown(missing).visible.isEmpty, shown(missing).visible)
        let pressed = editor(text, files: files).1
        pressed.textView.arm(caret: 0)
        for _ in 0..<text.utf16.count { pressed.textView.moveRight(nil) }
        record("diagram: → goes through it to the end", pressed.textView.selectedRange().location == text.utf16.count, "\(pressed.textView.selectedRange())")
        for step in 1...text.utf16.count {
            pressed.textView.moveLeft(nil)
            if pressed.textView.selectedRange().location != text.utf16.count - step {
                record("diagram: ← one character a press", false, "\(pressed.textView.selectedRange()) after \(step)")
                break
            }
        }
        // The caret on its line, in its title and in its address: nothing under it moves.
        for caret in [8, 10, 20] {
            view.textView.arm(caret: caret)
            record("diagram: the caret at \(caret) moves nothing", top(view, of: "after") == after, "\(top(view, of: "after"))")
        }
        record("diagram: the caret is as tall as its line", view.caretRect().height <= Theme.lineHeight, "\(view.caretRect())")
        // Typed before it: the drawing goes with its line, before the text is styled again too.
        view.textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n\n")
        let unstyled = view.content.diagrams.first?.range.location
        record("diagram: moves with an edit before it", unstyled == 13, "\(String(describing: unstyled))")
        view.content.restyleNow()
        record("diagram: and is still drawn", abs(top(view, of: "after") - after - 2 * Theme.lineHeight) < 1, "\(top(view, of: "after")) \(after)")
        let range = (view.content.string as NSString).range(of: "![Title](a.excalidraw)")
        view.textView.textStorage?.replaceCharacters(in: range, with: "gone")
        view.content.restyleNow()
        record("diagram: deleted, its room goes", view.content.diagrams.isEmpty && top(view, of: "after") - top(view, of: "gone") == 2 * Theme.lineHeight,
               "\(top(view, of: "after") - top(view, of: "gone"))")
        // A wide one fits the text column, with or without the notes margin.
        let wide = file(box.replacingOccurrences(of: #""width":200"#, with: #""width":4000"#))
        let fontSize = Theme.fontSize
        let defaults = UserDefaults(suiteName: "PlainDiagramMarginCheck.\(UUID().uuidString)")!
        defer {
            Theme.use(size: fontSize)
            MainActor.assumeIsolated { Notes.restoreMargin(from: nil) }
            defaults.removeObject(forKey: "PlainShowNotesInMargin")
        }
        for margin in [false, true] {
            defaults.set(margin, forKey: "PlainShowNotesInMargin")
            MainActor.assumeIsolated { Notes.restoreMargin(from: defaults) }
            for size in Theme.sizes {
                Theme.use(size: size)
                for width in [CGFloat(320), 860, 1600] {
                    let view = editor(text, width: width, files: ["a.excalidraw": wide]).1
                    let rect = view.textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: width, height: 2000)).first?.rect ?? .zero
                    let left = view.textView.textContainerOrigin.x + ConflictBoxes.columnLeft(view.container)
                    let column = ConflictBoxes.columnWidth(view.container)
                    record("diagram: a wide one in \(Int(width)), \(Int(size)) pt, notes margin \(margin)",
                           abs(rect.minX - left) < 1 && abs(rect.width - column) < 1, "\(rect), column \(left) + \(column)")
                }
            }
        }
        // Missing or broken: a slim block says so.
        for name in ["none.excalidraw", "broken.excalidraw"] {
            let text = "![T](\(name))\n\nafter\n"
            let room = top(editor(text, files: files).1, of: "after") - 2 * Theme.lineHeight
            record("diagram: \(name) takes a slim block", room > 2 * Theme.lineHeight && room < 5 * Theme.lineHeight, "\(room)")
        }
    }

    /// Too long for its row: with the caret on its line the source wraps in the text column like
    /// any text, every character shown, the drawing right under its last row, and all goes back
    /// when the caret leaves (12 Dec 2026). Invented words, as long as the line that asked for it:
    /// 252 characters of alt text, 290 in all.
    private static func wrapping() {
        let alt = "Storyboard of the onboarding tour, frame by frame: the welcome card, the first note typed by hand, a drawing dropped beside it, the caret walking through its source, and the last frame where everything settles back into place before the reader moves on"
        let path = "assets/onboarding-tour.excalidraw"
        let unbroken = "assets/" + String(repeating: "onboarding-tour-frame-", count: 9) + "last.excalidraw"
        let files = [path: file(box), unbroken: file(box), "a.excalidraw": file(box)]
        let sources = [("a long alt", "![\(alt)](\(path))"), ("a path with no spaces", "![Tour](\(unbroken))"),
                       ("a short one", "![Title](a.excalidraw)")]
        record("diagram: the long line is as long as asked", alt.utf16.count == 252 && sources[0].1.utf16.count == 290, "\(sources[0].1.utf16.count)")
        let defaults = UserDefaults(suiteName: "PlainDiagramWrapCheck.\(UUID().uuidString)")!
        defer {
            MainActor.assumeIsolated { Notes.restoreMargin(from: nil) }
            defaults.removeObject(forKey: "PlainShowNotesInMargin")
        }
        let start = 8 // after "before\n\n"
        for margin in [false, true] {
            defaults.set(margin, forKey: "PlainShowNotesInMargin")
            MainActor.assumeIsolated { Notes.restoreMargin(from: defaults) }
            for width in [CGFloat(390), 860] {
                for (name, source) in sources {
                    for end in ["\n\nafter\n", ""] {
                        let text = "before\n\n" + source + end
                        let view = editor(text, width: width, files: files).1
                        let label = "diagram: \(name), \(Int(width)) wide, notes margin \(margin)\(end.isEmpty ? ", the last line" : "")"
                        let layout = view.layoutManager, container = view.container
                        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: source.utf16.count), actualCharacterRange: nil)
                        func rows() -> Int {
                            layout.ensureLayout(for: container)
                            var count = 0
                            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in count += 1 }
                            return count
                        }
                        func media() -> NSRect {
                            view.textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: width, height: 4000)).first?.rect ?? .zero
                        }
                        func after() -> CGFloat { end.isEmpty ? 0 : top(view, of: "after") }
                        let rest = (rows: rows(), media: media(), after: after())
                        let columnRight = ConflictBoxes.columnLeft(container) + ConflictBoxes.columnWidth(container)
                        for caret in [start, start + 5, start + source.utf16.count - 3, start + source.utf16.count] {
                            view.textView.arm(caret: caret)
                            let shown = Dump.lines(of: view)[2]
                            let count = rows(), moved = CGFloat(count - 1) * Theme.lineHeight
                            // Every character in the column, the closing `)` too, on the last row.
                            let whole = layout.boundingRect(forGlyphRange: glyphs, in: container)
                            let close = layout.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: container)
                            let lastRow = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                            let short = name == "a short one"
                            record("\(label), the caret at \(caret - start): its source shows whole, in the column",
                                   shown.visible == source && shown.runs.allSatisfy { $0.style == "dim" } && whole.maxX <= columnRight + 0.5
                                   && close.width > 0 && close.maxX <= columnRight + 0.5 && abs(close.midY - lastRow.midY) < 1
                                   && (short ? count == 1 : count > 1),
                                   "\(count) rows, \(whole.maxX) \(close) in \(columnRight): \(shown.visible)")
                            // The drawing right under the last row, its room counted once.
                            let now = media()
                            record("\(label), the caret at \(caret - start): the drawing under its last row",
                                   rest.rows == 1 && abs(now.minY - rest.media.minY - moved) < 0.5 && now.minX == rest.media.minX
                                   && now.size == rest.media.size && (end.isEmpty || abs(after() - rest.after - moved) < 0.5),
                                   "\(rest.rows) then \(count) rows, \(rest.media) to \(now), after \(rest.after) to \(after())")
                        }
                        view.textView.arm(caret: 0)
                        record("\(label): the caret gone, all as it was",
                               rows() == 1 && media() == rest.media && after() == rest.after && Dump.lines(of: view)[2].visible.isEmpty,
                               "\(rows()) rows, \(media()) \(after())")
                        // Moved onto its line as the keys do, not armed: no wait, its rows change once.
                        view.textView.setSelectedRange(NSRange(location: start + 5, length: 0))
                        record("\(label): reached by a move, it shows whole at once",
                               !view.textView.isCalmPending && Dump.lines(of: view)[2].visible == source, Dump.lines(of: view)[2].visible)
                    }
                }
            }
        }
    }

    // MARK: Pictures

    private static func png(width: Int = 80, height: Int) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                      samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.bitmapData?.initialize(repeating: 120, count: bitmap.bytesPerPlane)
        return bitmap.representation(using: .png, properties: [:])!
    }

    private static func pictures() {
        let bounds = NSRect(x: 0, y: 0, width: 860, height: 900)
        let files = ["shot.png": png(height: 60), "shot@2x.png": png(height: 60), "flow.excalidraw": file(box), "broken.png": Data([0])]
        func view(_ image: String) -> PlainEditorView { editor("before\n\n\(image)\n\nafter\n", files: files).1 }
        let picture = view("![Alt](shot.png)")
        let shown = Dump.lines(of: picture)[2]
        let place = picture.textView.diagrams.rects(in: bounds).first
        record("picture: alone, drawn at its size and its line hidden",
               place?.rect.size == CGSize(width: 80, height: 60) && shown.visible.isEmpty && place?.label == nil, "\(String(describing: place)) \(shown.visible)")
        let wide = editor("![Wide](wide.png)\n\nafter\n", files: ["wide.png": png(width: 2000, height: 600)]).1
        let wideRect = wide.textView.diagrams.rects(in: bounds).first?.rect ?? .zero
        let left = wide.textView.textContainerOrigin.x + ConflictBoxes.columnLeft(wide.container)
        let column = ConflictBoxes.columnWidth(wide.container)
        record("picture: a wide one fits the text column",
               abs(wideRect.minX - left) < 1 && abs(wideRect.width - column) < 1, "\(wideRect), column \(left) + \(column)")
        let after = top(picture, of: "after")
        picture.textView.arm(caret: 12)
        let source = Dump.lines(of: picture)[2]
        record("picture: the caret shows dimmed source and moves nothing",
               source.visible == "![Alt](shot.png)" && source.runs.allSatisfy { $0.style == "dim" } && top(picture, of: "after") == after, runs(source))
        let retina = view("![Alt](shot@2x.png)").textView.diagrams.rects(in: bounds).first
        record("picture: @2x uses half as many points as pixels", retina?.rect.size == CGSize(width: 40, height: 30), "\(String(describing: retina))")
        for (name, image) in [("with words", "See ![Alt](shot.png)"), ("in a list", "- ![Alt](shot.png)"),
                              ("in a quote", "> ![Alt](shot.png)"), ("in code", "```\n![Alt](shot.png)\n```"),
                              ("on the web", "![Alt](https://example.com/shot.png)")] {
            let other = view(image)
            record("picture: \(name) stays in the text", other.content.diagrams.isEmpty && other.textView.diagrams.rects(in: bounds).isEmpty, image)
        }
        for name in ["shot.png", "flow.excalidraw"] {
            let plain = view("![Alt](\(name))"), captioned = view("![Alt](\(name) \"Login screen\")")
            let label = captioned.textView.diagrams.rects(in: bounds).first?.label
            record("picture: the title of \(name) adds one caption line",
                   label == "Login screen" && top(captioned, of: "after") - top(plain, of: "after") == Theme.lineHeight
                   && Dump.lines(of: captioned)[2].visible.isEmpty, label ?? "nil")
        }
        for (name, reason) in [("missing.png", "Not found next to this note. Click to fix the path; it appears as soon as the file does."),
                               ("broken.png", "Can't be read as a picture.")] {
            let other = view("![Alt](\(name) \"Login screen\")")
            let place = other.textView.diagrams.rects(in: bounds).first
            let line = Dump.lines(of: other)[2]
            record("picture: \(name) shows the reason, and its caption under it", place?.reason == reason && line.visible.isEmpty
                   && place?.label == reason && place?.shape.caption == "Login screen" && (place?.caption.minY ?? 0) >= (place?.rect.maxY ?? 1),
                   "\(place?.reason ?? "nil") \(runs(line))")
        }
    }

    // MARK: One kind of embed

    /// A click as the mouse makes it, in a window that is never shown. Only for what answers the
    /// press itself (the pill, a button, a caption, a block): the text's own tracking is not run.
    private static func click(_ view: PlainEditorView, at point: NSPoint) {
        let window = view.window ?? {
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            return window
        }()
        view.layoutManager.ensureLayout(for: view.container)
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: view.textView.convert(point, to: nil), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        view.textView.mouseDown(with: down)
    }

    /// The states every embed has, whatever its file: the Open pill under the pointer, Open from
    /// the keys, the block that says why there is no preview, a caption of several rows (12 Dec 2026).
    private static func states() {
        let bounds = NSRect(x: 0, y: 0, width: 2000, height: 4000)
        let appName = LinkOpener.appName
        defer { LinkOpener.appName = appName }
        let wide = file(box.replacingOccurrences(of: #""width":200"#, with: #""width":4000"#))
        let files = ["shot.png": png(height: 60), "wide.png": png(width: 2000, height: 600), "flow.excalidraw": file(box), "wide.excalidraw": wide]
        func made(_ source: String, width: CGFloat = 860, title: String? = "Open in Viewer") -> (PlainEditorView, opened: () -> [String]) {
            let view = editor("before\n\n\(source)\n\nafter\n", width: width, files: files).1
            var opened: [String] = []
            view.onLinkClick = { opened.append($0) }
            if let title { view.onEmbedOpenTitle = { _ in title } }
            view.layoutManager.ensureLayout(for: view.container)
            return (view, { opened })
        }
        func place(_ view: PlainEditorView) -> Diagrams.Place? { view.textView.diagrams.rects(in: bounds).first }
        func middle(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }

        // The pill: in the row above the picture, at its right edge, shown by the pointer, and nothing moves.
        for name in ["shot.png", "wide.png", "flow.excalidraw", "wide.excalidraw"] {
            for width in [CGFloat(480), 900] {
                let (view, opened) = made("![Alt](\(name))", width: width)
                let diagrams = view.textView.diagrams
                guard let rest = place(view), let pill = rest.pill else {
                    record("embed: \(name), \(Int(width)) wide, has a pill", false, "\(String(describing: place(view)))")
                    continue
                }
                let label = "embed: \(name), \(Int(width)) wide"
                let after = top(view, of: "after")
                let left = view.textView.textContainerOrigin.x + ConflictBoxes.columnLeft(view.container)
                let row = view.layoutManager.lineFragmentUsedRect(forGlyphAt: view.layoutManager.glyphIndexForCharacter(at: 8), effectiveRange: nil)
                    .offsetBy(dx: 0, dy: view.textView.textContainerOrigin.y)
                record("\(label): the pill is above the picture, at its right edge, in the column",
                       pill.maxY <= row.maxY && pill.maxY > row.minY && pill.minX >= left - 0.5
                       && (abs(pill.maxX - rest.rect.maxX) < 0.5 || abs(pill.minX - left) < 0.5) && rest.open == "Open in Viewer",
                       "\(pill) over \(rest.rect), row \(row), column from \(left)")
                record("\(label): no pill until the pointer is on the picture",
                       diagrams.hovered == nil && diagrams.hit(at: middle(pill)) != .open(rest.shape), "\(String(describing: diagrams.hit(at: middle(pill))))")
                let onPicture = diagrams.hover(at: middle(rest.rect))
                record("\(label): the pointer on the picture shows it, and nothing moves",
                       onPicture && diagrams.hovered == rest.shape.range.location && place(view)?.rect == rest.rect && place(view)?.pill == pill
                       && top(view, of: "after") == after && Dump.lines(of: view)[2].visible.isEmpty && view.textView.revealedLine == nil,
                       "\(String(describing: place(view))) \(top(view, of: "after")) \(after)")
                record("\(label): it stays while the pointer goes up onto it, and a click there opens the file",
                       diagrams.hover(at: NSPoint(x: pill.midX, y: pill.maxY + 1)) && diagrams.hover(at: middle(pill))
                       && diagrams.hit(at: middle(pill)) == .open(rest.shape), "\(String(describing: diagrams.hit(at: middle(pill))))")
                click(view, at: middle(pill))
                record("\(label): a click on the pill opens the file and moves no caret",
                       opened() == [name] && view.textView.selectedRange().location == 0 && view.textView.revealedLine == nil && diagrams.hovered == nil,
                       "\(opened()) caret \(view.textView.selectedRange())")
                _ = diagrams.hover(at: middle(rest.rect))
                let away = diagrams.hover(at: NSPoint(x: rest.rect.midX, y: top(view, of: "after") + view.textView.textContainerOrigin.y + 5))
                record("\(label): the pointer gone, the pill goes", !away && diagrams.hovered == nil, "\(String(describing: diagrams.hovered))")
            }
        }
        // Its source shown on the row: the pill keeps off it. A short source leaves it room, a long one does not.
        let (short, _) = made("![Alt](wide.png)")
        short.textView.arm(caret: 10)
        record("embed: a short source shown, the pill is still there", place(short)?.pill != nil, "\(String(describing: place(short)))")
        // One row that reaches under the pill, and one of several rows: the pill is taller than a row.
        for (name, count) in [("one long row", 6), ("several rows", 14)] {
            let source = "![\(String(repeating: "long words ", count: count))](wide.png)"
            let (long, _) = made(source)
            record("embed: a source of \(name), hidden, the pill is there", place(long)?.pill != nil, "\(String(describing: place(long)?.pill))")
            long.textView.arm(caret: 10)
            var rows = 0
            long.layoutManager.enumerateLineFragments(forGlyphRange: long.layoutManager.glyphRange(forCharacterRange: NSRange(location: 8, length: source.utf16.count), actualCharacterRange: nil)) { _, _, _, _, _ in rows += 1 }
            record("embed: a source of \(name), shown, no pill over its words", place(long)?.pill == nil && place(long) != nil && (rows == 1) == (count == 6),
                   "\(rows) rows, \(String(describing: place(long)?.pill))")
        }
        let (plain, _) = made("![Alt](shot.png)", title: nil)
        record("embed: a host that names no app, the pill says Open", place(plain)?.open == "Open" && place(plain)?.pill != nil, "\(String(describing: place(plain)?.open))")
        let silent = editor("![Alt](shot.png)\n", files: files).1
        record("embed: a host that opens nothing, no pill", place(silent)?.pill == nil && place(silent) != nil, "")

        // Open from the keys, anywhere on the line, an empty alt too.
        for (name, source) in [("an empty alt", "![](shot.png)"), ("an empty alt, a drawing", "![](flow.excalidraw \"Flow\")"),
                               ("blanks before it", "  ![Alt](shot.png)"), ("a reference", "![Alt][r]\n\n[r]: shot.png")] {
            let (view, opened) = made(source)
            let line = source.components(separatedBy: "\n")[0].utf16.count
            let wanted = source.contains("flow") ? "flow.excalidraw" : "shot.png"
            for caret in [8, 8 + 1, 8 + line / 2, 8 + line] {
                view.textView.arm(caret: caret)
                view.textView.perform(NSSelectorFromString("openLinkAtCaret:"), with: nil)
            }
            record("embed: ⌘Return on the line of \(name) opens its file, wherever the caret is", opened() == Array(repeating: wanted, count: 4), "\(opened())")
        }

        // No preview: a block as wide as the column says why, whatever the kind of file.
        let bytes: [(String, EmbedFile, String, Bool)] = [
            ("missing", .missing, "Not found next to this note. Click to fix the path; it appears as soon as the file does.", false),
            ("no access", .denied, "Can't be read: Plain has no access to this file.", true),
            ("not a file", .unreadable, "Can't be read.", true),
            ("38 MB", .tooLarge(bytes: 38_000_000), "38 MB. Plain previews KIND up to 20 MB.", true),
            ("one byte too many", .tooLarge(bytes: 20_000_001), "20.1 MB. Plain previews KIND up to 20 MB.", true),
            ("more than a host that gives bytes reads", .data(Data(count: 20_000_001)), "More than 20 MB. Plain previews KIND up to 20 MB.", true),
        ]
        for (name, kind) in [("hero.png", "pictures"), ("story.excalidraw", "drawings")] {
            for (state, found, reason, button) in bytes {
                for width in [CGFloat(320), 480, 900] {
                    let (view, opened) = made("![Alt](\(name) \"Caption\")", width: width)
                    view.onEmbed = { _ in found }
                    view.layoutManager.ensureLayout(for: view.container)
                    let label = "embed: \(name), \(state), \(Int(width)) wide"
                    guard let block = place(view) else {
                        record(label, false, "no block")
                        continue
                    }
                    let left = view.textView.textContainerOrigin.x + ConflictBoxes.columnLeft(view.container)
                    let column = ConflictBoxes.columnWidth(view.container)
                    let after = top(view, of: "after") + view.textView.textContainerOrigin.y
                    record("\(label): the reason, in a block as wide as the column, its source hidden, the caption and the text under it",
                           block.reason == reason.replacingOccurrences(of: "KIND", with: kind) && abs(block.rect.minX - left) < 0.5 && abs(block.rect.width - column) < 0.5
                           && block.rect.height >= 3 * Theme.lineHeight - 2 && block.rect.height < 9 * Theme.lineHeight && Dump.lines(of: view)[2].visible.isEmpty
                           && block.pill == nil && block.caption.minY >= block.rect.maxY && block.caption.maxY <= after,
                           "\(block.reason ?? "nil") \(block.rect) caption \(block.caption) after \(after)")
                    record("\(label): \(button ? "an Open button inside it" : "no button")",
                           button ? block.button.map { block.rect.contains($0) && block.open == "Open in Viewer" } == true : block.button == nil,
                           "\(String(describing: block.button)) in \(block.rect)")
                    if let at = block.button {
                        record("\(label): the pointer on the button is an arrow, and shows no pill", view.textView.diagrams.hover(at: middle(at)) && view.textView.diagrams.hovered == nil, "")
                        click(view, at: middle(at))
                        record("\(label): a click on the button opens the file", opened() == [name] && view.textView.revealedLine == nil, "\(opened())")
                    }
                    // A click on the block: the caret at the end of the path, to fix it, and its source shown.
                    click(view, at: NSPoint(x: block.rect.minX + 30, y: block.rect.minY + 6))
                    let path = ("before\n\n![Alt](\(name)" as NSString).length
                    record("\(label): a click on the block puts the caret at the end of the path",
                           view.textView.selectedRange() == NSRange(location: path, length: 0) && Dump.lines(of: view)[2].visible == "![Alt](\(name) \"Caption\")"
                           && opened().count == (button ? 1 : 0), "\(view.textView.selectedRange()) for \(path): \(Dump.lines(of: view)[2].visible)")
                }
            }
        }
        for (name, data, reason) in [("hero.png", Data([0]), "Can't be read as a picture."), ("story.excalidraw", Data("{".utf8), "Can't be read: it is not JSON."),
                                     ("story.excalidraw", file(""), "Can't be read: it is empty."),
                                     ("story.excalidraw", file(Array(repeating: #"{"type":"rectangle","width":900,"height":900,"backgroundColor":"red"}"#, count: 2000).joined(separator: ",")),
                                      "Too much to draw for a preview.")] {
            let (view, _) = made("![Alt](\(name))")
            view.onEmbed = { _ in .data(data) }
            view.layoutManager.ensureLayout(for: view.container)
            record("embed: \(name) that says \(reason.debugDescription)", place(view)?.reason == reason && place(view)?.button != nil, place(view)?.reason ?? "nil")
        }
        let context = CGContext(data: nil, width: 8200, height: 8200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let huge = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        let (pixels, _) = made("![Alt](hero.png)")
        pixels.onEmbed = { _ in .data(huge) }
        pixels.layoutManager.ensureLayout(for: pixels.container)
        record("embed: a picture of too many pixels says how many, and the limit",
               place(pixels)?.reason == "8200 × 8200 pixels. Plain previews pictures up to 64 million pixels.", place(pixels)?.reason ?? "nil")
        let (far, _) = made("![Alt](/nowhere/hero.png)")
        record("embed: a missing file at a whole path is not said to be next to the note",
               place(far)?.reason == "Not found. Click to fix the path; it appears as soon as the file does.", place(far)?.reason ?? "nil")

        // What the Mac says of real files: each reason is the real one.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-embed-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func says(_ file: EmbedFile) -> String {
            switch file {
            case .data(let data): return "data \(data.count)"
            case .missing: return "missing"
            case .denied: return "denied"
            case .unreadable: return "unreadable"
            case .tooLarge(let bytes): return "too large \(bytes)"
            case .movie(let url): return "movie \(url.lastPathComponent)"
            }
        }
        let good = folder.appendingPathComponent("good.png"), locked = folder.appendingPathComponent("locked.png"), large = folder.appendingPathComponent("large.png")
        try? png(height: 10).write(to: good)
        try? png(height: 10).write(to: locked)
        chmod(locked.path, 0)
        FileManager.default.createFile(atPath: large.path, contents: nil)
        truncate(large.path, 38_000_000)
        mkfifo(folder.appendingPathComponent("pipe.png").path, 0o600)
        let began = Date()
        for (name, expected) in [("good.png", "data \(png(height: 10).count)"), ("none.png", "missing"), ("none/none.png", "missing"), ("good.png/none.png", "missing"),
                                 ("locked.png", getuid() == 0 ? "data \(png(height: 10).count)" : "denied"), ("large.png", "too large 38000000"),
                                 ("pipe.png", "unreadable"), ("", "unreadable")] {
            let got = says(DiagramFiles.file(at: folder.appendingPathComponent(name).path))
            record("embed: on disk, \(name.isEmpty ? "a folder" : name) is \(expected)", got == expected, got)
        }
        record("embed: a file too large is said so from its size, without reading it", Date().timeIntervalSince(began) < 1, "\(Date().timeIntervalSince(began))")
        let page = folder.appendingPathComponent("page.md")
        LinkOpener.appName = { $0.pathExtension == "png" ? "Viewer" : nil }
        record("embed: Open is named after the app that opens the file", LinkOpener.openTitle("good.png", from: page) == "Open in Viewer"
               && LinkOpener.openTitle("large.png", from: page) == "Open in Viewer" && LinkOpener.openTitle("none.png", from: page) == nil,
               "\(String(describing: LinkOpener.openTitle("good.png", from: page))) \(String(describing: LinkOpener.openTitle("none.png", from: page)))")
        LinkOpener.appName = { _ in nil }
        record("embed: with no app known, it is Open", LinkOpener.openTitle("good.png", from: page) == "Open", "")
        let program = folder.appendingPathComponent("run.png")
        try? Data("#!/bin/sh\n".utf8).write(to: program)
        chmod(program.path, 0o755)
        record("embed: a file that can run is shown in Finder, and said so", LinkOpener.openTitle("run.png", from: page) == "Show in Finder",
               "\(String(describing: LinkOpener.openTitle("run.png", from: page)))")

        // A caption of several rows: all of it shows, the text under it makes room, and a click on it
        // puts the caret in the title.
        let words = "Storyboard v2, the three first-day screens: sign up with one work email, import the clients the old tool had, and send the first invoice to a customer"
        for name in ["shot.png", "flow.excalidraw"] {
            for (quotes, open, close) in [("double quotes", "\"", "\""), ("single quotes", "'", "'"), ("parentheses", "(", ")")] {
                for width in [CGFloat(480), 900] {
                    let label = "embed: a long caption of \(name) in \(quotes), \(Int(width)) wide"
                    let source = "![Alt](\(name) \(open)\(words)\(close))"
                    let (view, opened) = made(source, width: width)
                    let (one, _) = made("![Alt](\(name) \(open)Short\(close))", width: width)
                    guard let captioned = place(view), let short = place(one) else {
                        record(label, false, "not drawn")
                        continue
                    }
                    let column = ConflictBoxes.columnWidth(view.container)
                    let font = NSFont.systemFont(ofSize: Theme.scaled(11))
                    let needed = ceil((words as NSString).boundingRect(with: CGSize(width: column, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                       attributes: [.font: font]).height)
                    let row = ceil(("X" as NSString).boundingRect(with: CGSize(width: column, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                  attributes: [.font: font]).height)
                    let more = captioned.caption.height - short.caption.height
                    record("\(label): it wraps in the column, every row with room, and the text under it moves down by its rows",
                           needed > row && captioned.caption.height >= needed && more == needed - row && short.caption.height == Theme.lineHeight
                           && abs(captioned.caption.width - column) < 0.5 && top(view, of: "after") - top(one, of: "after") == more
                           && captioned.rect == short.rect && captioned.label == words,
                           "\(captioned.caption) for \(needed) of rows of \(row), short \(short.caption), after \(top(view, of: "after")) \(top(one, of: "after"))")
                    let at = NSPoint(x: captioned.caption.minX + 40, y: captioned.caption.maxY - row / 2)
                    record("\(label): its last row is the caption's to click", view.textView.diagrams.hit(at: at) == .caption(captioned.shape),
                           "\(String(describing: view.textView.diagrams.hit(at: at)))")
                    click(view, at: at)
                    let end = ("before\n\n![Alt](\(name) \(open)\(words)" as NSString).length
                    record("\(label): a click on it puts the caret at the end of the title, its source shown",
                           view.textView.selectedRange() == NSRange(location: end, length: 0) && Dump.lines(of: view)[2].visible == source && opened().isEmpty,
                           "\(view.textView.selectedRange()) for \(end)")
                }
            }
        }
        let (reference, _) = made("![Alt][r]\n\n[r]: shot.png \"Defined elsewhere\"")
        if let place = place(reference) {
            click(reference, at: middle(place.caption))
            record("embed: the caption of a reference takes the caret to the end of its source",
                   place.label == "Defined elsewhere" && reference.textView.selectedRange() == NSRange(location: 8 + 9, length: 0), "\(reference.textView.selectedRange())")
        } else {
            record("embed: the caption of a reference", false, "not drawn")
        }
    }

    // MARK: On disk

    private static func onDisk() {
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-diagram-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.md"), flow = folder.appendingPathComponent("my flow.excalidraw")
        let text = "![Flow](my%20flow.excalidraw)\n\nafter\n"
        try? Data(text.utf8).write(to: page)
        let (document, view) = editor(text, files: [:])
        var asked = 0
        var changes = 0
        let files = DiagramFiles { [weak view] in changes += 1; view?.diagramsChanged() }
        view.onEmbed = { asked += 1; return files.file($0, from: page) }
        let missing = top(view, of: "after")
        // An agent writes the file after the text: it is found and drawn.
        try? file(box).write(to: flow)
        spin(1.6)
        let first = top(view, of: "after")
        let drawn = view.textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: 860, height: 2000)).first
        record("diagram: a file written after the text is drawn", first != missing && drawn != nil && drawn?.reason == nil, "\(missing) \(first) \(drawn?.reason ?? "drawn")")
        // Then changes it, in place and by replacing it.
        try? file(box.replacingOccurrences(of: #""height":100"#, with: #""height":300"#)).write(to: flow)
        spin(0.5)
        let taller = top(view, of: "after")
        record("diagram: a file written again is drawn again", taller > first + 100, "\(first) \(taller)")
        try? file(box).write(to: flow, options: .atomic)
        spin(0.5)
        record("diagram: and one replaced", top(view, of: "after") == first, "\(top(view, of: "after"))")
        // Read while it is being written, half done: the last good preview stays, no block in
        // between, until the file is whole.
        let hold = Diagrams.holdSeconds
        Diagrams.holdSeconds = 1.5
        defer { Diagrams.holdSeconds = hold }
        let whole = file(box.replacingOccurrences(of: #""height":100"#, with: #""height":300"#))
        let seen = changes
        try? whole.prefix(whole.count / 2).write(to: flow)
        spin(0.5)
        let held = view.textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: 860, height: 2000)).first
        record("diagram: a file read half written keeps its last preview", changes > seen && top(view, of: "after") == first && held?.reason == nil,
               "\(changes - seen) changes, \(top(view, of: "after")) \(first) \(held?.reason ?? "drawn")")
        try? whole.write(to: flow)
        spin(0.5)
        record("diagram: and shows the new one once it is whole", top(view, of: "after") == taller, "\(top(view, of: "after")) \(taller)")
        // One that stays unreadable is said so, a moment later.
        try? Data("{".utf8).write(to: flow)
        spin(0.5)
        let still = top(view, of: "after")
        spin(1.5)
        let broken = view.textView.diagrams.rects(in: NSRect(x: 0, y: 0, width: 860, height: 2000)).first
        record("diagram: a file that stays unreadable is said so after a moment", still == taller && broken?.reason == "Can't be read: it is not JSON.",
               "\(still) \(taller) \(broken?.reason ?? "drawn")")
        try? file(box).write(to: flow)
        spin(0.5)
        record("diagram: and drawn again when it can be read", top(view, of: "after") == first, "\(top(view, of: "after"))")
        let before = asked
        for _ in 0..<5 { view.layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: 5), actualCharacterRange: nil); _ = top(view, of: "after") }
        record("diagram: the file is read once, not at each layout", asked == before, "\(asked - before)")
        try? FileManager.default.removeItem(at: flow)
        spin(0.5)
        record("diagram: deleted, it is missing again", top(view, of: "after") == missing && changes >= 4, "\(changes)")
        record("diagram: nothing on disk changes the text", document.bytesForSave() == Data(text.utf8), "")
        let image = folder.appendingPathComponent("shot.png")
        let bytes = png(height: 40)
        try? bytes.write(to: image)
        let (imageDocument, imageView) = editor("![Shot](shot.png)\n\nafter\n", files: [:])
        let imageFiles = DiagramFiles { [weak imageView] in imageView?.diagramsChanged() }
        imageView.onEmbed = { imageFiles.file($0, from: page) }
        let imageTop = top(imageView, of: "after")
        try? png(height: 100).write(to: image, options: .atomic)
        spin(0.5)
        record("picture: a file replaced on disk is drawn again",
               top(imageView, of: "after") == imageTop + 60 && imageDocument.content.diagrams.count == 1, "\(imageTop) \(top(imageView, of: "after"))")
        // The picture `Plain --diagram` draws never takes the place of the drawing, by a link or a hard link.
        try? file(box).write(to: flow)
        let out = folder.appendingPathComponent("out.png").path
        for make in [symlink, link] as [(UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32] {
            _ = make(flow.path, out)
            let refused = DiagramCommand.run([flow.path, out])
            record("diagram: a picture never replaces the drawing", refused == 1 && DiagramFiles.read(flow.path) == file(box), "\(refused)")
            unlink(out)
        }
        record("diagram: a picture, and another in its place", DiagramCommand.run([flow.path, out]) == 0 && DiagramCommand.run([flow.path, out, "--dark"]) == 0, "")
        // Never a pipe, which would keep the reader waiting, nor a folder.
        let pipe = folder.appendingPathComponent("pipe.excalidraw").path
        mkfifo(pipe, 0o600)
        record("diagram: a pipe is not read", DiagramFiles.read(pipe) == nil && DiagramFiles.read(folder.path) == nil, "")
        let asking = Date()
        var unread = false, other = false
        if case .unreadable = files.file("pipe.excalidraw", from: page) { unread = true }
        if case .missing = files.file("page.md?x.excalidraw", from: page) { other = true }
        record("diagram: nor watched, and nothing waits for it", unread
               && FileWatcher(path: pipe, onChange: {}).whereIsTheFile() != nil && Date().timeIntervalSince(asking) < 1, "")
        record("diagram: no other kind of file is read", other, "")
    }

    // MARK: Links

    private static func links() {
        let page = URL(fileURLWithPath: "/tmp/notes/page.md")
        for (written, expected) in [("a.excalidraw", "/tmp/notes/a.excalidraw"), ("../b%20c.excalidraw", "/tmp/b c.excalidraw"),
                                    ("/x/a.excalidraw", "/x/a.excalidraw"), ("file:///x/a.excalidraw", "/x/a.excalidraw"),
                                    ("https://example.com/a.excalidraw", nil), ("ftp://h/a.excalidraw", nil), ("", nil)] as [(String, String?)] {
            let got = LinkOpener.file(written, from: page)?.path
            record("diagram: file of \(written.debugDescription)", got == expected, got ?? "nil")
        }
        record("diagram: no file for a relative path in a text never saved", LinkOpener.file("a.excalidraw", from: nil) == nil, "")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("plain-\(UUID().uuidString).excalidraw")
        try? file(box).write(to: url)
        let opens = LinkOpener.opensDiagrams
        defer {
            LinkOpener.opensDiagrams = opens
            try? FileManager.default.removeItem(at: url)
        }
        let standard = url.standardizedFileURL, real = URL(fileURLWithPath: FileCodec.resolve(url).path)
        LinkOpener.opensDiagrams = { _ in true }
        record("diagram: opens with the app for it", LinkOpener.target(of: url.path, from: nil) == .file(real), "\(LinkOpener.target(of: url.path, from: nil))")
        LinkOpener.opensDiagrams = { _ in false }
        record("diagram: no app for it, shown in Finder", LinkOpener.target(of: url.path, from: nil) == .runnable(standard), "")
        LinkOpener.opensDiagrams = { _ in true }
        let program = url.deletingPathExtension().appendingPathExtension("command"), link = url.deletingPathExtension().appendingPathExtension("link.excalidraw")
        try? Data("#!/bin/sh\n".utf8).write(to: program)
        chmod(program.path, 0o755)
        symlink(program.path, link.path)
        record("diagram: a link of that name to a program is never opened", LinkOpener.target(of: link.path, from: nil) == .runnable(link.standardizedFileURL),
               "\(LinkOpener.target(of: link.path, from: nil))")
        unlink(link.path)
        unlink(program.path)
        LinkOpener.opensDiagrams = { _ in true }
        chmod(url.path, 0o755)
        record("diagram: one that can run is never opened", LinkOpener.target(of: url.path, from: nil) == .runnable(standard), "")
    }

    // MARK: Movies

    /// A small invented movie, written when a check needs one: frames of one grey, a few a second.
    /// `turned` is a phone recording: stored on its side with the turn that stands it up.
    @discardableResult
    static func writeMovie(to url: URL, width: Int = 160, height: Int = 90, seconds: Int = 2, turned: Bool = false, grey: UInt8 = 120) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = false
        if turned { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let pixels: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                     kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pixels)
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let perSecond: Int32 = 5
        for frame in 0..<seconds * Int(perSecond) {
            let waited = Date()
            while !input.isReadyForMoreMediaData, Date().timeIntervalSince(waited) < 5 { usleep(2000) }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, pixels as CFDictionary, &made)
            guard let buffer = made else { return false }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(grey), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: perSecond)) else { return false }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return writer.status == .completed
    }

    /// Makes a movie larger without changing what plays: room no player reads, after its last
    /// part, that takes no room on disk.
    static func pad(movie url: URL, to bytes: Int) {
        guard let handle = try? FileHandle(forWritingTo: url), let size = try? handle.seekToEnd(), bytes > Int(size) + 8 else { return }
        var room = UInt32(bytes - Int(size)).bigEndian
        handle.write(Data(bytes: &room, count: 4) + Data("free".utf8))
        try? handle.truncate(atOffset: UInt64(bytes))
        try? handle.close()
    }

    /// A local movie is one more kind of embed (12 Dec 2026): its first frame, one Play and its length
    /// at rest, the Mac's own player in the same rectangle once Play is clicked. Invented movies,
    /// made here. No window is shown; the waits run the main run loop. Run after every other check:
    /// see `run`.
    static func movies() {
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let bounds = NSRect(x: 0, y: 0, width: 2000, height: 6000)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plain-movie-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.md")
        func at(_ name: String) -> URL { folder.appendingPathComponent(name) }
        /// Until the posters asked for are made, or said not to be.
        func settle(_ view: PlainEditorView) {
            let patience = Date().addingTimeInterval(10)
            while view.textView.diagrams.isLoading, Date() < patience { spin(0.02) }
            view.layoutManager.ensureLayout(for: view.container)
        }
        /// A text in that folder, its files given as the app gives them.
        func made(_ text: String, width: CGFloat = 860, wait: Bool = true) -> (PlainEditorView, opened: () -> [String]) {
            let view = editor(text, width: width, files: [:]).1
            var opened: [String] = []
            view.onLinkClick = { opened.append($0) }
            view.onEmbedOpenTitle = { _ in "Open in Player" }
            view.onEmbed = { LinkOpener.file($0, from: page).map { DiagramFiles.file(at: $0.path) } ?? .missing }
            if wait { settle(view) }
            return (view, { opened })
        }
        func places(_ view: PlainEditorView) -> [Diagrams.Place] {
            view.layoutManager.ensureLayout(for: view.container)
            return view.textView.diagrams.rects(in: bounds)
        }
        func middle(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }
        func size(_ place: Diagrams.Place?) -> String { place.map { "\(Int($0.rect.width))×\(Int($0.rect.height))" } ?? "nil" }

        // What is one: a local .mov, .mp4 or .m4v alone on its line.
        for name in ["clip.mov", "clip.mp4", "clip.m4v", "CLIP.MOV", "my%20clip.mov"] {
            let found = editor("x\n\n![Clip](\(name))\n\ny\n", files: [:]).1.content.diagrams.count
            record("movie: \(name) alone on its line is an embed", found == 1 && Diagrams.kind(of: name) == .movie, "\(found)")
        }
        for (name, text) in [("with words", "See ![Clip](clip.mov)"), ("in a list", "- ![Clip](clip.mov)"), ("on the web", "![Clip](https://example.com/clip.mov)"),
                             ("a sound", "![Clip](clip.mp3)")] {
            record("movie: \(name) stays in the text", editor("x\n\n\(text)\n\ny\n", files: [:]).1.content.diagrams.isEmpty, text)
        }
        record("movie: lengths read as a clock", [42, 0.4, 59.6, 3723].map { Movie.length($0) } == ["0:42", "0:00", "1:00", "1:02:03"], "")

        // At rest: the first frame at the movie's size, one Play in its middle, its length.
        guard writeMovie(to: at("clip.mov")), writeMovie(to: at("wide.mp4"), width: 1280, height: 720, seconds: 1),
              writeMovie(to: at("phone.mov"), turned: true), writeMovie(to: at("big.mov")) else {
            return record("movie: the check's own movies are written", false, "AVAssetWriter failed")
        }
        let (loading, _) = made("before\n\n![Clip](clip.mov)\n\nafter\n", wait: false)
        let bare = top(loading, of: "after")
        record("movie: until its first frame is made it takes no room, and its source is hidden",
               loading.textView.diagrams.isLoading && places(loading).isEmpty && Dump.lines(of: loading)[2].visible.isEmpty, "\(places(loading))")
        settle(loading)
        let rest = places(loading).first
        record("movie: a small one shows its first frame at its size, at the column's left",
               rest?.rect.size == CGSize(width: 160, height: 90) && rest?.movie?.poster != nil && rest?.reason == nil
               && abs((rest?.rect.minX ?? 0) - loading.textView.textContainerOrigin.x - ConflictBoxes.columnLeft(loading.container)) < 1
               && top(loading, of: "after") > bare + 90 && Dump.lines(of: loading)[2].visible.isEmpty, "\(size(rest)) \(String(describing: rest?.movie))")
        record("movie: one Play disc in its middle, and its length", rest?.play.map { abs($0.midX - rest!.rect.midX) <= 0.5 && abs($0.midY - rest!.rect.midY) <= 0.5
            && $0.width == 54 && $0.height == 54 } == true && rest?.movie?.length == "0:02", "\(String(describing: rest?.play)) \(rest?.movie?.length ?? "nil")")
        record("movie: the same Open as a picture, named by the host", rest?.open == "Open in Player" && rest?.pill != nil, "\(rest?.open ?? "nil")")
        if let rest, let play = rest.play {
            record("movie: the disc is Play's to click, the rest of the poster the picture's",
                   loading.textView.diagrams.hit(at: middle(play)) == .play(rest.shape)
                   && loading.textView.diagrams.hit(at: NSPoint(x: rest.rect.minX + 4, y: rest.rect.minY + 4)) == .media(rest.shape), "")
        }
        let after = top(loading, of: "after")
        loading.textView.arm(caret: 12)
        let source = Dump.lines(of: loading)[2]
        record("movie: the caret shows dimmed source and moves nothing",
               source.visible == "![Clip](clip.mov)" && source.runs.allSatisfy { $0.style == "dim" } && top(loading, of: "after") == after, runs(source))
        let (captioned, _) = made("before\n\n![Clip](clip.mov \"Importing 12 clients\")\n\nafter\n")
        record("movie: its title is a caption under it, one more line", places(captioned).first?.label == "Importing 12 clients"
               && top(captioned, of: "after") - after == Theme.lineHeight, "\(places(captioned).first?.label ?? "nil")")

        let (wide, _) = made("![Wide](wide.mp4)\n\nafter\n")
        let wideRect = places(wide).first?.rect ?? .zero
        let column = ConflictBoxes.columnWidth(wide.container)
        record("movie: a wide one fits the text column, its shape kept",
               abs(wideRect.width - column) < 1 && abs(wideRect.height - column * 720 / 1280) < 1 && places(wide).first?.play?.width == 64,
               "\(wideRect), column \(column)")
        let (phone, _) = made("![Phone](phone.mov)\n\nafter\n")
        let stood = places(phone).first
        let frame = stood?.movie?.poster?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        record("movie: a phone recording stands up, its frame too", stood?.rect.size == CGSize(width: 90, height: 160) && frame.map { $0.height > $0.width } == true,
               "\(size(stood)), frame \(frame?.width ?? 0)×\(frame?.height ?? 0)")

        // Larger than a picture may be: a movie is not read, so it has no such limit.
        pad(movie: at("big.mov"), to: 21_000_000)
        let bigBytes = (try? FileManager.default.attributesOfItem(atPath: at("big.mov").path)[.size] as? Int) ?? 0
        try? FileManager.default.copyItem(at: at("big.mov"), to: at("big.png"))
        let began = Date()
        let given = DiagramFiles.file(at: at("big.mov").path)
        var isFile = false
        if case .movie(let url) = given { isFile = url == at("big.mov") }
        var pictureTooLarge = false
        if case .tooLarge(let bytes) = DiagramFiles.file(at: at("big.png").path) { pictureTooLarge = bytes == 21_000_000 }
        let (big, _) = made("![Big](big.mov)\n\nafter\n")
        record("movie: one of 21 MB is given as its file, not read, and shown; a picture that large is not",
               bigBytes == 21_000_000 && isFile && pictureTooLarge && places(big).first?.rect.size == CGSize(width: 160, height: 90)
               && places(big).first?.movie?.length == "0:02" && Date().timeIntervalSince(began) < 5,
               "\(bigBytes) bytes, \(size(places(big).first)) in \(Date().timeIntervalSince(began)) s")

        // No preview: the same block as a picture, with the real reason.
        try? Data("not a movie at all".utf8).write(to: at("broken.mp4"))
        try? Data(count: 4096).write(to: at("empty.mov"))
        writeMovie(to: at("locked.mov"))
        chmod(at("locked.mov").path, 0)
        let missing = "Not found next to this note. Click to fix the path; it appears as soon as the file does."
        for (name, reason, button) in [("broken.mp4", "Can't be read as a video.", true), ("empty.mov", "Can't be read as a video.", true), ("none.mov", missing, false),
                                       ("locked.mov", getuid() == 0 ? nil : "Can't be read: Plain has no access to this file.", true)] as [(String, String?, Bool)] {
            let (view, _) = made("before\n\n![Clip](\(name) \"Its caption\")\n\nafter\n")
            let place = places(view).first
            record("movie: \(name) has a block that says why, and its caption", place?.reason == reason && (reason == nil || (place?.button != nil) == button)
                   && place?.play == nil && place?.label == (reason ?? "Its caption") && Dump.lines(of: view)[2].visible.isEmpty, "\(place?.reason ?? "nil")")
        }
        let bytes = editor("![Clip](clip.mov)\n", files: ["clip.mov": Data(count: 10)]).1
        record("movie: a host that gives bytes has none to play", places(bytes).first?.reason == "Can't be read as a video.", places(bytes).first?.reason ?? "nil")

        // Its file replaced or deleted while the poster is made: the late one is dropped.
        writeMovie(to: at("swap.mov"))
        let (swap, _) = made("![Swap](swap.mov)\n\nafter\n", wait: false)
        writeMovie(to: at("swap.mov"), width: 200, height: 200, seconds: 3)
        swap.diagramsChanged()
        settle(swap)
        spin(0.2)
        record("movie: replaced while its poster was made, the new movie shows",
               places(swap).first?.rect.size == CGSize(width: 200, height: 200) && places(swap).first?.movie?.length == "0:03", size(places(swap).first))
        writeMovie(to: at("gone.mov"))
        let (gone, _) = made("![Gone](gone.mov)\n\nafter\n", wait: false)
        try? FileManager.default.removeItem(at: at("gone.mov"))
        gone.diagramsChanged()
        let saidAtOnce = places(gone).first?.reason
        spin(0.5)
        record("movie: deleted while its poster was made, the block stays", saidAtOnce == missing && places(gone).first?.reason == missing && !gone.textView.diagrams.isLoading,
               "\(saidAtOnce ?? "nil") then \(places(gone).first?.reason ?? "nil")")

        // Watched like a picture: written later it appears, replaced it is shown again, the last poster kept meanwhile.
        let (watched, _) = made("![Later](later.mov)\n\nafter\n")
        let files = DiagramFiles { [weak watched] in watched?.diagramsChanged() }
        watched.onEmbed = { files.file($0, from: page) }
        record("movie: control, not there yet", places(watched).first?.reason == missing, places(watched).first?.reason ?? "nil")
        writeMovie(to: at("later.mov"))
        spin(1.6)
        settle(watched)
        record("movie: written after the text, it appears by itself", places(watched).first?.rect.size == CGSize(width: 160, height: 90), size(places(watched).first))
        writeMovie(to: at("later.mov"), width: 120, height: 200)
        let patience = Date().addingTimeInterval(5)
        var kept = true
        while places(watched).first?.rect.size != CGSize(width: 120, height: 200), Date() < patience {
            spin(0.02)
            kept = kept && places(watched).first?.movie?.poster != nil
        }
        record("movie: replaced on disk, the new one shows, the last poster kept until then",
               places(watched).first?.rect.size == CGSize(width: 120, height: 200) && kept, "\(size(places(watched).first)) kept \(kept)")

        // Play: the Mac's own player in the poster's rectangle. Nothing moves, the caret stays.
        let both = "before\n\n![One](clip.mov \"First\")\n\nbetween\n\n![Two](wide.mp4)\n\nafter\n"
        let (view, opened) = made(both)
        let diagrams = view.textView.diagrams
        view.textView.arm(caret: 3)
        guard places(view).count == 2, let one = places(view).first, let two = places(view).last, let onePlay = one.play, let twoPlay = two.play else {
            return record("movie: two movies, each with its Play", false, "\(places(view))")
        }
        func players() -> [AVPlayerView] { view.textView.subviews.compactMap { $0 as? AVPlayerView } }
        let below = top(view, of: "after")
        click(view, at: middle(onePlay))
        let first = diagrams.playback
        record("movie: Play puts the Mac's own player exactly where the poster is",
               first?.view.frame == one.rect && players().count == 1 && players().first === first?.view && first?.view.controlsStyle == .inline
               && first?.player.rate == 1 && first?.destination == "clip.mov", "\(String(describing: first?.view.frame)) for \(one.rect), rate \(first?.player.rate ?? -1)")
        record("movie: Play moves no text, keeps the caret, reveals and opens nothing",
               view.textView.selectedRange() == NSRange(location: 3, length: 0) && top(view, of: "after") == below && places(view).first?.rect == one.rect
               && Dump.lines(of: view)[2].visible.isEmpty && opened().isEmpty && view.content.snapshot() == both,
               "\(view.textView.selectedRange()) after \(top(view, of: "after")) for \(below)")
        record("movie: while it plays its poster has no Play, the other keeps its own", places(view).first?.play == nil && places(view).last?.play == twoPlay, "")
        // Another file of the text changes: the movie that plays is the same file, and plays on.
        view.diagramsChanged()
        record("movie: files asked again, the same movie plays on", diagrams.playback === first && first?.player.rate == 1 && players().count == 1, "")
        // Text typed above it: the player follows its poster.
        /// The text is drawn, as a window does after any change.
        func draw() {
            view.layoutManager.ensureLayout(for: view.container)
            if let bitmap = view.textView.bitmapImageRepForCachingDisplay(in: view.textView.bounds) { view.textView.cacheDisplay(in: view.textView.bounds, to: bitmap) }
            spin(0.1)
        }
        view.textView.insertText("A new first line.\n\n", replacementRange: NSRange(location: 0, length: 0))
        view.content.restyleNow()
        let moved = places(view).first?.rect
        draw()
        record("movie: text typed above it, the player follows its poster",
               moved.map { $0.minY > one.rect.minY + Theme.lineHeight } == true && diagrams.playback === first && first?.view.frame == moved,
               "\(String(describing: first?.view.frame)) for \(String(describing: moved))")
        // A second Play: one player in the view, the first movie back on its poster.
        if let second = places(view).last?.play { click(view, at: middle(second)) }
        let now = diagrams.playback
        record("movie: a second Play pauses the first and takes the one player",
               now != nil && now !== first && now?.destination == "wide.mp4" && first?.player.rate == 0 && now?.player.rate == 1 && players().count == 1
               && players().first === now?.view && now?.view.frame == places(view).last?.rect && places(view).first?.play != nil,
               "\(now?.destination ?? "nil") rates \(first?.player.rate ?? -1) \(now?.player.rate ?? -1), \(players().count) players")
        // Another view of the app starts a clip: this one pauses, and keeps its place.
        let (other, _) = made("![One](clip.mov)\n")
        if let play = places(other).first?.play { click(other, at: middle(play)) }
        record("movie: a clip started in another view pauses this one, where it is",
               other.textView.diagrams.playback?.player.rate == 1 && now?.player.rate == 0 && diagrams.playback === now && players().count == 1, "\(now?.player.rate ?? -1)")
        // This one goes on again from its own controls: now the other pauses.
        now?.player.play()
        record("movie: a clip that goes on from its own controls pauses the other one",
               now?.player.rate == 1 && other.textView.diagrams.playback?.player.rate == 0, "\(now?.player.rate ?? -1) \(other.textView.diagrams.playback?.player.rate ?? -1)")
        other.textView.diagrams.stopPlayback()
        // At its end: the poster and Play are back, and Play plays it again.
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: now?.player.currentItem)
        spin(0.05)
        record("movie: at its end the poster and its Play are back", diagrams.playback == nil && players().isEmpty && places(view).last?.play != nil, "\(players().count) players")
        if let again = places(view).last?.play { click(view, at: middle(again)) }
        let replay = diagrams.playback
        record("movie: Play plays it again", replay != nil && replay?.player.rate == 1 && players().count == 1, "")
        // Its file replaced while it plays: that movie is no more, its player goes.
        writeMovie(to: at("wide.mp4"), width: 640, height: 480, seconds: 1)
        view.diagramsChanged()
        record("movie: its file replaced while it plays, the player goes", diagrams.playback == nil && players().isEmpty && replay?.player.rate == 0, "\(players().count) players")
        settle(view)
        // Its line deleted while it plays.
        if let play = places(view).first?.play { click(view, at: middle(play)) }
        let doomed = diagrams.playback
        let line = (view.content.string as NSString).range(of: "![One](clip.mov \"First\")\n")
        view.textView.insertText("", replacementRange: line)
        view.content.restyleNow()
        draw()
        record("movie: its line deleted while it plays, the player goes", doomed != nil && diagrams.playback == nil && players().isEmpty && doomed?.player.rate == 0,
               "\(players().count) players, \(view.content.diagrams.count) embeds")
    }
}
