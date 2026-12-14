import Foundation
import PlainKit

/// The pictures, drawings and movies one tab shows, read and watched so edits on disk show up in the text.
final class DiagramFiles {
    private var watchers: [String: FileWatcher] = [:]
    private var settle: DispatchWorkItem?
    private let onChange: () -> Void

    /// `onChange` is called on the main queue, once the files have been quiet for a moment.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// The file a destination names, from the document it is written in: its bytes, or why there
    /// are none. A movie is given as its file, not its bytes.
    func file(_ destination: String, from document: URL?) -> EmbedFile {
        guard Diagrams.fileExtension(destination) != nil, let url = LinkOpener.file(destination, from: document) else { return .missing }
        let path = FileCodec.resolve(url).path
        // A file, or nothing yet: nothing else is watched.
        var st = stat()
        guard stat(path, &st) != 0 || st.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        // A file that is not there yet is waited for: an agent often writes the text first.
        if watchers[path] == nil {
            watchers[path] = FileWatcher(path: path) { [weak self] in self?.changed() }
        }
        return Self.file(at: path, movie: Diagrams.kind(of: destination) == .movie)
    }

    /// The text names other files now, or is somewhere else.
    func forget() { watchers = [:] }

    private func changed() {
        settle?.cancel()
        // A writer that truncates and then writes is not read half done.
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Document.settleTime, execute: work)
    }

    /// Only a regular file, never a pipe or a device that would keep the reader waiting, and no more
    /// than a picture or drawing can be.
    static func read(_ path: String) -> Data? {
        if case .data(let data) = file(at: path) { return data }
        return nil
    }

    /// The bytes of a regular file, or the real reason there are none: not there, not allowed, not
    /// a file that can be read, or larger than a preview is made from, which is said from its size
    /// without reading it. A movie, by its name unless said, is never read and has no such limit:
    /// it is played from its file, once that is known to be a file the app may open.
    static func file(at path: String, movie: Bool? = nil) -> EmbedFile {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: return .missing
            case EACCES, EPERM: return .denied
            default: return .unreadable
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var st = stat()
        guard fstat(descriptor, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        if movie ?? Diagrams.movieExtensions.contains((path as NSString).pathExtension.lowercased()) { return .movie(URL(fileURLWithPath: path)) }
        guard st.st_size <= ExcalidrawDrawing.maxBytes else { return .tooLarge(bytes: Int(st.st_size)) }
        // One byte more: a file that grew since is still said too large.
        guard let data = try? (handle.read(upToCount: ExcalidrawDrawing.maxBytes + 1) ?? Data()) else { return .unreadable }
        return data.count > ExcalidrawDrawing.maxBytes ? .tooLarge(bytes: data.count) : .data(data)
    }
}
