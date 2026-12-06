#if os(macOS)
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The pictures and drawings of one view, drawn in room the layout leaves under their lines.
/// The host reads the files.
package final class Diagrams {
    /// What is known of one file, read once until the host says the files changed.
    private enum File {
        case drawing(ExcalidrawDrawing)
        case picture(NSImage)
        /// Why there is none, said in its place.
        case none(String)

        func label(for shape: DiagramShape) -> String? {
            if case .none(let reason) = self { return reason }
            return shape.caption
        }
    }

    private weak var view: EditorTextView?
    /// The bytes of the file a destination names. See `PlainEditorView.onDiagram`.
    var source: ((String) -> Data?)?
    private var files: [String: File] = [:]

    /// Under a picture or the reason it is missing.
    private static let gapBelow: CGFloat = 12
    /// A text of Excalidraw's medium size is drawn a little larger than the text around it.
    private static let naturalScale: CGFloat = 0.75
    private static let tallest: CGFloat = 4000

    init(view: EditorTextView) {
        self.view = view
    }

    private static let imageTypes = Set(NSImage.imageTypes)
    private static let imageExtensions = Set(imageTypes.compactMap { UTType($0)?.preferredFilenameExtension })
        .union(["jpg", "tif", "png", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "pdf"])

    /// Only local paths, and only types the Mac draws.
    package static func fileExtension(_ destination: String) -> String? {
        guard let url = URL(string: destination), url.scheme == nil || url.isFileURL,
              url.host() == nil || (url.isFileURL && url.host()?.lowercased() == "localhost") else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "excalidraw" || imageExtensions.contains(ext) { return ext }
        if let type = UTType(filenameExtension: ext), imageTypes.contains(type.identifier) { return ext }
        return nil
    }

    private func file(_ destination: String) -> File? {
        guard let source else { return nil }
        if let known = files[destination] { return known }
        let file: File
        if let ext = Self.fileExtension(destination), let data = source(destination) {
            if ext == "excalidraw" {
                do { file = .drawing(try ExcalidrawDrawing(data)) } catch {
                    file = .none("\(Self.name(destination)) \((error as? ExcalidrawDrawing.Unreadable)?.reason ?? "cannot be read")")
                }
            } else {
                file = Self.picture(data, destination: destination, ext: ext)
            }
        } else {
            file = .none("\(Self.name(destination)) was not found")
        }
        files[destination] = file
        return file
    }

    private static func name(_ destination: String) -> String {
        URL(string: destination)?.lastPathComponent ?? destination
    }

    private static func picture(_ data: Data, destination: String, ext: String) -> File {
        let name = name(destination)
        let broken = File.none("\(name) cannot be read")
        let tooLarge = File.none("\(name) is too large to draw")
        guard data.count <= ExcalidrawDrawing.maxBytes else { return tooLarge }
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap { CGImageSourceGetType($0) } as String?
        if let source, let type, type != UTType.pdf.identifier {
            // Count pixels before decoding. Take only the first frame and honor its orientation.
            guard let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = header[kCGImagePropertyPixelWidth] as? Int, let height = header[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { return broken }
            guard width <= ExcalidrawDrawing.maxPixels / height else { return tooLarge }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), Int(tallest) * 2)]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return broken }
            let turned = (5...8).contains(header[kCGImagePropertyOrientation] as? Int ?? 1)
            let scale: CGFloat = (name as NSString).deletingPathExtension.hasSuffix("@2x") ? 2 : 1
            let size = CGSize(width: CGFloat(turned ? height : width) / scale, height: CGFloat(turned ? width : height) / scale)
            return .picture(NSImage(cgImage: image, size: size))
        }
        // AppKit draws SVG and the first page of a PDF at the size of the room they get.
        let image: NSImage
        if type == UTType.pdf.identifier, let page = NSPDFImageRep(data: data), page.pageCount > 0 {
            page.currentPage = 0
            image = NSImage(size: page.size)
            image.addRepresentation(page)
        } else if ext == "svg", let svg = NSImage(data: data) {
            image = svg
        } else {
            return broken
        }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return broken }
        guard size.width * size.height <= CGFloat(ExcalidrawDrawing.maxPixels) else { return tooLarge }
        return .picture(image)
    }

    /// The files changed, or where they are: each is asked for again. The text in view stays where it is.
    func reload() {
        guard let view else { return }
        // Not one the text names no more: its file is not read again.
        files = [:]
        guard let shapes = view.content?.diagrams, !shapes.isEmpty else { return }
        let marks = view.changeMarks ?? ChangeMarks(view: view)
        let top = view.window == nil ? nil : textBelow(marks.topOfWindow(), shapes) ?? marks.topOfWindow()
        layOutAgain(shapes)
        if let top { marks.scroll(top: top) }
    }

    /// With the top of the window inside a drawing, the line under that drawing, when it is in view:
    /// the text being read is under it, not the drawing's own line.
    private func textBelow(_ top: (index: Int, offset: CGFloat)?, _ shapes: [DiagramShape]) -> (index: Int, offset: CGFloat)? {
        guard let view, let top, let layout = view.layoutManager, let storage = view.textStorage, top.index < storage.length else { return nil }
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: top.index, length: 0))
        guard shapes.contains(where: { NSIntersectionRange($0.range, line).length > 0 }), NSMaxRange(line) < storage.length else { return nil }
        let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: top.index), effectiveRange: nil)
        let used = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(line) - 1), effectiveRange: nil)
        let windowTop = fragment.minY + top.offset
        guard windowTop >= used.maxY else { return nil }
        let below = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(line)), effectiveRange: nil)
        guard below.minY < windowTop + view.visibleRect.height else { return nil }
        return (NSMaxRange(line), windowTop - below.minY)
    }

    /// The lines of these drawings are laid out again.
    func layOutAgain(_ shapes: [DiagramShape]) {
        guard let view, let layout = view.layoutManager, let storage = view.textStorage, storage.length > 0 else { return }
        let text = storage.string as NSString
        for shape in shapes {
            let line = text.lineRange(for: NSRange(location: min(shape.range.location, text.length - 1), length: 0))
            // The glyphs too: its image shows or not with its drawing.
            layout.invalidateGlyphs(forCharacterRange: line, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        }
        view.needsDisplay = true
    }

    // MARK: Layout

    /// Hide the source of a drawn image until its line is revealed. The line keeps its height.
    package func hidden(in characters: NSRange, revealed: NSRange?) -> [NSRange] {
        guard let shapes = view?.content?.diagrams else { return [] }
        return shapes.filter { shape in
            guard NSIntersectionRange(shape.range, characters).length > 0, let file = file(shape.destination) else { return false }
            if case .none = file { return false }
            return revealed.map { NSIntersectionRange($0, shape.range).length == 0 } ?? true
        }.map(\.range)
    }

    /// How far under its line a drawing starts, and how much room follows it: its own margin goes over
    /// the line, so what is drawn has one line of room above and below.
    private func gaps(_ file: File, width: CGFloat) -> (above: CGFloat, below: CGFloat) {
        guard case .drawing(let drawing) = file else { return (0, Self.gapBelow) }
        guard !drawing.hasBackground else { return (0, Theme.lineHeight) }
        let margin = (ExcalidrawDrawing.margin * width / drawing.bounds.width).rounded(.down)
        return (-margin, Theme.lineHeight - margin)
    }

    /// Natural size, smaller to fit the window. Like a wide table, it may be wider than the column.
    private func size(_ file: File, in container: NSTextContainer) -> CGSize {
        let natural: CGSize, naturalScale: CGFloat
        switch file {
        case .drawing(let drawing):
            natural = drawing.bounds.size
            naturalScale = Self.naturalScale * Theme.fontSize / Theme.actualSize
        case .picture(let image):
            natural = image.size
            naturalScale = 1
        case .none:
            return CGSize(width: ConflictBoxes.columnWidth(container), height: Theme.lineHeight)
        }
        let width = max(container.size.width - 2 * container.lineFragmentPadding, 1)
        let scale = min(naturalScale, width / natural.width, Self.tallest / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    /// The room left under a drawn line that holds these characters, when an image ends on it.
    func room(for characters: NSRange, in container: NSTextContainer) -> CGFloat {
        guard let shapes = view?.content?.diagrams else { return 0 }
        for shape in shapes where NSLocationInRange(NSMaxRange(shape.range) - 1, characters) {
            guard let file = file(shape.destination) else { return 0 }
            let size = size(file, in: container)
            let gaps = gaps(file, width: size.width)
            let caption: CGFloat
            if case .none = file { caption = 0 } else { caption = shape.caption == nil ? 0 : Theme.lineHeight }
            return max(0, gaps.above + size.height.rounded(.up) + caption + gaps.below)
        }
        return 0
    }

    /// Where a drawing is, in the view's coordinates, once its line is laid out.
    private func rect(_ shape: DiagramShape, _ file: File) -> NSRect? {
        guard let view, let layout = view.layoutManager, let container = view.textContainer,
              let length = view.textStorage?.length, NSMaxRange(shape.range) <= length, shape.range.length > 0 else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(shape.range) - 1)
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        guard used.height > 0 else { return nil }
        let origin = view.textContainerOrigin
        let left = ConflictBoxes.columnLeft(container), column = ConflictBoxes.columnWidth(container)
        let size = size(file, in: container)
        // Wider than the column: as much on its left as on its right, inside the window.
        let x = size.width <= column ? left : max(left - (size.width - column) / 2, container.lineFragmentPadding)
        return NSRect(x: origin.x + x, y: origin.y + used.maxY + gaps(file, width: size.width).above, width: size.width, height: size.height)
    }

    /// Where each drawing is whose line is laid out within `rect`. Lays out nothing more.
    package func rects(in rect: NSRect) -> [(shape: DiagramShape, rect: NSRect, label: String?)] {
        found(in: rect).map { ($0.shape, $0.rect, $0.file.label(for: $0.shape)) }
    }

    private func found(in rect: NSRect) -> [(shape: DiagramShape, file: File, rect: NSRect, labelRect: NSRect)] {
        guard let view, source != nil, let shapes = view.content?.diagrams, !shapes.isEmpty,
              let layout = view.layoutManager, let container = view.textContainer else { return [] }
        let origin = view.textContainerOrigin
        // Whole lines: the line of a drawing reaches down to the drawing's bottom.
        let lines = NSRect(x: 0, y: rect.minY - origin.y, width: container.size.width, height: rect.height)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: lines, in: container)
        guard glyphs.length > 0 else { return [] }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return shapes.compactMap { shape in
            guard NSIntersectionRange(shape.range, characters).length > 0, let file = file(shape.destination),
                  let place = self.rect(shape, file) else { return nil }
            var label = NSRect.zero
            if case .none = file {
                label = place
            } else if shape.caption != nil {
                label = NSRect(x: place.minX, y: place.maxY, width: max(place.width, ConflictBoxes.columnWidth(container)),
                               height: Theme.lineHeight)
            }
            guard place.intersects(rect) || label.intersects(rect) else { return nil }
            return (shape, file, place, label)
        }
    }

    /// The drawing under a point of the view.
    func shape(at point: NSPoint) -> DiagramShape? {
        found(in: NSRect(x: point.x, y: point.y, width: 1, height: 1)).first { found in
            if case .none = found.file { return false }
            return found.rect.contains(point)
        }?.shape
    }

    // MARK: Drawing

    func draw(in dirty: NSRect) {
        guard let view, let context = NSGraphicsContext.current?.cgContext else { return }
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for (shape, file, rect, labelRect) in found(in: dirty) {
            switch file {
            case .drawing(let drawing):
                context.saveGState()
                context.clip(to: dirty)
                drawing.draw(in: rect, context: context, dark: dark)
                context.restoreGState()
            case .picture(let image):
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: view.isFlipped, hints: nil)
            case .none:
                break
            }
            if let label = file.label(for: shape) {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                (label as NSString).draw(in: labelRect, withAttributes: [.font: NSFont.systemFont(ofSize: Theme.scaled(11)),
                                                                        .foregroundColor: NSColor.tertiaryLabelColor,
                                                                        .paragraphStyle: paragraph])
            }
        }
    }
}

#endif
