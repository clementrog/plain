import AppKit
import PlainKit

/// `Plain --diagram`, for agents: how to write an Excalidraw file that Plain draws, and a look at one.
/// It reads one file and writes one picture. It never writes the Excalidraw file.
enum DiagramCommand {
    static func run(_ arguments: [String]) -> Int32 {
        let paths = arguments.filter { $0 != "--dark" }
        guard paths.count <= 2, !paths.contains(where: { $0.hasPrefix("--") }) else {
            print("usage: Plain --diagram [flow.excalidraw [out.png] [--dark]]")
            return 2
        }
        guard let path = paths.first else {
            print(guide)
            return 0
        }
        guard let data = DiagramFiles.read(path) else {
            print("DIAGRAM: \(path) was not found")
            return 1
        }
        let drawing: ExcalidrawDrawing
        do { drawing = try ExcalidrawDrawing(data) } catch {
            print("DIAGRAM: \(path) \((error as? ExcalidrawDrawing.Unreadable)?.reason ?? "cannot be read")")
            return 1
        }
        let counts = drawing.counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
        print("DIAGRAM: \(path)  \(Int(drawing.bounds.width))x\(Int(drawing.bounds.height))  \(counts)")
        for issue in drawing.issues { print("CHECK: \(issue)") }
        guard paths.count == 2 else { return 0 }
        // A picture, never over the drawing or any other kind of file.
        guard (paths[1] as NSString).pathExtension.lowercased() == "png" else {
            print("the picture must be a .png file")
            return 2
        }
        // It may take the place of an earlier picture, never of anything else: a link of that name may
        // lead to the drawing itself.
        guard isFreeOrPicture(paths[1]) else {
            print("\(paths[1]) is not a picture: nothing was written")
            return 1
        }
        guard let image = drawing.image(dark: arguments.contains("--dark")),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: paths[1]), options: .atomic) } catch {
            print("cannot write \(paths[1]): \(error.localizedDescription)")
            return 1
        }
        print("PICTURE: \(paths[1])  \(image.width)x\(image.height)")
        return 0
    }

    private static func isFreeOrPicture(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT }
        guard st.st_mode & S_IFMT == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { return false }
        return (try? handle.read(upToCount: 8)) == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    }

    private static let guide = """
        Plain draws Excalidraw files in Markdown. Put the file next to the text and write, alone on a line:

        ![What it shows](flow.excalidraw)

        To make or change a diagram, write the .excalidraw file. Plain draws it again as soon as it is written. Then look at it:

        Plain --diagram flow.excalidraw out.png [--dark]

        It prints what is drawn, one CHECK line for each problem, and draws the picture: open it and look before you are done.

        The file is Excalidraw's own JSON, so the user can open and edit it at excalidraw.com. Change only the elements you mean to: keep the ids, seeds and places of the others, the user may have moved them.

        {"type":"excalidraw","version":2,"source":"plain","elements":[
          {"type":"rectangle","id":"a","x":0,"y":0,"width":180,"height":80,"strokeColor":"#1e1e1e","backgroundColor":"#a5d8ff","fillStyle":"solid","strokeWidth":2,"strokeStyle":"solid","roughness":1,"opacity":100,"roundness":{"type":3},"seed":11,"boundElements":[{"type":"text","id":"a-text"},{"type":"arrow","id":"a-b"}]},
          {"type":"text","id":"a-text","containerId":"a","x":50,"y":27,"width":80,"height":25,"text":"Draft","originalText":"Draft","fontSize":20,"fontFamily":5,"lineHeight":1.25,"textAlign":"center","verticalAlign":"middle","strokeColor":"#1e1e1e","seed":12},
          {"type":"rectangle","id":"b","x":300,"y":0,"width":180,"height":80,"strokeColor":"#1e1e1e","backgroundColor":"transparent","seed":13,"boundElements":[{"type":"arrow","id":"a-b"}]},
          {"type":"arrow","id":"a-b","x":184,"y":40,"width":112,"height":0,"points":[[0,0],[112,0]],"endArrowhead":"arrow","startBinding":{"elementId":"a","focus":0,"gap":4},"endBinding":{"elementId":"b","focus":0,"gap":4},"strokeColor":"#1e1e1e","seed":14}
        ],"appState":{"viewBackgroundColor":"#ffffff"},"files":{}}

        Types: rectangle, ellipse, diamond, arrow, line, text, freedraw, frame, image. x and y are the top left; y goes down. Points are relative to x and y.
        Text in a shape is a text element with the shape's id as containerId, listed in the shape's boundElements. There is no "label" field. A character is about half of fontSize wide; give the shape the room.
        An arrow names the shapes it joins in startBinding and endBinding, and they list it in boundElements, so it follows when the user moves them.
        Later elements are drawn over earlier ones. Fills: solid, hachure, cross-hatch. Lines: solid, dashed, dotted. Text of 16 to 20 reads well; keep a drawing under 1100 wide, so it is not made smaller to fit the window.
        """
}
