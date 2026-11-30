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
/// the file's real path. The dev build has its own folder, by its bundle id. Only the app writes
/// it, on a background queue, replacing each file in one step. `Plain --changes` only reads it. At most
/// the last 500 files are kept, by the time each was last written. Nothing in it leaves the Mac.
enum SeenStore {
    static let limit = 500
    /// A file larger than this, in bytes, is not remembered.
    static let largest = 1_000_000
    /// The app reads and writes the store here, one thing after another, off the main thread.
    static let queue = DispatchQueue(label: "plain.seen", qos: .userInitiated)

    /// Waits until everything asked of the store so far is done: before quitting, and in the checks.
    static func flush() { queue.sync {} }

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

    static func write(_ entry: SeenEntry) {
        let target = file(for: entry.path)
        let isNew = !FileManager.default.fileExists(atPath: target.path)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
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
        guard var entry = read(path) ?? seen.map({ SeenEntry(path: path, seen: $0) }) else { return }
        let before = entry
        change(&entry)
        if entry != before || !FileManager.default.fileExists(atPath: file(for: path).path) { write(entry) }
    }

    /// A file that moved keeps what Plain remembers of it.
    static func move(from old: String, to new: String) {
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
