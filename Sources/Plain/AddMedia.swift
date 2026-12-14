import AppKit
import Darwin
import PlainKit

/// A picture, a movie or a drawing put in a note: from the `/` menu or Format > Insert Picture,
/// Movie or Drawing…, a drop from Finder, or a paste. The text side is PlainKit's (Media.swift);
/// here, where the file goes. A file in the note's folder or below is linked where it is. One from
/// anywhere else is copied next to the note, under its own name, never over another file: the same
/// bytes under that name are used as they are, other bytes make the copy `name-2.ext`, `name-3.ext`.
/// A pasted picture is saved as `<note>-<n>.png`. Nothing of his is ever moved, replaced or deleted.
enum AddMedia {
    struct Failure: LocalizedError {
        let name: String
        let reason: String
        var errorDescription: String? { "Couldn\u{2019}t add \u{201C}\(name)\u{201D} to the note." }
        var failureReason: String? { reason }
        var recoverySuggestion: String? { "Nothing was put in the note. \(reason)" }
    }

    /// Where `file` is from `folder`, when it is in it or below: `shots/a.png`. Nil when it is
    /// anywhere else. Links resolved on both sides, so no `..` ever comes out.
    static func relative(_ file: URL, from folder: URL) -> String? {
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = String(path.dropFirst(prefix.count))
        guard !rest.isEmpty, !rest.split(separator: "/").contains("..") else { return nil }
        return rest
    }

    /// The file the note links to for `file`: itself in `folder` or below, else its copy there.
    /// Off the main thread: a movie can be large.
    static func place(_ file: URL, in folder: URL) throws -> URL {
        if relative(file, from: folder) != nil { return file }
        let name = file.lastPathComponent
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw Failure(name: name, reason: "It is not a file that can be read.")
        }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for number in 1...10_000 {
            let candidate = folder.appendingPathComponent(number == 1 ? name : "\(base)-\(number)" + (ext.isEmpty ? "" : ".\(ext)"))
            if taken(candidate) {
                if FileManager.default.contentsEqual(atPath: file.path, andPath: candidate.path), isRegularFile(candidate) { return candidate }
                continue
            }
            do {
                try publish(at: candidate, name: name) { try FileManager.default.copyItem(at: file, to: $0) }
                return candidate
            } catch POSIXError.EEXIST {
                continue
            }
        }
        throw Failure(name: name, reason: "Too many files of that name are in the note's folder.")
    }

    /// A pasted picture, saved next to the note as `<note>-<n>.png`, n the first number free from 1.
    static func savePicture(_ png: Data, note: URL) throws -> URL {
        let folder = note.deletingLastPathComponent()
        let base = note.deletingPathExtension().lastPathComponent
        for number in 1...10_000 {
            let candidate = folder.appendingPathComponent("\(base)-\(number).png")
            if taken(candidate) { continue }
            do {
                try publish(at: candidate, name: "the picture") { try png.write(to: $0, options: .withoutOverwriting) }
                return candidate
            } catch POSIXError.EEXIST {
                continue
            }
        }
        throw Failure(name: "the picture", reason: "Too many pictures of that name are in the note's folder.")
    }

    /// Whether something, even a link that leads nowhere, has that name.
    private static func taken(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    /// Writes the file under a hidden name beside `destination`, then gives it that name only if
    /// nothing has it: never over a file, and never half written under it. EEXIST when one came.
    private static func publish(at destination: URL, name: String, write: (URL) throws -> Void) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".plain-\(UUID().uuidString).part")
        do {
            try write(temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure(name: name, reason: reason(error))
        }
        if renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            if code == EEXIST { throw POSIXError(.EEXIST) }
            throw Failure(name: name, reason: String(cString: strerror(code)) + ".")
        }
    }

    private static func reason(_ error: Error) -> String {
        let error = error as NSError
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain,
           let code = POSIXErrorCode(rawValue: Int32(underlying.code)), code == .ENOSPC {
            return "There is not enough space on the disk."
        }
        return error.localizedDescription
    }

    /// The files to link, with their alt text, once each is in place beside `note`. Off the main
    /// thread. A failure stops it: what was copied before stays, nothing is inserted.
    static func prepare(_ request: MediaRequest, note: URL) throws -> [(alt: String, file: URL)] {
        let folder = note.deletingLastPathComponent()
        switch request {
        case .choose:
            return []
        case .files(let files):
            return try files.map { file in (file.deletingPathExtension().lastPathComponent, try place(file, in: folder)) }
        case .picture(let png):
            return [("", try savePicture(png, note: note))]
        }
    }

    /// Their paths from the note's folder as it is now: the note may have moved, or been saved
    /// elsewhere, while they were copied. Nil for one no longer in it or below.
    static func paths(_ placed: [(alt: String, file: URL)], note: URL) throws -> [(alt: String, path: String)] {
        let folder = note.deletingLastPathComponent()
        return try placed.map { entry in
            guard let path = relative(entry.file, from: folder) else {
                throw Failure(name: entry.file.lastPathComponent, reason: "The note moved to another folder while it was copied.")
            }
            return (entry.alt, path)
        }
    }
}

extension Document {
    /// Requests waiting on the Save panel of an untitled note, by document.
    @MainActor private static var waitingOnSave: [ObjectIdentifier: (MediaRequest, MediaPlace)] = [:]

    /// What the checks put in place of the file chooser: the file it would give, or nil for Cancel.
    @MainActor static var chooserAnswer: ((MediaKind?) -> URL?)?

    /// A request of the text view: the Save panel first for a note never saved, which has no
    /// folder; then the file chooser, if it asks for one; then the files go in place, off the main
    /// thread, and their lines in the text where it was asked, if the note is still open.
    func addMedia(_ request: MediaRequest, at place: MediaPlace) {
        guard !isWelcomeTab else { NSSound.beep(); return place.drop() }
        guard fileURL != nil else {
            Self.waitingOnSave[ObjectIdentifier(self)]?.1.drop()
            Self.waitingOnSave[ObjectIdentifier(self)] = (request, place)
            return save(withDelegate: self, didSave: #selector(mediaSaved(_:didSave:contextInfo:)), contextInfo: nil)
        }
        if case .choose(let kind) = request { return choose(kind, at: place) }
        addMediaFiles(request, at: place)
    }

    @objc private func mediaSaved(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard let (request, place) = Self.waitingOnSave.removeValue(forKey: ObjectIdentifier(self)) else { return }
        guard didSave, fileURL != nil else { return place.drop() }
        addMedia(request, at: place)
    }

    /// The Mac's file chooser, for one file of that kind, or of the three; in the note's folder.
    private func choose(_ kind: MediaKind?, at place: MediaPlace) {
        if let answer = Self.chooserAnswer {
            guard let file = answer(kind) else { return place.drop() }
            return addMediaFiles(.files([file]), at: place)
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = (kind.map { [$0] } ?? MediaKind.allCases).flatMap(\.contentTypes)
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.prompt = "Insert"
        let picked: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let file = panel.url, MediaKind.of(file) != nil else { return place.drop() }
            self?.addMediaFiles(.files([file]), at: place) ?? place.drop()
        }
        if let window = windowForSheet { panel.beginSheetModal(for: window, completionHandler: picked) } else { picked(panel.runModal()) }
    }

    /// Puts the files in place off the main thread, then their lines in the text. On a failure,
    /// nothing goes in the text and the reason shows as for a failed save.
    func addMediaFiles(_ request: MediaRequest, at place: MediaPlace) {
        guard let note = fileURL else { return place.drop() }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Swift.Result(catching: { try AddMedia.prepare(request, note: note) })
            DispatchQueue.main.async { [weak self] in
                let result = result.flatMap { placed in
                    Swift.Result(catching: { try AddMedia.paths(placed, note: self?.fileURL ?? note) })
                }
                switch result {
                case .success(let files):
                    if !place.fill(files) { place.drop() }
                case .failure(let error):
                    place.drop()
                    guard let self else { return }
                    Self.mediaFailures.append(error.localizedDescription)
                    if let window = self.windowForSheet, window.isVisible {
                        self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
                    }
                }
            }
        }
    }

    /// What the checks read: each failure Plain showed.
    @MainActor static var mediaFailures: [String] = []
}
