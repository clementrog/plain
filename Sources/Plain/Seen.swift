import CryptoKit
import Foundation

/// What Plain remembers of one Markdown or YAML file it has shown, on this Mac only.
struct SeenEntry: Codable, Equatable {
    /// The real path of the file, every symlink resolved.
    var path: String
    /// The text the user last saw: marks show what changed since.
    var seen: String
    /// The text of Plain's last save of it. A save from Plain is the user's own.
    var saved: String?
    /// The file right after that save. Any write since changes it, even one of the same text.
    var savedStamp: FileStamp?
    /// The last version of it written by someone else: an agent, another app.
    var other: String?
    /// True while a tab of it holds edits that are not saved.
    var unsaved: Bool?

    /// The file is as Plain last saved it, here or in another Plain, and was not written since, even with
    /// the same text. Only sure inside `SeenStore.update`, which waits for a save under way elsewhere.
    var isAsSaved: Bool {
        let url = URL(fileURLWithPath: path)
        guard let saved, let savedStamp, savedStamp == FileStamp.of(url), let data = try? Data(contentsOf: url) else { return false }
        return SeenStore.same(saved, FileCodec.decode(data)?.text)
    }

    /// This text was read from the file: the last version someone else wrote, unless the file is as Plain
    /// saved it. A text that save replaced is not lost: the save keeps it itself (`noteSaved`).
    mutating func noteRead(_ text: String) {
        if !isAsSaved { other = text }
    }
}

/// Which file is at a path and when it was last written: a write, even of the same bytes, or a new
/// file put in its place changes it.
struct FileStamp: Codable, Equatable {
    var device: Int64
    var inode: UInt64
    var seconds: Int
    var nanoseconds: Int
    var size: Int64

    static func of(_ url: URL) -> FileStamp? {
        var st = stat()
        guard stat(FileCodec.resolve(url).path, &st) == 0 else { return nil }
        return FileStamp(device: Int64(st.st_dev), inode: UInt64(st.st_ino), seconds: st.st_mtimespec.tv_sec,
                         nanoseconds: st.st_mtimespec.tv_nsec, size: Int64(st.st_size))
    }
}

/// The store: one JSON file per document in Plain's Application Support folder, named by a hash of
/// the file's real path. The dev build has its own folder, by its bundle id. Only the app and its
/// terminal panes write it, on a background queue, one of them at a time, replacing each file in one
/// step. `Plain --changes` only reads it. At most the last 500 files are kept, by the time each was last
/// written. Nothing in it leaves the Mac.
enum SeenStore {
    static let limit = 500
    /// A file larger than this, in bytes, is not remembered.
    static let largest = 1_000_000
    /// The app reads and writes the store here, one thing after another, off the main thread.
    static let queue = DispatchQueue(label: "plain.seen", qos: .userInitiated)

    /// Waits until everything asked of the store so far is done: before quitting, and in the checks.
    static func flush() { queue.sync {} }

    // A file may be open in two Plains, two panes or the app and one, each with a queue of its own. A lock
    // on a file in the folder lets one at a time change the store. Both of these are used on the queue only.
    private static var holds = 0
    private static var lock: Int32 = -1

    private static func hold() {
        holds += 1
        guard holds == 1 else { return }
        makeFolder()
        lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        // A Plain that hangs must not hang the others: after two seconds, on without it.
        let end = Date().addingTimeInterval(2)
        while lock >= 0, flock(lock, LOCK_EX | LOCK_NB) != 0, Date() < end { usleep(2_000) }
    }

    private static func release() {
        holds -= 1
        guard holds == 0, lock >= 0 else { return }
        close(lock)
        lock = -1
    }

    /// Writes a file and notes the save. The store is held from before the write until the save is in it, so
    /// no other Plain that sees the new file can take it for someone else's.
    static func saving(_ write: () throws -> Void) rethrows {
        queue.sync { hold() }
        defer { queue.async { release() } }
        try write()
    }

    /// Whether the file is as Plain last saved it, once a save under way in another Plain is noted.
    static func isAsSaved(_ path: String) -> Bool {
        queue.sync {
            hold()
            defer { release() }
            return read(path)?.isAsSaved ?? false
        }
    }

    /// `PLAIN_STORE` is for the checks. A check run that sets none uses a temp folder, removed at exit.
    static var folder: URL = {
        if let path = ProcessInfo.processInfo.environment["PLAIN_STORE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        if Checks.running {
            atexit { try? FileManager.default.removeItem(at: SeenStore.folder) }
            return FileManager.default.temporaryDirectory.appendingPathComponent("plain-store-\(getpid())")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Plain").appendingPathComponent("Seen")
    }()

    /// The path a file is known by: its real path, every symlink resolved, as the CLI finds it too.
    static func path(of url: URL) -> String {
        let resolved = FileCodec.resolve(url).path
        guard let real = realpath(resolved, nil) else { return resolved }
        defer { free(real) }
        return String(cString: real)
    }

    static func fits(_ text: String) -> Bool { text.utf8.count <= largest }

    /// Two texts the same unit by unit: a decomposed é is not the same as a precomposed one.
    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.utf8.elementsEqual(b.utf8)
    }

    private static func file(for path: String) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(hash + ".json")
    }

    static func read(_ path: String) -> SeenEntry? {
        guard let data = try? Data(contentsOf: file(for: path)),
              let entry = try? JSONDecoder().decode(SeenEntry.self, from: data), entry.path == path else { return nil }
        return entry
    }

    private static func makeFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    static func write(_ entry: SeenEntry) {
        let target = file(for: entry.path)
        let isNew = !FileManager.default.fileExists(atPath: target.path)
        makeFolder()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entry).write(to: target, options: .atomic)
        } catch {
            return
        }
        if isNew { evict() }
    }

    /// Changes the entry of a file. With none yet, one is made with `creating` as its seen text; without that, nothing.
    static func update(_ path: String, creating seen: String? = nil, _ change: (inout SeenEntry) -> Void) {
        hold()
        defer { release() }
        guard var entry = read(path) ?? seen.map({ SeenEntry(path: path, seen: $0) }) else { return }
        let before = entry
        change(&entry)
        if entry != before || !FileManager.default.fileExists(atPath: file(for: path).path) { write(entry) }
    }

    /// A file that moved keeps what Plain remembers of it.
    static func move(from old: String, to new: String) {
        hold()
        defer { release() }
        guard old != new, var entry = read(old) else { return }
        entry.path = new
        write(entry)
        try? FileManager.default.removeItem(at: file(for: old))
    }

    /// Past the limit, the files written longest ago go.
    private static func evict() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys),
              files.count > limit else { return }
        let entries = files.filter { $0.pathExtension == "json" }.map { url in
            (url, (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in entries.dropFirst(limit) { try? FileManager.default.removeItem(at: url) }
    }
}
