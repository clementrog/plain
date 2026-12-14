#if os(macOS)
import AppKit
import UniformTypeIdentifiers

/// The kinds of file Plain shows on their own line: a picture, a movie, an Excalidraw drawing.
public enum MediaKind: Sendable, CaseIterable {
    case picture, movie, drawing

    /// The kind of a file, from its extension, as the text would show it. Nil for any other file.
    public static func of(_ file: URL) -> MediaKind? {
        let ext = file.pathExtension
        guard !ext.isEmpty, ext.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        switch Diagrams.kind(of: "file." + ext) {
        case .picture?: return .picture
        case .movie?: return .movie
        case .drawing?: return .drawing
        case nil: return nil
        }
    }

    /// What a file chooser for this kind lists.
    public var contentTypes: [UTType] {
        switch self {
        case .picture: return [.image, .pdf]
        case .movie: return Diagrams.movieExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        case .drawing: return [UTType(filenameExtension: "excalidraw") ?? .json]
        }
    }
}

/// What the text view asks its host for, to put pictures, movies or drawings in the text: the
/// host owns the files, where they go, and the file chooser.
public enum MediaRequest: Sendable {
    /// The `/` menu or Format > Insert Picture, Movie or Drawing…: pick a file of this kind, or of
    /// any of the three.
    case choose(MediaKind?)
    /// Files dropped on the text or pasted, in order, each a picture, a movie or a drawing.
    case files([URL])
    /// A picture pasted with no text: its PNG bytes, to save as a file.
    case picture(Data)
}

/// Where the embeds of one request go once the host has their files: the place chosen when it was
/// made, moved along by the edits made in the meantime. Filled once, or dropped.
@MainActor
public final class MediaPlace {
    /// What the embeds take the place of: the `/` and what was typed after it, or nothing.
    var range: NSRange
    /// What `range` held when the request was made. When it holds something else now, it stays.
    let typed: String
    private var length: Int
    private weak var view: EditorTextView?

    init(view: EditorTextView, range: NSRange) {
        self.view = view
        self.range = range
        typed = (view.string as NSString).substring(with: range)
        length = (view.string as NSString).length
    }

    /// Puts one embed line for each file in the text, `![alt](path)`, in order, at the place, as
    /// one undo step of the user's own, as typing. `path` is the file's from the note's folder,
    /// `shots/a b.png`: it is written so that Plain reads it back as that file (`Media.destination`).
    /// False when the view is gone or cannot take it.
    @discardableResult
    public func fill(_ files: [(alt: String, path: String)]) -> Bool {
        defer { drop() }
        guard let view, view.isEditable, !view.hasMarkedText(), !files.isEmpty else { return false }
        let lines = files.map { Media.line(alt: $0.alt, destination: Media.destination($0.path)) }
        guard let change = Media.change(lines, replacing: range, typed: typed, in: view.string as NSString, force: true) else { return false }
        view.window?.makeFirstResponder(view)
        view.apply(change)
        return true
    }

    /// Nothing goes in: the place is forgotten.
    public func drop() {
        view?.mediaPlaces.removeAll { $0 === self }
        view = nil
    }

    /// The text changed: an edit before the place moves it, one across it leaves an empty place
    /// at the edit's end. As `Slash.edited`.
    func edited(_ edited: NSRange, newLength: Int) {
        let delta = newLength - length
        length = newLength
        let replaced = edited.length - delta
        guard replaced >= 0 else { return }
        let start = edited.location, end = edited.location + replaced
        if end <= range.location {
            range.location += delta
        } else if start >= NSMaxRange(range), range.length > 0 || start > range.location {
            return
        } else {
            range = NSRange(location: NSMaxRange(edited), length: 0)
        }
    }
}

/// The text side of adding a picture, a movie or a drawing: the line written for each, and where.
/// Pure, but for the views that hold it.
package enum Media {
    /// `![alt](destination)`. The alt is the file's name without its extension, its brackets and
    /// backslashes escaped; a line break in it is a blank.
    package static func line(alt: String, destination: String) -> String {
        var escaped = ""
        for character in alt {
            if character.isNewline { escaped.append(" "); continue }
            if character == "\\" || character == "[" || character == "]" { escaped.append("\\") }
            escaped.append(character)
        }
        return "![\(escaped)](\(destination))"
    }

    /// A path from the note's folder, `shots/my shot.png`, as an embed's destination that Plain
    /// reads back as that file: each part percent-encoded but for letters, digits, `-._~!$'*+,;=@`
    /// and any other letter outside ASCII. So a blank, `(`, `)`, `#`, `?`, `%`, `:`, `&` and `<`
    /// are encoded, and `é` stays `é`.
    package static func destination(_ relative: String) -> String {
        let plain = CharacterSet(charactersIn: "-._~!$'*+,;=@")
        var out = ""
        for scalar in relative.unicodeScalars {
            let keep = scalar == "/"
                || (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || plain.contains(scalar)))
                || (!scalar.isASCII && !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && !CharacterSet.controlCharacters.contains(scalar) && !CharacterSet.illegalCharacters.contains(scalar))
            if keep {
                out.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            }
        }
        return out
    }

    /// The change that puts `lines`, each an embed, at `range` of `text`: on the line of `range`
    /// when nothing else is on it but blanks, quote or list markers, else on their own lines after
    /// it. `range`, the `/` and what was typed after it, goes when it still holds `typed`. A blank
    /// line goes before or after them only when the text around would otherwise take them in (a
    /// list, a quote, a table, a heading underline): each must be what Plain shows as an embed,
    /// as the styler reads it. The caret goes on the line after them. Nil when no place there
    /// shows them (code, front matter, HTML), unless `force`: then with blank lines on both sides.
    package static func change(_ lines: [String], replacing range: NSRange, typed: String?, in text: NSString,
                               force: Bool = false) -> FormatEdit.Change? {
        guard !lines.isEmpty else { return nil }
        var range = NSRange(location: min(range.location, text.length), length: range.length)
        if NSMaxRange(range) > text.length || typed.map({ text.substring(with: range) != $0 }) == true {
            range = NSRange(location: range.location, length: 0)
        }
        let newline = ending(of: text)
        let line = TableEdit.lineContents(at: range.location, in: text)
        guard NSMaxRange(range) <= NSMaxRange(line) else { return nil }
        let before = text.substring(with: NSRange(line.location..<range.location))
        let after = text.substring(with: NSRange(NSMaxRange(range)..<NSMaxRange(line)))
        let alone = isEmpty(before + after)
        // Alone, the embeds take the line's place, markers and all. Else what follows `range` on
        // its line stays there, and they go on the lines after it.
        let replaced = alone ? line : NSRange(range.location..<NSMaxRange(line))
        let head = alone ? "" : after + newline
        let block = lines.joined(separator: newline)
        let lineEnd = NSMaxRange(text.lineRange(for: NSRange(location: NSMaxRange(line), length: 0)))
        let hasEnding = lineEnd > NSMaxRange(line)
        func holds(_ line: NSRange) -> Bool { !text.substring(with: line).allSatisfy(\.isWhitespace) }
        let previousHolds = !alone || (line.location > 0 && holds(TableEdit.lineContents(at: line.location - 1, in: text)))
        let nextHolds = hasEnding && lineEnd < text.length && holds(TableEdit.lineContents(at: lineEnd, in: text))
        var choices = [(before: false, after: false)]
        if previousHolds { choices.append((true, false)) }
        if nextHolds { choices.append((false, true)) }
        if previousHolds && nextHolds { choices.append((true, true)) }
        for (index, choice) in choices.enumerated() {
            let opening = head + (choice.before ? newline : "")
            // On the last line, a line ending after them, for the caret's line.
            let inserted = opening + block + (hasEnding ? (choice.after ? newline : "") : newline)
            let result = text.replacingCharacters(in: replaced, with: inserted) as NSString
            let start = replaced.location + (opening as NSString).length
            let caret = NSMaxRange(result.lineRange(for: NSRange(location: start + (block as NSString).length, length: 0)))
            if shows(embedRanges(lines, from: start, newline: newline), in: result)
                || (force && index == choices.count - 1) {
                return FormatEdit.Change(range: replaced, text: inserted, selection: NSRange(location: caret, length: 0))
            }
        }
        return nil
    }

    /// Where each line lands, one after the other from `start`.
    private static func embedRanges(_ lines: [String], from start: Int, newline: String) -> [NSRange] {
        var at = start
        return lines.map { line in
            let length = (line as NSString).length
            defer { at += length + (newline as NSString).length }
            return NSRange(location: at, length: length)
        }
    }

    /// Whether the styler finds an embed at each of `ranges`, reading the whole text: a front
    /// matter or a fence closed further down changes how those lines are read.
    private static func shows(_ ranges: [NSRange], in text: NSString) -> Bool {
        let found = Set(Styler.style(text as String).diagrams.map(\.range).map { [$0.location, $0.length] })
        return ranges.allSatisfy { found.contains([$0.location, $0.length]) }
    }

    /// Blanks, quote markers, and at most a list marker with its box: a line with nothing in it.
    private static let emptyLine = try! NSRegularExpression(pattern: #"^[ \t>]*(?:(?:[-*+]|[0-9]{1,9}[.)])(?:[ \t]+\[[ xX]\])?)?[ \t]*$"#)

    private static func isEmpty(_ line: String) -> Bool {
        emptyLine.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }

    /// The text's first line ending, or `\n`.
    private static func ending(of text: NSString) -> String {
        let newline = text.range(of: "\n")
        guard newline.location != NSNotFound else { return "\n" }
        return newline.location > 0 && text.character(at: newline.location - 1) == 13 ? "\r\n" : "\n"
    }
}

extension EditorTextView {
    /// The pictures, movies and drawings pasted or dropped are the host's to place: without one,
    /// pasting and dropping do what they always did.
    var takesMedia: Bool { addMedia != nil && isEditable && content?.isYAML == false && !hasMarkedText() }

    /// Asks the host for the files, with a place that follows the edits made until they come.
    func requestMedia(_ request: MediaRequest, replacing range: NSRange) {
        guard let addMedia else { return }
        let place = MediaPlace(view: self, range: range)
        mediaPlaces.append(place)
        addMedia(request, place)
    }

    /// Whether an embed at `range` would show: not in code, front matter or HTML.
    func mediaFits(replacing range: NSRange) -> Bool {
        Media.change(["![](x.png)"], replacing: range, typed: nil, in: string as NSString) != nil
    }

    /// The files of a pasteboard, when there are some and each is a picture, a movie or a drawing.
    func mediaFiles(on board: NSPasteboard) -> [URL]? {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy({ MediaKind.of($0) != nil }) else { return nil }
        return urls
    }

    /// The type of the picture the pasteboard holds, when it holds no text and no file: a picture's
    /// own bytes, never a link to one, so nothing is fetched.
    func pictureType(on board: NSPasteboard) -> NSPasteboard.PasteboardType? {
        guard board.availableType(from: [.string, .fileURL]) == nil else { return nil }
        if board.availableType(from: [.png]) != nil { return .png }
        return board.types?.first { UTType($0.rawValue)?.conforms(to: .image) == true || $0 == .pdf }
    }

    /// A picture with no text, as PNG: a screenshot, or a picture copied in Preview or a browser.
    func pastedPicture(on board: NSPasteboard) -> Data? {
        guard let type = pictureType(on: board), let data = board.data(forType: type) else { return nil }
        if type == .png { return data }
        guard let tiff = NSImage(data: data)?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Edit > Paste is on for a picture with no text too, which a plain text view would not take;
    /// and, on a pasteboard of the checks' own, for what is on it. Nil: as the text view says.
    func validatePaste() -> Bool? {
        let board = pasteBoard
        if takesMedia, mediaFiles(on: board) != nil || pictureType(on: board) != nil { return true }
        guard board !== NSPasteboard.general else { return nil }
        return isEditable && board.availableType(from: readablePasteboardTypes) != nil
    }

    /// ⌘V: files copied in Finder, each a picture, a movie or a drawing, go in as a drop of them at
    /// the selection; a picture with no text is saved as a file. Anything else pastes as it did.
    package override func paste(_ sender: Any?) {
        let board = pasteBoard
        if takesMedia, mediaFits(replacing: selectedRange()) {
            if let files = mediaFiles(on: board) { return requestMedia(.files(files), replacing: selectedRange()) }
            if let png = pastedPicture(on: board) { return requestMedia(.picture(png), replacing: selectedRange()) }
        }
        if board === NSPasteboard.general { super.paste(sender) } else { readSelection(from: board) }
    }

    /// Files from Finder are taken as a drop too, on top of what the text view takes by itself.
    package override func updateDragTypeRegistration() {
        super.updateDragTypeRegistration()
        ownDragTypes = Array(registeredDraggedTypes)
        guard isEditable else { return }
        registerForDraggedTypes(ownDragTypes + [.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
    }

    /// A drag of pictures, movies or drawings is taken as a copy; any other is answered as before:
    /// refused when it holds none of the types the text view takes by itself.
    private func dragOperation(_ sender: any NSDraggingInfo, super answer: () -> NSDragOperation) -> NSDragOperation {
        if takesMedia, mediaFiles(on: sender.draggingPasteboard) != nil { return .copy }
        guard sender.draggingPasteboard.availableType(from: ownDragTypes) != nil else { return [] }
        return answer()
    }

    package override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragOperation(sender) { super.draggingEntered(sender) }
    }

    package override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragOperation(sender) { super.draggingUpdated(sender) }
    }

    /// A drop of files from Finder, each a picture, a movie or a drawing: where it is dropped. Any
    /// other drop does what it did.
    package override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard takesMedia, let files = mediaFiles(on: sender.draggingPasteboard) else {
            guard sender.draggingPasteboard.availableType(from: ownDragTypes) != nil else { return false }
            return super.performDragOperation(sender)
        }
        let at = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        let place = NSRange(location: min(max(at, 0), (string as NSString).length), length: 0)
        cleanUpAfterDragOperation()
        guard mediaFits(replacing: place) else { NSSound.beep(); return false }
        requestMedia(.files(files), replacing: place)
        return true
    }

    /// Format > Insert Picture, Movie or Drawing…: the host's file chooser, for the caret.
    @objc package func insertMedia(_ sender: Any?) {
        guard takesMedia, mediaFits(replacing: NSRange(location: selectedRange().location, length: 0)) else { return NSSound.beep() }
        requestMedia(.choose(nil), replacing: NSRange(location: selectedRange().location, length: 0))
    }
}

extension PlainEditorView {
    /// Called when the user asks for a picture, a movie or a drawing in the text: a pick of the
    /// `/` menu or of Format > Insert Picture, Movie or Drawing…, a drop of such files from Finder,
    /// or a paste of them or of a picture with no text. The host finds or saves the files, then
    /// calls `fill` on the place with each one's path from the note's folder, or `drop`. Without
    /// it, the commands are off and drops and pastes do what they always did.
    public var onAddMedia: ((MediaRequest, MediaPlace) -> Void)? {
        get { textView.addMedia }
        set { textView.addMedia = newValue }
    }
}

#endif
