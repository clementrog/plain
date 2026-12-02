import Foundation
import PlainKit

/// The pictures and drawings one tab shows, read and watched so edits on disk show up in the text.
final class DiagramFiles {
    private var watchers: [String: FileWatcher] = [:]
    private var settle: DispatchWorkItem?
    private let onChange: () -> Void

    /// `onChange` is called on the main queue, once the files have been quiet for a moment.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// The bytes of the file a destination names, from the document it is written in.
    func data(_ destination: String, from document: URL?) -> Data? {
        guard Diagrams.fileExtension(destination) != nil, let url = LinkOpener.file(destination, from: document) else { return nil }
        let path = FileCodec.resolve(url).path
        // A file, or nothing yet: nothing else is watched.
        var st = stat()
        guard stat(path, &st) != 0 || st.st_mode & S_IFMT == S_IFREG else { return nil }
        // A file that is not there yet is waited for: an agent often writes the text first.
        if watchers[path] == nil {
            watchers[path] = FileWatcher(path: path) { [weak self] in self?.changed() }
        }
        return Self.read(path)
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
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var st = stat()
        guard fstat(descriptor, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        // One byte more tells the view to say it is too large.
        return try? (handle.read(upToCount: ExcalidrawDrawing.maxBytes + 1) ?? Data())
    }
}
