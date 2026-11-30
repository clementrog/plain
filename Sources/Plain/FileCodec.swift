import Foundation
import PlainKit

struct LoadedFile {
    var text: String
    var hasBOM: Bool
}

enum PlainError: LocalizedError {
    case notUTF8(String)
    case changedOnDisk(String)
    /// Other programs wrote the file during one save, and a version could not be put back.
    /// Nothing was deleted: it is kept in a locked folder next to the file, at the path in the
    /// second value.
    case setAside(String, String)

    var errorDescription: String? {
        switch self {
        case .notUTF8(let name): return "“\(name)” is not UTF-8 text."
        case .changedOnDisk(let name): return "“\(name)” changed on disk while it was being saved."
        case .setAside(let name, _): return "“\(name)” was being written by other programs while it was being saved."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notUTF8: return "Plain only opens UTF-8 files. The file was not changed."
        case .changedOnDisk: return "Nothing was written. Save again to choose which version to keep."
        case .setAside(_, let kept):
            let folder = ((kept as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            return "Plain deleted nothing. One version is in the file itself. Another is kept next to it, in the folder “\((folder as NSString).lastPathComponent)”. "
                + "That folder is locked, so that no program writes into it by mistake. To open it, type in Terminal: chmod u+rwx \(Self.shellQuoted(folder))"
        }
    }

    /// A path as one word of a shell command, whatever characters it holds: in single quotes,
    /// with every single quote of the path itself written as `'\''`.
    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Bytes to text and back, and the one function that writes a file.
enum FileCodec {
    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Strict UTF-8. A byte order mark is taken off the text and remembered, so a save puts it back.
    /// Returns nil for anything that is not valid UTF-8: such a file must never be opened.
    static func decode(_ data: Data) -> LoadedFile? {
        let hasBOM = data.starts(with: bom)
        let body = hasBOM ? data.dropFirst(bom.count) : data
        guard let text = String(validating: body, as: UTF8.self) else { return nil }
        return LoadedFile(text: text, hasBOM: hasBOM)
    }

    static func encode(text: String, hasBOM: Bool) -> Data {
        var data = Data()
        if hasBOM { data.append(contentsOf: bom) }
        data.append(contentsOf: text.utf8)
        return data
    }

    /// The real file behind a path. Follows a symlink in the last component, even a dangling one,
    /// so a write lands on the file the link points to and the link stays a link.
    static func resolve(_ url: URL) -> URL {
        var path = url.standardizedFileURL.path
        for _ in 0..<32 {
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK,
                  let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { break }
            path = destination.hasPrefix("/")
                ? destination
                : (path as NSString).deletingLastPathComponent + "/" + destination
            path = URL(fileURLWithPath: path).standardizedFileURL.path
        }
        // Canonical parent folder, so two spellings of one file give one path.
        let parent = (path as NSString).deletingLastPathComponent
        if let real = realpath(parent, nil) {
            defer { free(real) }
            path = String(cString: real) + "/" + (path as NSString).lastPathComponent
        }
        return URL(fileURLWithPath: path)
    }

    /// What a write is allowed to replace.
    enum Replacing {
        /// The file holds these bytes: the version Plain last loaded or saved. Any other content
        /// is a version Plain has not seen, and is left in place. No file at all is fine too.
        case version(Data)
        /// Whatever is there: the user picked this file in the save panel and said to replace it.
        case anything
    }

    /// Writes all the bytes to a new file, then puts it in the target's place. On any failure the
    /// target is left exactly as it was. Keeps the target's permissions, group, extended
    /// attributes and access list, or fails.
    ///
    /// The new file is made inside a sealed folder next to the target (see `Seal`): no other
    /// program can reach what is in there by a path. When the target must be a known version,
    /// the new file and the target change places in one step (`RENAME_SWAP`). There is no moment
    /// between a comparison and a replacement: the file that was replaced still exists, inside
    /// the seal, and it is compared there. If it is not the known version, it is swapped back and
    /// the write fails. Nothing is deleted before it was compared, and nothing is ever deleted
    /// under a name that another program can write to.
    ///
    /// A program that asks the system for the file's full path while the replaced file is in the
    /// seal gets a path into the seal, and Foundation's atomic write does ask. The system then
    /// refuses its write: that program is told, and its version lands nowhere else.
    static func writeAtomically(_ data: Data, to url: URL, replacing expected: Replacing) throws {
        let target = resolve(url).path
        var st = stat()
        let exists: Bool
        switch presence(target, &st) {
        case .present: exists = true
        case .missing: exists = false
        // Something is there that cannot even be examined: it is not replaced.
        case .unknown(let code): throw posixError(code, target)
        }
        if exists && access(target, W_OK) != 0 { throw posixError(errno, target) }
        // The new file would belong to the user: a file of someone else is not replaced.
        if exists && st.st_uid != geteuid() { throw posixError(EPERM, target) }
        let mode: mode_t = exists ? (st.st_mode & 0o7777) : 0o644
        let name = (target as NSString).lastPathComponent

        guard let seal = Seal(nextTo: target) else { throw posixError(errno, target) }
        let fd = openat(seal.inner, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard fd >= 0 else {
            let code = errno
            seal.remove()
            throw posixError(code, target)
        }
        // What the seal holds when this function ends, whichever way it ends.
        var inside = Inside.mine
        defer {
            // Plain's own unfinished file goes. It may carry an access list that forbids deleting
            // it: the list is taken off first.
            if inside == .mine {
                clearAccessList(fd)
                inside = unlinkat(seal.inner, name, 0) == 0 ? .nothing : .kept
            }
            close(fd)
            // A seal that still holds a file stays, closed. Nothing in it is deleted.
            if inside == .nothing { seal.remove() } else { seal.leave() }
        }

        var failure: Int32 = 0
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                offset += written
            }
        }
        if failure == 0 && fchmod(fd, mode) != 0 { failure = errno }
        if failure == 0 && exists && fchown(fd, uid_t.max, st.st_gid) != 0 { failure = errno } // same group
        // Extended attributes and the access list follow the file. If they cannot be carried
        // over, the save fails: a save must not quietly drop a restriction.
        // The attributes are read once: the new file gets that reading, and the file that is
        // replaced must still match it after the swap.
        var attributes: [String: Data] = [:]
        if failure == 0 && exists {
            if let found = extendedAttributes(target) { attributes = found } else { failure = errno == 0 ? EIO : errno }
        }
        for (name, value) in attributes where failure == 0 {
            if value.withUnsafeBytes({ fsetxattr(fd, name, $0.baseAddress, value.count, 0, 0) }) != 0 { failure = errno }
        }
        // The access list is read once too, and the new file gets exactly that list: not the
        // entries a new file inherits from the folder it is made in.
        if failure == 0 && exists {
            errno = 0
            if let list = acl_get_file(target, ACL_TYPE_EXTENDED) {
                if acl_set_fd_np(fd, list, ACL_TYPE_EXTENDED) != 0 { failure = errno }
                acl_free(UnsafeMutableRawPointer(list))
            } else if errno != ENOENT {
                failure = errno == 0 ? EIO : errno
            } else if accessList(fd) != "" {
                clearAccessList(fd)
            }
        }
        if failure == 0 && fsync(fd) != 0 { failure = errno }
        // What the new file was given. The file that is replaced must have exactly this.
        let copied = accessRights(fd)
        if failure == 0 && copied == nil { failure = EIO }
        guard failure == 0 else { throw posixError(failure, target) }

        if !exists {
            // Nothing was at the path. If a file has appeared since, it is not replaced.
            guard renameatx_np(seal.inner, name, AT_FDCWD, target, UInt32(RENAME_EXCL)) == 0 else {
                throw errno == EEXIST ? PlainError.changedOnDisk(name) : posixError(errno, target)
            }
            inside = .nothing
            return
        }
        guard case .version(let seen) = expected else {
            guard renameat(seal.inner, name, AT_FDCWD, target) == 0 else { throw posixError(errno, target) }
            inside = .nothing
            return
        }

        // The two files change places in one step. The seal now holds exactly what was at the path.
        beforeSwap?()
        guard renameatx_np(seal.inner, name, AT_FDCWD, target, UInt32(RENAME_SWAP)) == 0 else {
            throw posixError(errno, target)
        }
        inside = .kept
        // The file that was replaced can go only if it is the version Plain had seen, with the
        // very permissions and attributes that were copied onto the new file a moment ago.
        // Another program may have changed them meanwhile without touching a byte: that must
        // not be undone.
        afterSwap?()
        // Only the replaced file is looked at, never the path: what another program puts at
        // the path after the swap is its own later write. It is looked at through the seal:
        // a link, or anything that is not a plain file, is not accepted.
        let replaced = openat(seal.inner, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        defer { if replaced >= 0 { close(replaced) } }
        if replaced >= 0, accessRights(replaced) == copied, extendedAttributes(replaced) == attributes,
           contents(replaced) == seen {
            // No other program can have put anything under this name: it is inside the seal.
            beforeCleanup?()
            if unlinkat(seal.inner, name, 0) == 0 { inside = .nothing }
            return
        }
        // What was replaced is not what Plain had seen. It goes back where it was.
        guard renameatx_np(seal.inner, name, AT_FDCWD, target, UInt32(RENAME_SWAP)) == 0 else {
            // It could not be put back. Nothing is deleted: the other version stays in the seal.
            throw PlainError.setAside(name, seal.keptPath(name))
        }
        // The seal should hold Plain's own new file again. It is deleted only if it is that very
        // file and still holds what Plain wrote: while it was at the path, another program may
        // have replaced it, or written into it.
        let back = openat(seal.inner, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        defer { if back >= 0 { close(back) } }
        var mine = stat(), found = stat()
        guard back >= 0, fstat(fd, &mine) == 0, fstat(back, &found) == 0,
              mine.st_dev == found.st_dev, mine.st_ino == found.st_ino, contents(back) == data else {
            throw PlainError.setAside(name, seal.keptPath(name))
        }
        inside = .mine
        throw PlainError.changedOnDisk(name)
    }

    /// Stand in for another program acting right before the two files change places, right after,
    /// right before the replaced file is deleted, and while the seal is taken away. Set by the
    /// checks only.
    static var beforeSwap: (() -> Void)?
    static var afterSwap: (() -> Void)?
    static var beforeCleanup: (() -> Void)?
    static var whileRemoving: (() -> Void)?

    /// What a seal holds: Plain's own unfinished file, nothing, or a version that must stay.
    private enum Inside { case mine, nothing, kept }

    /// A folder next to the target that no other program can reach into by a path. Its own mode
    /// is 0, and the files are in a folder inside it that Plain holds open: they go in and out
    /// through that handle only.
    ///
    /// Why. For an instant, the file that a save replaces lives under another name. A program
    /// that asks the system for the file's path at that instant gets that name, and writes there
    /// a moment later. With the name inside a seal, the system refuses that write, and nothing
    /// but the file Plain put there can be under it when Plain deletes it.
    ///
    /// It does not hold against a program running as root. If Plain is killed in the middle of a
    /// save, the folder stays, locked, with the old or the new version inside.
    private struct Seal {
        private let path: String
        private let outer: Int32
        /// The folder inside, where the files are.
        let inner: Int32
        private static let innerName = "kept"

        /// nil, with `errno` set, when the folder cannot be made or does not seal.
        init?(nextTo target: String) {
            // A visible name that explains itself, for the rare case where it stays.
            let path = target + ".kept-by-plain-" + UUID().uuidString.prefix(8)
            guard mkdir(path, 0o700) == 0 else { return nil }
            var code: Int32 = 0
            let outer = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if outer < 0 { code = errno }
            if code == 0 && mkdirat(outer, Seal.innerName, 0o700) != 0 { code = errno }
            let inner = code == 0 ? openat(outer, Seal.innerName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
            if code == 0 && inner < 0 { code = errno }
            if code == 0 && fchmod(outer, 0) != 0 { code = errno }
            // It must really be closed. On a volume that ignores modes it would not be.
            if code == 0 {
                let probe = open(path + "/" + Seal.innerName, O_RDONLY)
                if probe >= 0 {
                    close(probe)
                    code = ENOTSUP
                }
            }
            guard code == 0 else {
                // Nothing was ever inside, so nobody holds a name in it.
                if inner >= 0 { close(inner) }
                if outer >= 0 {
                    fchmod(outer, 0o700)
                    unlinkat(outer, Seal.innerName, AT_REMOVEDIR)
                    close(outer)
                }
                rmdir(path)
                errno = code
                return nil
            }
            self.path = path
            self.outer = outer
            self.inner = inner
        }

        /// Where a file inside is, for the message that must point to it.
        func keptPath(_ name: String) -> String { path + "/" + Seal.innerName + "/" + name }

        /// Takes the empty seal away. A path into the folder inside may be in another program's
        /// hands, so that folder is closed too before the outer one is opened: at no moment is
        /// there a folder under that path that a program can write into.
        func remove() {
            defer { leave() }
            // If it cannot be closed, the seal stays as it is, empty.
            guard fchmod(inner, 0) == 0 else { return }
            fchmod(outer, 0o700)
            FileCodec.whileRemoving?()
            if unlinkat(outer, Seal.innerName, AT_REMOVEDIR) != 0 {
                // An access list inherited from the folder may forbid it: taken off, then once more.
                clearAccessList(inner)
                unlinkat(outer, Seal.innerName, AT_REMOVEDIR)
            }
            if rmdir(path) != 0 {
                clearAccessList(outer)
                rmdir(path)
            }
        }

        /// Leaves the seal where it is, closed.
        func leave() {
            close(inner)
            close(outer)
        }
    }

    /// Who may do what with a file.
    private struct Access: Equatable {
        var mode: mode_t
        var owner: uid_t
        var group: gid_t
        var list: String
    }

    /// The mode, owner, group and access list of an open regular file: nil for anything else,
    /// and when they cannot be read.
    private static func accessRights(_ fd: Int32) -> Access? {
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, let list = accessList(fd) else { return nil }
        return Access(mode: st.st_mode, owner: st.st_uid, group: st.st_gid, list: list)
    }

    /// All the bytes of an open file: nil when they cannot be read.
    private static func contents(_ fd: Int32) -> Data? {
        var found = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var offset: off_t = 0
        while true {
            let count = pread(fd, &buffer, buffer.count, offset)
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return found }
            found.append(buffer, count: count)
            offset += off_t(count)
        }
    }

    /// The extended attributes of a file, by name: nil when they cannot be read.
    private static func extendedAttributes(_ path: String) -> [String: Data]? {
        errno = 0
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        var names = [CChar](repeating: 0, count: size)
        guard size == 0 || listxattr(path, &names, size, XATTR_NOFOLLOW) == size else { return nil }
        var found: [String: Data] = [:]
        for raw in names.split(separator: 0) {
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { return nil }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
            guard read == length else { return nil }
            found[name] = value
        }
        return found
    }

    /// The same for an open file.
    private static func extendedAttributes(_ fd: Int32) -> [String: Data]? {
        let size = flistxattr(fd, nil, 0, 0)
        guard size >= 0 else { return nil }
        var names = [CChar](repeating: 0, count: size)
        guard size == 0 || flistxattr(fd, &names, size, 0) == size else { return nil }
        var found: [String: Data] = [:]
        for raw in names.split(separator: 0) {
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let length = fgetxattr(fd, name, nil, 0, 0, 0)
            guard length >= 0 else { return nil }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, length, 0, 0) }
            guard read == length else { return nil }
            found[name] = value
        }
        return found
    }

    /// The access list of an open file as text: empty when it has none, nil when it cannot be read.
    private static func accessList(_ fd: Int32) -> String? {
        errno = 0
        guard let list = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT ? "" : nil }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        guard let text = acl_to_text(list, nil) else { return nil }
        defer { acl_free(text) }
        return String(cString: text)
    }

    /// Takes the access list off an open file or folder.
    private static func clearAccessList(_ fd: Int32) {
        guard let empty = acl_init(0) else { return }
        acl_set_fd_np(fd, empty, ACL_TYPE_EXTENDED)
        acl_free(UnsafeMutableRawPointer(empty))
    }

    enum Presence {
        case missing
        case present
        /// It cannot be told: the path is there but cannot be examined.
        case unknown(Int32)
    }

    static func presence(_ path: String, _ st: inout stat) -> Presence {
        if stat(path, &st) == 0 { return .present }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown(errno)
    }

    private static func posixError(_ code: Int32, _ path: String) -> NSError {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        let cocoa: CocoaError.Code
        switch code {
        case EACCES, EPERM, EROFS: cocoa = .fileWriteNoPermission
        case ENOSPC, EDQUOT: cocoa = .fileWriteOutOfSpace
        case ENOENT: cocoa = .fileNoSuchFile
        default: cocoa = .fileWriteUnknown
        }
        return NSError(domain: NSCocoaErrorDomain, code: cocoa.rawValue,
                       userInfo: [NSFilePathErrorKey: path, NSUnderlyingErrorKey: underlying])
    }
}
