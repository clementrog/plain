import AppKit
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
        pictures()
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
        record("diagram: with the caret, its source", shown(view).visible == "![Title](…)" && shown(view).runs.allSatisfy { $0.style == "dim" },
               "\(shown(view).visible) \(runs(shown(view)))")
        view.textView.arm(caret: 0)
        record("diagram: the caret gone, nothing again", shown(view).visible.isEmpty && top(view, of: "after") == after, shown(view).visible)
        for (name, source) in [("no title", "![](a.excalidraw)"), ("a long title", "![\(String(repeating: "long ", count: 60))](a.excalidraw)"),
                               ("a title with bold", "![a **b** c](a.excalidraw)"), ("blanks around it", "  ![T](a.excalidraw)  ")] {
            let other = editor("before\n\n\(source)\n\nafter\n", files: files).1
            record("diagram: \(name), nothing shows", shown(other).visible.trimmingCharacters(in: .whitespaces).isEmpty && top(other, of: "after") == after,
                   "\(shown(other).visible) \(top(other, of: "after")) \(after)")
        }
        // Too long for the window: its source is cut at the edge, and still nothing moves.
        for (name, width, title) in [("a narrow window", CGFloat(220), "How a note becomes a drawing"), ("a long title", 860, String(repeating: "long ", count: 60))] {
            let other = editor("before\n\n![\(title)](a.excalidraw)\n\nafter\n", width: width, files: files).1
            let was = top(other, of: "after")
            for caret in [8, 14, 9 + title.utf16.count, 14 + title.utf16.count] {
                other.textView.arm(caret: caret)
                record("diagram: \(name), the caret at \(caret) moves nothing", top(other, of: "after") == was, "\(was) \(top(other, of: "after"))")
            }
        }
        let missing = editor("before\n\n![Title](none.excalidraw)\n\nafter\n", files: files).1
        record("diagram: with no drawing, its title shows", shown(missing).visible == "Title", shown(missing).visible)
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
        // Missing or broken: one line says so.
        for name in ["none.excalidraw", "broken.excalidraw"] {
            let text = "![T](\(name))\n\nafter\n"
            let room = top(editor(text, files: files).1, of: "after") - 2 * Theme.lineHeight
            record("diagram: \(name) takes one line", room > Theme.lineHeight && room < 3 * Theme.lineHeight, "\(room)")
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
               source.visible == "![Alt](…)" && source.runs.allSatisfy { $0.style == "dim" } && top(picture, of: "after") == after, runs(source))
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
        for (name, reason) in [("missing.png", "was not found"), ("broken.png", "cannot be read")] {
            let other = view("![Alt](\(name) \"Login screen\")")
            let label = other.textView.diagrams.rects(in: bounds).first?.label
            let line = Dump.lines(of: other)[2]
            record("picture: \(name) shows the reason", label == "\(name) \(reason)" && line.visible == "Alt"
                   && line.runs.allSatisfy { $0.style == "dim" }, "\(label ?? "nil") \(runs(line))")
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
        view.onDiagram = { asked += 1; return files.data($0, from: page) }
        let missing = top(view, of: "after")
        // An agent writes the file after the text: it is found and drawn.
        try? file(box).write(to: flow)
        spin(1.6)
        let first = top(view, of: "after")
        record("diagram: a file written after the text is drawn", first > missing + 30, "\(missing) \(first)")
        // Then changes it, in place and by replacing it.
        try? file(box.replacingOccurrences(of: #""height":100"#, with: #""height":300"#)).write(to: flow)
        spin(0.5)
        let taller = top(view, of: "after")
        record("diagram: a file written again is drawn again", taller > first + 100, "\(first) \(taller)")
        try? file(box).write(to: flow, options: .atomic)
        spin(0.5)
        record("diagram: and one replaced", top(view, of: "after") == first, "\(top(view, of: "after"))")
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
        imageView.onDiagram = { imageFiles.data($0, from: page) }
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
        record("diagram: nor watched, and nothing waits for it", files.data("pipe.excalidraw", from: page) == nil
               && FileWatcher(path: pipe, onChange: {}).whereIsTheFile() != nil && Date().timeIntervalSince(asking) < 1, "")
        record("diagram: no other kind of file is read", files.data("page.md?x.excalidraw", from: page) == nil, "")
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
}
