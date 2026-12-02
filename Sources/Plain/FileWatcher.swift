import Foundation
import PlainKit

/// Tells when the file at a path is written, replaced, deleted, put back or moved.
/// It only watches: it never reads or writes the file.
final class FileWatcher {
    private let path: String
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var retry: DispatchSourceTimer?
    /// The file that was watched when it was renamed, kept open so `whereIsTheFile` can still find it.
    private var renamed: Int32 = -1
    /// Where it was when it was renamed, or deleted: a file put in its place there right after (a new
    /// file renamed over it) is where the moved file's text is now. A file whose folder was moved
    /// gets no rename of its own, only the delete of that rewrite.
    private var renamedTo: String?

    /// `onChange` is called on the main queue.
    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        self.onChange = onChange
        arm()
    }

    deinit {
        source?.cancel()
        retry?.cancel()
        forgetMove()
    }

    /// Where the watched file is now, by its identity, not its name: the file that was renamed
    /// away if there was one, else the one watched now. nil when that file was deleted, or when
    /// nothing is watched. A file written by "new file, then rename over the old one" or swapped
    /// into place deletes the old file, so it is never found here as a move.
    func whereIsTheFile() -> (path: String, device: dev_t, inode: ino_t)? {
        if renamed >= 0, let found = Self.locate(renamed) { return found }
        // Renamed, then replaced at its new place: the file that is there now. A file swapped into
        // place moves the old one to a name that is gone a moment later, so it is not found here.
        var st = stat()
        if let path = renamedTo, stat(path, &st) == 0 { return (path, st.st_dev, st.st_ino) }
        guard let source else { return nil }
        return Self.locate(Int32(source.handle))
    }

    /// The move, if there was one, has been dealt with.
    func forgetMove() {
        if renamed >= 0 { close(renamed) }
        renamed = -1
        renamedTo = nil
    }

    private static func locate(_ descriptor: Int32) -> (path: String, device: dev_t, inode: ino_t)? {
        var st = stat()
        guard fstat(descriptor, &st) == 0, st.st_nlink > 0, let path = path(descriptor) else { return nil }
        return (path, st.st_dev, st.st_ino)
    }

    private static func path(_ descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(cString: buffer)
    }

    /// Watches the file that is at the path now. A file written by "new file, then rename over
    /// the old one" is a different file each time, so this is done again after every replacement.
    private func arm() {
        source?.cancel()
        source = nil
        // Never waiting: the open of a pipe otherwise waits for its writer, on the main thread.
        let descriptor = open(path, O_EVTONLY | O_NONBLOCK)
        guard descriptor >= 0 else {
            waitForFile()
            return
        }
        retry?.cancel()
        retry = nil
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let current = self.source else { return }
            let events = current.data
            // Renamed: it may have been moved. Keep it open, so the document can find out where it is.
            if events.contains(.rename) {
                self.forgetMove()
                self.renamed = dup(descriptor)
                self.renamedTo = Self.path(descriptor)
            } else if events.contains(.delete), self.renamed < 0 {
                self.renamedTo = Self.path(descriptor)
            }
            // Deleted, renamed or replaced: what was watched is no longer the file at the path.
            if !events.intersection([.delete, .rename, .revoke]).isEmpty { self.arm() }
            self.onChange()
        }
        source.setCancelHandler { close(descriptor) }
        self.source = source
        source.resume()
    }

    /// Nothing at the path: look again every second, and say so when a file is back.
    private func waitForFile() {
        guard retry == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self, access(self.path, F_OK) == 0 else { return }
            self.arm()
            if self.source != nil { self.onChange() }
        }
        retry = timer
        timer.resume()
    }
}
