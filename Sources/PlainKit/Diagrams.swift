#if canImport(UIKit)
import UIKit
import AVFoundation
#else
import AppKit
#endif
import ImageIO
import UniformTypeIdentifiers

/// What the host found of the file an embed names. See `PlainEditorView.onEmbed`.
public enum EmbedFile {
    case data(Data)
    /// No file there, not yet at least.
    case missing
    /// A file the app may not read.
    case denied
    /// Something there that cannot be read: a folder, a pipe, a read that failed.
    case unreadable
    /// More bytes than a preview is made from. They were not read.
    case tooLarge(bytes: Int)
    /// A movie, as the file it is played from: checked to be a file the app may read, and not read.
    case movie(URL)
#if canImport(UIKit)
    /// On its way from where the host gets it: nothing shows yet, and no room is taken.
    case pending
    /// Not shown on this iPhone: the words that say why, in a block. `action` names what a tap on
    /// the block offers, given to `PlainPhoneEditor.onEmbedAction`. `awaited` when it may still come.
    case unavailable(reason: String, action: String? = nil, awaited: Bool = false)
    /// A movie the host loads itself, piece by piece: the asset it plays from, and what tells one
    /// version of its file from another.
    case stream(AVURLAsset, version: String)
#endif
}

#if canImport(UIKit)
package typealias EmbedImage = UIImage
extension UIImage {
    /// `size` is what it measures in the text, whatever pixels it was decoded with.
    static func embed(_ image: CGImage, size: CGSize) -> UIImage {
        UIImage(cgImage: image, scale: size.width > 0 ? CGFloat(image.width) / size.width : 1, orientation: .up)
    }
    func drawEmbed(in rect: CGRect) { draw(in: rect) }
}
#else
package typealias EmbedImage = NSImage
extension NSImage {
    static func embed(_ image: CGImage, size: CGSize) -> NSImage { NSImage(cgImage: image, size: size) }
    /// In a flipped view.
    func drawEmbed(in rect: NSRect) { draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
}
#endif

/// The embeds of one view: local pictures, drawings and movies, each alone on its line, drawn in
/// room the layout leaves under that line. One kind of thing whatever the file: the same room,
/// caption, Open action, and the same block when there is no preview. The host reads the files.
/// A movie shows its first frame and one Play, which swaps in the Mac's own player: see Movies.swift.
package final class Diagrams {
    /// The kinds of file shown.
    package enum Kind {
        case drawing, picture, movie

        var plural: String { self == .drawing ? "drawings" : self == .movie ? "videos" : "pictures" }
        var symbol: String { self == .drawing ? "scribble.variable" : self == .movie ? "film" : "photo" }
    }

    /// Why a file has no preview, said in a block in its place.
    package struct Failure: Equatable {
        package enum Why { case missing, unreadable, tooLarge }
        package var why: Why
        /// Said under the file's name.
        package var reason: String
        /// On the phone, what a tap on the block offers. See `EmbedFile.unavailable`.
        package var action: String? = nil
    }

    /// What is known of one file, read once until the host says the files changed.
    fileprivate enum File {
        case drawing(ExcalidrawDrawing)
        case picture(EmbedImage)
        /// Its poster may still be on its way: until then it takes no room.
        case movie(Movie)
        case none(Failure)
        /// On its way to the phone: no room yet.
        case waiting

        var failure: Failure? {
            if case .none(let failure) = self { return failure }
            return nil
        }
    }

    /// An embed whose line is laid out, in the view's coordinates. One calculation for the room it
    /// takes, what is drawn and what a click lands on.
    package struct Place {
        package var shape: DiagramShape
        /// The picture or drawing, or the block that says why there is none.
        package var rect: NSRect
        /// The caption's rows under it. Zero without one.
        package var caption = NSRect.zero
        /// Why there is no preview.
        package var reason: String?
        /// What Open is called: "Open in Preview". Nil when nothing opens the file.
        package var open: String?
        /// The Open pill, shown while the pointer is on the picture. Nil for a block, and when the
        /// source shown on the row above reaches under it.
        package var pill: NSRect?
        /// The Open button of a block.
        package var button: NSRect?
        /// The Play disc of a movie at rest. Nil while it plays.
        package var play: NSRect?
        /// What is shown of a movie: its poster, its size, how long it is.
        package var movie: Movie.Shown? {
            if case .movie(let movie) = file { return movie.shown }
            return nil
        }
        /// What is said under the picture, or in its place.
        package var label: String? { reason ?? shape.caption }
        /// True for the block that stands for a file with no preview.
        package var isBlock: Bool { block != nil }
        package var drawing: ExcalidrawDrawing? {
            if case .drawing(let drawing) = file { return drawing }
            return nil
        }
        package var picture: EmbedImage? {
            if case .picture(let image) = file { return image }
            return nil
        }
        fileprivate var file: File
        fileprivate var block: Block?
    }

    /// The parts of a block, from its own top left corner.
    fileprivate struct Block {
        var size: CGSize
        var glyph: NSRect
        var name: NSRect
        var reason: NSRect
        var button: NSRect?
        var open: String?
    }

    /// What a click lands on.
    package enum Hit: Equatable {
        case media(DiagramShape)
        /// The pill, or the button of a block.
        case open(DiagramShape)
        /// The Play disc of a movie.
        case play(DiagramShape)
        case caption(DiagramShape)
        case block(DiagramShape)
    }

    weak var view: EditorTextView?
    /// The bytes of the file a destination names. See `PlainEditorView.onDiagram`.
    var source: ((String) -> Data?)?
    /// The same, with the reason when there are none: asked first. See `PlainEditorView.onEmbed`.
    var lookup: ((String) -> EmbedFile)?
    /// What opening a file is called. See `PlainEditorView.onEmbedOpenTitle`.
    var openTitle: ((String) -> String?)?
    private var hasSource: Bool { source != nil || lookup != nil }
    private var files: [String: File] = [:]
    private var titles: [String: String?] = [:]
    /// The previews as they were before a reload, while it reads the files again, and the ones
    /// still shown for a file that could not be read, with when that began.
    private var last: [String: (file: File, since: Date?)] = [:]
    private var held: [String: (file: File, since: Date)] = [:]
    private var checkAgain: DispatchWorkItem?
    /// Counts each time what is shown of a file may have changed: a view that draws one draws it again.
    package private(set) var generation = 0
    /// How long the last good preview of a file that cannot be read stays: a file being written is
    /// read half done, and whole a moment later.
    package static var holdSeconds: TimeInterval = 1
    /// The embed the pointer is on, by where it starts, and where its pill was drawn.
    package private(set) var hovered: Int?
    private var hoveredPill: NSRect?
#if os(macOS)
    /// The movie that plays, in the Mac's own player over its poster: one at most. See Movies.swift.
    package var playback: MoviePlayback?
#endif
    private var placeQueued = false

    /// Under a picture or the block in its place.
    private static let gapBelow: CGFloat = 12
    /// A text of Excalidraw's medium size is drawn a little larger than the text around it.
    private static let naturalScale: CGFloat = 0.75
    private static let tallest: CGFloat = 4000

    init(view: EditorTextView) {
        self.view = view
    }

#if os(macOS)
    private static let imageTypes = Set(NSImage.imageTypes)
    private static let imageExtensions = Set(imageTypes.compactMap { UTType($0)?.preferredFilenameExtension })
        .union(["jpg", "tif", "png", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "pdf"])
    static let device = "Mac"
#else
    /// What the phone draws, the same list its Mac serves (`BridgeFiles.assetExtensions`), and SVG,
    /// which it says it does not draw.
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "pdf", "svg"]
    static let device = "iPhone"
#endif
    /// The movies shown: what a screen or a phone records.
    package static let movieExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// Only local paths, and only types the Mac draws or plays.
    package static func fileExtension(_ destination: String) -> String? {
        guard let url = URL(string: destination), url.scheme == nil || url.isFileURL,
              url.host() == nil || (url.isFileURL && url.host()?.lowercased() == "localhost") else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "excalidraw" || movieExtensions.contains(ext) || imageExtensions.contains(ext) { return ext }
#if os(macOS)
        if let type = UTType(filenameExtension: ext), imageTypes.contains(type.identifier) { return ext }
#endif
        return nil
    }

    package static func kind(of destination: String) -> Kind? {
        fileExtension(destination).map { $0 == "excalidraw" ? .drawing : movieExtensions.contains($0) ? .movie : .picture }
    }

    private func file(_ destination: String) -> File? {
        guard hasSource else { return nil }
        if let known = files[destination] { return known }
        var file = read(destination)
        // A file being written is read half done: its last preview stays until it can be read, or
        // a moment has passed.
        if file.failure?.why == .unreadable, let good = last[destination] {
            file = good.file
            held[destination] = (good.file, good.since ?? Date())
            if checkAgain == nil {
                let work = DispatchWorkItem { [weak self] in self?.reload() }
                checkAgain = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdSeconds + 0.05, execute: work)
            }
        }
        files[destination] = file
        return file
    }

    private func read(_ destination: String) -> File {
        guard let kind = Self.kind(of: destination), let ext = Self.fileExtension(destination) else {
            return .none(Self.failure(.missing, destination))
        }
#if canImport(UIKit)
        // iOS has no decoder for it: said without asking for the file.
        if ext == "svg" { return .none(Failure(why: .unreadable, reason: "SVG pictures show on the Mac only.")) }
#endif
        let found: EmbedFile = lookup?(destination) ?? source?(destination).map { .data($0) } ?? .missing
        switch found {
#if canImport(UIKit)
        case .pending: return .waiting
        case .unavailable(let reason, let action, let awaited):
            return .none(Failure(why: awaited ? .missing : .unreadable, reason: reason, action: action))
        case .stream(let asset, let version):
            guard kind == .movie else { return .none(Failure(why: .unreadable, reason: "Can't be read.")) }
            return .movie(movie(streamed: asset, version: Movie.Version(tag: version), destination))
#endif
        case .missing: return .none(Self.failure(.missing, destination))
        case .denied: return .none(Failure(why: .unreadable, reason: "Can't be read: Plain has no access to this file."))
        case .unreadable: return .none(Failure(why: .unreadable, reason: "Can't be read."))
        case .tooLarge(let bytes): return .none(Self.tooLarge(Self.megabytes(bytes), kind))
        case .movie(let url):
            guard kind == .movie else { return .none(Failure(why: .unreadable, reason: "Can't be read.")) }
            return .movie(movie(at: url, destination))
        case .data(let data):
            // A movie is played from its file: a host that only gives bytes has none to play.
            guard kind != .movie else { return .none(Failure(why: .unreadable, reason: "Can't be read as a video.")) }
            // A host that only gives bytes stops reading one byte past the most a preview is made from.
            guard data.count <= ExcalidrawDrawing.maxBytes else { return .none(Self.tooLarge("More than \(Self.megabytes(ExcalidrawDrawing.maxBytes))", kind)) }
            guard kind == .drawing else { return Self.picture(data, destination: destination, ext: ext, most: mostPixels) }
            do { return .drawing(try ExcalidrawDrawing(data)) } catch {
                let reason = (error as? ExcalidrawDrawing.Unreadable)?.reason
                if reason == "is too large to draw" { return .none(Failure(why: .tooLarge, reason: "Too much to draw for a preview.")) }
                return .none(Failure(why: .unreadable, reason: reason.map { "Can't be read: it \($0)." } ?? "Can't be read."))
            }
        }
    }

    /// The movie of a file. The one already known when the file is the same, so its poster is not
    /// made again and it goes on playing; else a new one, which shows the last poster of that file
    /// until its own is made.
    private func movie(at url: URL, _ destination: String) -> Movie {
        let version = Movie.Version(url)
        var old: Movie?
        if case .movie(let known)? = last[destination]?.file, known.url == url { old = known }
        if let old, version != nil, old.version == version { return old }
        let movie = Movie(url: url, version: version, shown: old?.shown)
        movie.load { [weak self] failure in self?.loaded(movie, failure) }
        return movie
    }

#if canImport(UIKit)
    /// The same for a movie its host loads: the one known while the host says its file is the same.
    private func movie(streamed asset: AVURLAsset, version: Movie.Version, _ destination: String) -> Movie {
        var old: Movie?
        if case .movie(let known)? = last[destination]?.file { old = known }
        if let old, old.version == version { return old }
        let movie = Movie(asset: asset, version: version, shown: old?.shown)
        movie.load { [weak self] failure in self?.loaded(movie, failure) }
        return movie
    }

    /// The most pixels the longer side of a picture as wide as the column is decoded with: a phone
    /// holds every picture of a note, each no finer than its screen shows.
    private var mostPixels: (Int, Int) -> Int {
        let scale = view.map { $0.traitCollection.displayScale } ?? 0
        let column = Double(max(view?.lineWidth ?? 0, 350) * (scale > 0 ? scale : 3))
        return { width, height in min(4096, Int((column * max(1, Double(height) / Double(width))).rounded(.up))) }
    }
#else
    private var mostPixels: (Int, Int) -> Int { { _, _ in Int(Self.tallest) * 2 } }
#endif

    /// A movie's poster is made, or it cannot be: its lines are laid out again, the text in view
    /// staying where it is. One made for a file since renamed, deleted or replaced is dropped: that
    /// movie is no longer the one of any embed.
    private func loaded(_ movie: Movie, _ failure: Failure?) {
        let destinations = files.compactMap { destination, file -> String? in
            if case .movie(let known) = file, known === movie { return destination }
            return nil
        }
        guard !destinations.isEmpty, let shapes = view?.embedText?.diagrams else { return }
        generation += 1
        if let failure { destinations.forEach { files[$0] = .none(failure) } }
        layOutAgain(shapes.filter { destinations.contains($0.destination) }, keepingInView: shapes)
    }

    /// The movie an embed shows now, if its file is one.
    func movie(_ destination: String) -> Movie? {
        if case .movie(let movie)? = files[destination] { return movie }
        return nil
    }

    /// True while the poster of a movie is on its way.
    package var isLoading: Bool {
        files.values.contains { file in
            if case .movie(let movie) = file { return movie.isLoading }
            return false
        }
    }

    private static func failure(_ why: Failure.Why, _ destination: String) -> Failure {
        // Only a path written from the note's own folder is "next to" it.
        let trimmed = destination.trimmingCharacters(in: .whitespaces)
        let near = !trimmed.hasPrefix("/") && !trimmed.hasPrefix("~") && URL(string: trimmed)?.scheme == nil
#if os(macOS)
        return Failure(why: why, reason: "Not found\(near ? " next to this note" : ""). Click to fix the path; it appears as soon as the file does.")
#else
        return Failure(why: why, reason: "Not found\(near ? " next to this note" : "").")
#endif
    }

    /// "38 MB", "20.1 MB": rounded up, so one byte too many does not read as the limit itself.
    private static func megabytes(_ bytes: Int) -> String {
        let tenths = (Double(bytes) / 100_000).rounded(.up)
        return tenths.truncatingRemainder(dividingBy: 10) == 0 || tenths >= 1000 ? "\(Int((tenths / 10).rounded())) MB" : "\(tenths / 10) MB"
    }

    private static func tooLarge(_ size: String, _ kind: Kind) -> Failure {
        Failure(why: .tooLarge, reason: "\(size). Plain previews \(kind.plural) up to \(megabytes(ExcalidrawDrawing.maxBytes)).")
    }

    static func name(_ destination: String) -> String {
        let name = URL(string: destination)?.lastPathComponent ?? destination
        return name.removingPercentEncoding ?? name
    }

    private static func picture(_ data: Data, destination: String, ext: String, most: (Int, Int) -> Int) -> File {
        let name = name(destination)
        let broken = File.none(Failure(why: .unreadable, reason: "Can't be read as a picture."))
        func tooLarge(_ width: Int, _ height: Int) -> File {
            .none(Failure(why: .tooLarge, reason: "\(width) × \(height) pixels. Plain previews pictures up to \(ExcalidrawDrawing.maxPixels / 1_000_000) million pixels."))
        }
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap { CGImageSourceGetType($0) } as String?
        if let source, let type, type != UTType.pdf.identifier {
            // Count pixels before decoding. Take only the first frame and honor its orientation.
            guard let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = header[kCGImagePropertyPixelWidth] as? Int, let height = header[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { return broken }
            guard width <= ExcalidrawDrawing.maxPixels / height else { return tooLarge(width, height) }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), most(width, height))]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return broken }
            let turned = (5...8).contains(header[kCGImagePropertyOrientation] as? Int ?? 1)
            let scale: CGFloat = (name as NSString).deletingPathExtension.hasSuffix("@2x") ? 2 : 1
            let size = CGSize(width: CGFloat(turned ? height : width) / scale, height: CGFloat(turned ? width : height) / scale)
            return .picture(EmbedImage.embed(image, size: size))
        }
#if canImport(UIKit)
        // The first page of a PDF, on white, as sharp as the column shows it.
        guard type == UTType.pdf.identifier, let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return broken }
        let box = page.getBoxRect(.cropBox)
        let turned = page.rotationAngle % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width >= 1, size.height >= 1 else { return broken }
        guard size.width * size.height <= CGFloat(ExcalidrawDrawing.maxPixels) else { return tooLarge(Int(size.width), Int(size.height)) }
        let scale = CGFloat(most(Int(size.width), Int(size.height))) / max(size.width, size.height)
        let pixels = CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: pixels))
            let context = renderer.cgContext
            context.translateBy(x: 0, y: pixels.height)
            context.scaleBy(x: scale, y: -scale)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
        guard let cgImage = drawn.cgImage else { return broken }
        return .picture(EmbedImage.embed(cgImage, size: size))
#else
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
        guard size.width * size.height <= CGFloat(ExcalidrawDrawing.maxPixels) else { return tooLarge(Int(size.width), Int(size.height)) }
        return .picture(image)
#endif
    }

    /// The files changed, or where they are: each is asked for again. The text in view stays where it is.
    func reload() {
        guard let view else { return }
        generation += 1
        checkAgain?.cancel()
        checkAgain = nil
        // A preview is held for a moment, however many times its file is read in it: one that
        // stays unreadable says so.
        var good: [String: (file: File, since: Date?)] = [:]
        for (destination, file) in files where file.failure == nil {
            if let kept = held[destination] {
                if Date().timeIntervalSince(kept.since) < Self.holdSeconds { good[destination] = (kept.file, kept.since) }
            } else {
                good[destination] = (file, nil)
            }
        }
        // Not one the text names no more: its file is not read again.
        files = [:]
        titles = [:]
        held = [:]
        guard let shapes = view.embedText?.diagrams, !shapes.isEmpty else { return stopPlayback() }
        // Read now, while the last previews are at hand: the one of a file that cannot be read stays.
        last = good
        for shape in shapes { _ = file(shape.destination) }
        last = [:]
        layOutAgain(shapes, keepingInView: shapes)
    }

#if canImport(UIKit)
    /// The host says these files changed, or came: each is asked for again, alone. The text in view
    /// stays where it is.
    func reload(_ destinations: Set<String>) {
        guard let shapes = view?.embedText?.diagrams else { return }
        generation += 1
        let changed = shapes.filter { destinations.contains($0.destination) }
        // A movie whose file is the same stays the one it is.
        for destination in destinations {
            if let file = files[destination], file.failure == nil { last[destination] = (file, nil) }
            files[destination] = nil
        }
        for shape in changed { _ = file(shape.destination) }
        last = [:]
        layOutAgain(changed, keepingInView: shapes)
    }

    /// The lines of these embeds are laid out again, and the text in view stays where it is.
    private func layOutAgain(_ changed: [DiagramShape], keepingInView shapes: [DiagramShape]) {
        guard let view else { return }
        view.keepingTop { layOutAgain(changed) }
    }

    func stopPlayback() {}
    func placePlayback() { view?.embedsMoved() }
    func plays(_ shape: DiagramShape) -> Bool { false }
#else
    /// The lines of these embeds are laid out again, and the text in view stays where it is.
    private func layOutAgain(_ changed: [DiagramShape], keepingInView shapes: [DiagramShape]) {
        guard let view else { return }
        let marks = view.changeMarks ?? ChangeMarks(view: view)
        let top = view.window == nil ? nil : textBelow(marks.topOfWindow(), shapes) ?? marks.topOfWindow()
        layOutAgain(changed)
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
#endif

    /// The lines of these drawings are laid out again.
    func layOutAgain(_ shapes: [DiagramShape]) {
        guard let view, let layout = view.embedLayout, let storage = view.embedStorage, storage.length > 0 else { return }
        let text = storage.string as NSString
        for shape in shapes {
            let line = text.lineRange(for: NSRange(location: min(shape.range.location, text.length - 1), length: 0))
            // The glyphs too: its image shows or not with its drawing.
            layout.invalidateGlyphs(forCharacterRange: line, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: line, actualCharacterRange: nil)
        }
        view.needsDisplay = true
        placePlayback()
    }

    // MARK: Layout

    /// Hide the source of an embed until its line is revealed: only its picture shows, or the block
    /// that says why there is none. The line keeps its height.
    package func hidden(in characters: NSRange, revealed: NSRange?) -> [NSRange] {
        guard let shapes = view?.embedText?.diagrams else { return [] }
        return shapes.filter { shape in
            guard NSIntersectionRange(shape.range, characters).length > 0, file(shape.destination) != nil else { return false }
            return revealed.map { NSIntersectionRange($0, shape.range).length == 0 } ?? true
        }.map(\.range)
    }

    /// How far under its line a drawing starts, and how much room follows it: its own margin goes over
    /// the line, so what is drawn has one line of room above and below.
    private func gaps(_ file: File, width: CGFloat) -> (above: CGFloat, below: CGFloat) {
        // A block's edge keeps off its source, when that shows on the row above.
        if file.failure != nil { return (4, Self.gapBelow) }
        guard case .drawing(let drawing) = file else { return (0, Self.gapBelow) }
        guard !drawing.hasBackground else { return (0, Theme.lineHeight) }
        let margin = (ExcalidrawDrawing.margin * width / drawing.bounds.width).rounded(.down)
        return (-margin, Theme.lineHeight - margin)
    }

    /// Natural size, smaller to fit the text column. A block is as wide as the column.
    private func size(_ file: File, block: Block?, in container: NSTextContainer) -> CGSize {
        let natural: CGSize, naturalScale: CGFloat
        switch file {
        case .drawing(let drawing):
            natural = drawing.bounds.size
            naturalScale = Self.naturalScale * Theme.fontSize / Theme.actualSize
        case .picture(let image):
            natural = image.size
            naturalScale = 1
        case .movie(let movie):
            guard let shown = movie.shown else { return .zero }
            natural = shown.size
            naturalScale = 1
        case .none:
            return block?.size ?? .zero
        case .waiting:
            return .zero
        }
        let width = Self.columnWidth(container)
        let scale = min(naturalScale, width / natural.width, Self.tallest / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    /// The room left under a drawn line that holds these characters, when an image ends on it.
    func room(for characters: NSRange, in container: NSTextContainer) -> CGFloat {
        guard let shapes = view?.embedText?.diagrams else { return 0 }
        for shape in shapes where NSLocationInRange(NSMaxRange(shape.range) - 1, characters) {
            guard let file = file(shape.destination) else { return 0 }
            let column = Self.columnWidth(container)
            let block = file.failure.map { self.block($0, shape.destination, width: column) }
            let size = size(file, block: block, in: container)
            // A movie whose poster is still on its way takes no room yet.
            guard size != .zero else { return 0 }
            let gaps = gaps(file, width: size.width)
            let caption = shape.caption.map { Self.captionHeight($0, width: column) } ?? 0
            return max(0, gaps.above + size.height.rounded(.up) + caption + gaps.below)
        }
        return 0
    }

    // MARK: Column

#if os(macOS)
    private static func columnWidth(_ container: NSTextContainer) -> CGFloat { ConflictBoxes.columnWidth(container) }
    private static func columnLeft(_ container: NSTextContainer) -> CGFloat { ConflictBoxes.columnLeft(container) }
    /// The sizes of the small texts, at the Mac's 13 pt.
    private static let captionSize: CGFloat = 11, reasonSize: CGFloat = 12
#else
    /// The phone's text is as wide as its container.
    private static func columnWidth(_ container: NSTextContainer) -> CGFloat { max(0, container.size.width - 2 * container.lineFragmentPadding) }
    private static func columnLeft(_ container: NSTextContainer) -> CGFloat { container.lineFragmentPadding }
    /// The sizes of the small texts, at the phone's 17 pt.
    private static let captionSize: CGFloat = 13, reasonSize: CGFloat = 14
#endif

    /// A soft shadow under what is filled next, in a flipped view.
    static func shadow(_ color: NSColor, down: CGFloat, blur: CGFloat) {
#if os(macOS)
        let under = NSShadow()
        under.shadowColor = color
        under.shadowOffset = NSSize(width: 0, height: -down)
        under.shadowBlurRadius = blur
        under.set()
#else
        UIGraphicsGetCurrentContext()?.setShadow(offset: CGSize(width: 0, height: down), blur: blur, color: color.cgColor)
#endif
    }

    // MARK: Caption

    private static func captionAttributes() -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: Theme.scaled(captionSize)), .foregroundColor: NSColor.tertiaryLabelColor]
    }

    private static func height(of text: String, width: CGFloat, _ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        ceil((text as NSString).boundingRect(with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil).height)
    }

    /// One row of caption takes one line of text, as before captions wrapped; each more row its own
    /// height. The rows sit at the bottom of that room: what a line has more than a row is between
    /// the picture and its caption.
    private static func captionHeight(_ caption: String, width: CGFloat) -> CGFloat {
        let attributes = captionAttributes()
        return Theme.lineHeight + max(0, height(of: caption, width: width, attributes) - height(of: "X", width: width, attributes))
    }

    private static func draw(caption: String, in rect: NSRect) {
        let attributes = captionAttributes()
        let above = max(0, Theme.lineHeight - height(of: "X", width: rect.width, attributes))
        (caption as NSString).draw(with: NSRect(x: rect.minX, y: rect.minY + above, width: rect.width, height: rect.height - above),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
    }

    // MARK: Block

#if os(macOS)
    private static let buttonHeight: CGFloat = 26
    private static var actionFont: NSFont { .systemFont(ofSize: 12, weight: .semibold) }
#else
    private static var buttonHeight: CGFloat { Theme.scaled(32) }
    private static var actionFont: NSFont { .systemFont(ofSize: Theme.scaled(15), weight: .semibold) }
#endif
    private static var reasonAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: Theme.scaled(reasonSize)), .foregroundColor: NSColor.secondaryLabelColor]
    }

    /// What opening this file is called, asked once of the host. Without the host's word, "Open" when links open.
    private func title(_ destination: String) -> String? {
#if os(macOS)
        if let known = titles[destination] { return known }
        let title: String?
        if let openTitle { title = openTitle(destination) } else { title = view?.openLink == nil ? nil : "Open" }
        titles[destination] = title
        return title
#else
        // A tap opens it full screen: no other app is named.
        return nil
#endif
    }

    /// A slim block as wide as the column: a glyph of the kind of file, its name, the reason under
    /// it, and for a file that is there an Open button, under the reason when the column is narrow.
    private func block(_ failure: Failure, _ destination: String, width: CGFloat) -> Block {
        let inset: CGFloat = 16, textLeft: CGFloat = 52, pad = Theme.scaled(15)
#if os(macOS)
        let open = failure.why == .missing ? nil : title(destination)
#else
        let open = failure.action
#endif
        var textWidth = max(40, width - textLeft - inset)
        var buttonSize: CGSize?
        var beside = false
        if let open {
            let size = CGSize(width: ceil((open as NSString).size(withAttributes: [.font: Self.actionFont]).width) + 22, height: Self.buttonHeight)
            buttonSize = size
            beside = textWidth - size.width - 12 >= 150
            if beside { textWidth -= size.width + 12 }
        }
        let reasonHeight = Self.height(of: failure.reason, width: textWidth, Self.reasonAttributes)
        let name = NSRect(x: textLeft, y: pad, width: textWidth, height: Theme.lineHeight)
        let reason = NSRect(x: textLeft, y: name.maxY + 1, width: textWidth, height: reasonHeight)
        var height = reason.maxY + pad
        var button: NSRect?
        if let buttonSize {
            if beside {
                button = NSRect(x: width - inset - buttonSize.width, y: ((height - buttonSize.height) / 2).rounded(), width: buttonSize.width, height: buttonSize.height)
            } else {
                button = NSRect(x: textLeft, y: reason.maxY + 8, width: buttonSize.width, height: buttonSize.height)
                height = reason.maxY + 8 + buttonSize.height + pad
            }
        }
        let glyph = NSRect(x: 18, y: ((pad + reason.maxY) / 2 - 10).rounded(), width: 20, height: 20)
        return Block(size: CGSize(width: width, height: height.rounded(.up)), glyph: glyph, name: name, reason: reason, button: button, open: open)
    }

#if os(macOS)
    // MARK: Pill

    private static let pillShortcut = "⌘↩"
    private static var shortcutFont: NSFont { .systemFont(ofSize: 12) }
    private static let pillIcon: CGFloat = 13

    /// The pill: an icon, "Open in Excalidraw", then its keys, dimmed.
    private static func pillSize(_ title: String) -> CGSize {
        let words = ceil((title as NSString).size(withAttributes: [.font: actionFont]).width)
        let keys = ceil((pillShortcut as NSString).size(withAttributes: [.font: shortcutFont]).width)
        return CGSize(width: 9 + pillIcon + 5 + words + 9 + keys + 9, height: buttonHeight)
    }
#endif

    // MARK: Places

    /// Where an embed is, in the view's coordinates, once its line is laid out.
    private func place(_ shape: DiagramShape, _ file: File) -> Place? {
        guard let view, let layout = view.embedLayout, let container = view.embedContainer,
              let length = view.embedStorage?.length, NSMaxRange(shape.range) <= length, shape.range.length > 0 else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(shape.range) - 1)
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        guard used.height > 0 else { return nil }
        let origin = view.embedOrigin
        let left = origin.x + Self.columnLeft(container), column = Self.columnWidth(container)
        let block = file.failure.map { self.block($0, shape.destination, width: column) }
        let size = size(file, block: block, in: container)
        guard size != .zero else { return nil }
        let rect = NSRect(x: left, y: origin.y + used.maxY + gaps(file, width: size.width).above, width: size.width, height: size.height)
        var place = Place(shape: shape, rect: rect, file: file, block: block)
        if case .movie = file, !plays(shape) { place.play = Movie.disc(in: rect) }
        if let caption = shape.caption {
            place.caption = NSRect(x: left, y: rect.maxY, width: column, height: Self.captionHeight(caption, width: column))
        }
        if let block {
            place.reason = file.failure?.reason
            place.open = block.open
            place.button = block.button?.offsetBy(dx: rect.minX, dy: rect.minY)
        }
#if os(macOS)
        if block == nil, let open = title(shape.destination) {
            place.open = open
            // In the row above the picture, at its right edge, never left of the column. Never over
            // its source: not when that is shown and reaches there, nor when it takes several rows,
            // the pill being a little taller than one.
            let size = Self.pillSize(open)
            let x = max(left, rect.maxX - size.width)
            var row = NSRange()
            _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &row, withoutAdditionalLayout: true)
            let oneRow = NSLocationInRange(layout.glyphIndexForCharacter(at: shape.range.location), row)
            let empty = used.width <= 2 * container.lineFragmentPadding + 1
            if oneRow, empty || origin.x + used.maxX <= x - 8 {
                place.pill = NSRect(x: x, y: origin.y + used.maxY - 3 - size.height, width: size.width, height: size.height)
            }
        }
#endif
        return place
    }

    /// Where an embed is now, when its line is laid out and its file has something to show.
    func place(of shape: DiagramShape) -> Place? {
        file(shape.destination).flatMap { place(shape, $0) }
    }

    /// Where each embed is whose line is laid out within `rect`. Lays out nothing more.
    package func rects(in rect: NSRect) -> [Place] {
        guard let view, hasSource, let shapes = view.embedText?.diagrams, !shapes.isEmpty,
              let layout = view.embedLayout, let container = view.embedContainer else { return [] }
        let origin = view.embedOrigin
        // Whole lines: the line of a drawing reaches down to the drawing's bottom. A pill starts
        // above its line: the lines just under the rectangle are looked at too.
        let reach = Self.buttonHeight + 8
        let lines = NSRect(x: 0, y: rect.minY - origin.y, width: container.size.width, height: rect.height + reach)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: lines, in: container)
        guard glyphs.length > 0 else { return [] }
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return shapes.compactMap { shape in
            guard NSIntersectionRange(shape.range, characters).length > 0, let file = file(shape.destination),
                  let place = self.place(shape, file) else { return nil }
            guard place.rect.intersects(rect) || place.caption.intersects(rect)
                    || place.pill?.insetBy(dx: -8, dy: -8).intersects(rect) == true else { return nil }
            return place
        }
    }

#if os(macOS)
    /// What is under a point of the view. The pill only while it shows.
    package func hit(at point: NSPoint) -> Hit? {
        for place in rects(in: NSRect(x: point.x, y: point.y, width: 1, height: 1)) {
            if place.button?.contains(point) == true { return .open(place.shape) }
            if place.block == nil, hovered == place.shape.range.location, place.pill?.contains(point) == true { return .open(place.shape) }
            if place.play?.contains(point) == true { return .play(place.shape) }
            if place.rect.contains(point) { return place.block == nil ? .media(place.shape) : .block(place.shape) }
            if place.caption.contains(point) { return .caption(place.shape) }
        }
        return nil
    }

    /// The picture or drawing under a point of the view.
    func shape(at point: NSPoint) -> DiagramShape? {
        if case .media(let shape) = hit(at: point) { return shape }
        return nil
    }

    /// The pointer is at a point of the view, or off the text: the Open pill shows while it is on a
    /// picture, and stays while it goes up onto the pill. Nothing moves. True on a picture, a pill
    /// or a button, where the pointer is an arrow.
    @discardableResult
    package func hover(at point: NSPoint?) -> Bool {
        var now: (at: Int, pill: NSRect?)?
        var onButton = false
        if let point {
            for place in rects(in: NSRect(x: point.x, y: point.y, width: 1, height: 1)) {
                if place.block != nil {
                    onButton = onButton || place.button?.contains(point) == true
                } else if place.rect.contains(point) {
                    now = (place.shape.range.location, place.pill)
                } else if hovered == place.shape.range.location, let pill = place.pill,
                          pill.union(NSRect(x: pill.minX, y: pill.maxY, width: pill.width, height: max(0, place.rect.minY - pill.maxY))).contains(point) {
                    now = (place.shape.range.location, pill)
                }
            }
        }
        if now?.at != hovered || now?.pill != hoveredPill {
            for pill in [hoveredPill, now?.pill] {
                if let pill { view?.setNeedsDisplay(pill.insetBy(dx: -8, dy: -8)) }
            }
            hovered = now?.at
            hoveredPill = now?.pill
        }
        return now != nil || onButton
    }

    // MARK: Drawing

    func draw(in dirty: NSRect) {
        guard let view, let context = NSGraphicsContext.current?.cgContext else { return }
        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for place in rects(in: dirty) {
            switch place.file {
            case .drawing(let drawing):
                context.saveGState()
                context.clip(to: dirty)
                drawing.draw(in: place.rect, context: context, dark: dark)
                context.restoreGState()
            case .picture(let image):
                image.draw(in: place.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: view.isFlipped, hints: nil)
            case .movie(let movie):
                if let shown = movie.shown { Movie.draw(shown, in: place.rect, disc: place.play) }
            case .none(let failure):
                if let block = place.block { draw(block, failure, place) }
            case .waiting: break
            }
            if let caption = place.shape.caption { Self.draw(caption: caption, in: place.caption) }
            if hovered == place.shape.range.location, let pill = place.pill, let open = place.open {
                Self.drawPill(open, in: pill)
            }
        }
        // The text above a movie that plays may have changed: its player follows its poster.
        if playback != nil, !placeQueued {
            placeQueued = true
            DispatchQueue.main.async { [weak self] in
                self?.placeQueued = false
                self?.placePlayback()
            }
        }
    }

    private static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }
#else
    /// What the phone shows of one embed, in the coordinates of its text view: the same drawing as
    /// the Mac's, in the embed's own view. See PhoneEmbeds.swift.
    func draw(_ place: Place, context: CGContext, dark: Bool) {
        switch place.file {
        case .drawing(let drawing): drawing.draw(in: place.rect, context: context, dark: dark)
        case .picture(let image): image.drawEmbed(in: place.rect)
        case .movie(let movie):
            if let shown = movie.shown { Movie.draw(shown, in: place.rect, disc: place.play) }
        case .none(let failure):
            if let block = place.block { draw(block, failure, place) }
        case .waiting: break
        }
        if let caption = place.shape.caption { Self.draw(caption: caption, in: place.caption) }
    }

    private static func symbol(_ name: String, size: CGFloat, color: UIColor) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
#endif

    private static func draw(_ image: EmbedImage?, centeredIn rect: NSRect) {
        guard let image else { return }
        let size = image.size
        image.drawEmbed(in: NSRect(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded(), width: size.width, height: size.height))
    }

    /// A very light fill and a hairline, dashed while the file is awaited: it may still come.
    private func draw(_ block: Block, _ failure: Failure, _ place: Place) {
        let rect = place.rect
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.03).setFill()
        edge.fill()
        NSColor.separatorColor.setStroke()
        edge.lineWidth = 1
        if failure.why == .missing { edge.setLineDash([4, 3], count: 2, phase: 0) }
        edge.stroke()
        let kind = Self.kind(of: place.shape.destination) ?? .picture
        Self.draw(Self.symbol(kind.symbol, size: 16, color: .secondaryLabelColor), centeredIn: block.glyph.offsetBy(dx: rect.minX, dy: rect.minY))
        let cut = NSMutableParagraphStyle()
        cut.lineBreakMode = .byTruncatingMiddle
        let name = Self.name(place.shape.destination) as NSString
        let nameSize = name.size(withAttributes: [.font: Theme.font])
        let nameRect = block.name.offsetBy(dx: rect.minX, dy: rect.minY)
        name.draw(in: NSRect(x: nameRect.minX, y: nameRect.minY + ((nameRect.height - nameSize.height) / 2).rounded(), width: nameRect.width, height: nameSize.height),
                  withAttributes: [.font: Theme.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: cut])
        (failure.reason as NSString).draw(with: block.reason.offsetBy(dx: rect.minX, dy: rect.minY),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: Self.reasonAttributes, context: nil)
        if let button = place.button, let open = block.open {
            Self.drawCard(button, shadow: false)
            let size = (open as NSString).size(withAttributes: [.font: Self.actionFont])
            (open as NSString).draw(at: NSPoint(x: (button.midX - size.width / 2).rounded(), y: (button.midY - size.height / 2).rounded()),
                                    withAttributes: [.font: Self.actionFont, .foregroundColor: Self.actionColor])
        }
    }

    /// The surface of the pill and of a block's button: the page's own card, a hairline, 8 pt corners.
    private static func drawCard(_ rect: NSRect, shadow: Bool) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        if shadow { Self.shadow(NSColor.black.withAlphaComponent(0.14), down: 1, blur: 4) }
        cardFill.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        cardEdge.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

#if os(macOS)
    private static var cardFill: NSColor { Theme.conflictBoxFill }
    private static var cardEdge: NSColor { Theme.conflictBoxEdge }
    private static var actionColor: NSColor { .labelColor }

    private static func drawPill(_ title: String, in rect: NSRect) {
        drawCard(rect, shadow: true)
        draw(symbol("arrow.up.forward.square", size: 12, color: .labelColor),
             centeredIn: NSRect(x: rect.minX + 9, y: rect.minY, width: pillIcon, height: rect.height))
        let words = (title as NSString).size(withAttributes: [.font: actionFont])
        let wordsAt = NSPoint(x: rect.minX + 9 + pillIcon + 5, y: (rect.midY - words.height / 2).rounded())
        (title as NSString).draw(at: wordsAt, withAttributes: [.font: actionFont, .foregroundColor: NSColor.labelColor])
        let keys = (pillShortcut as NSString).size(withAttributes: [.font: shortcutFont])
        (pillShortcut as NSString).draw(at: NSPoint(x: rect.maxX - 9 - ceil(keys.width), y: (rect.midY - keys.height / 2).rounded()),
                                        withAttributes: [.font: shortcutFont, .foregroundColor: NSColor.tertiaryLabelColor])
    }
#else
    /// The page itself, a hairline, and the tint a control has on the phone.
    private static var cardFill: UIColor { .textBackgroundColor }
    private static var cardEdge: UIColor { .separator }
    private static var actionColor: UIColor { .tintColor }
#endif
}

#if os(macOS)
extension EditorTextView {
    /// The parts of the view an embed is placed with, typed the same on the Mac and on the phone.
    var embedText: TextContent? { content }
    var embedLayout: NSLayoutManager? { layoutManager }
    var embedContainer: NSTextContainer? { textContainer }
    var embedStorage: NSTextStorage? { textStorage }
    var embedOrigin: NSPoint { textContainerOrigin }
}
#endif
