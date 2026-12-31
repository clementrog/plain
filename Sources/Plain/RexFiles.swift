import Foundation
import PlainKit

/// `Plain --rex-files <pane>`: what the list of Plain's Rex plugin shows for a pane, on the Mac that has it
/// (Resources/rex/init.lua). First the Markdown files the agent in the pane wrote, when its hook told Plain,
/// then those of the pane's folder, or of its git repository, newest first. Reads only.
enum RexFiles {
    /// Enough to type a name and find it. Rex shows 2,000 at most.
    static let most = 500
    /// Folder entries looked at: a folder of many projects still answers at once.
    private static let entries = 100_000
    /// In the home folder itself, macOS asks before a program may look into most of these. Not for a list.
    private static let guarded: Set<String> = ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 1, let pane = arguments.first else {
            print("usage: Plain --rex-files <Rex pane>")
            return 2
        }
        Handoff.readInstalledRecords()
        print(line(answer(for: pane)))
        return 0
    }

    /// One line of plain ASCII with no space in it: from another Mac it is read off a terminal's screen,
    /// where lines wrap.
    static func line(_ answer: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self).utf16.map {
            (0x21...0x7E).contains($0) ? String(UnicodeScalar(UInt8($0))) : String(format: "\\u%04x", $0)
        }.joined()
    }

    private static func answer(for pane: String) -> [String: Any] {
        guard let tab = Rex.tab(of: pane) else {
            return ["say": "Rex did not say what is in this tab", "hint": "Try again in a moment."]
        }
        var fronts = [(folder: String?, file: String?)](repeating: (nil, nil), count: tab.panes.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: tab.panes.count) { index in
            let front = front(of: tab.panes[index], session: tab.session)
            lock.withLock { fronts[index] = front }
        }
        let open = Dictionary(zip(tab.panes, fronts).compactMap { pane, front in front.file.map { ($0, pane) } }) { first, _ in first }
        // From a Plain pane: the list of the agents beside it.
        let below = open.values.contains(pane)
        let agents = below ? PaneSend.agents(beside: pane, file: "")
            : [PaneSend.agent(in: pane, session: tab.session, file: "")].compactMap { $0 }
        guard let folder = zip(tab.panes, fronts).first(where: { $0.0 == pane })?.1.folder else {
            return ["say": "Rex did not say which folder this pane is in", "hint": "Try again in a moment."]
        }
        var root = MentionScan.root(for: URL(fileURLWithPath: folder).appendingPathComponent("x"))
        // From `/` or `/Users`: the home folder, the only part with files of the person's own.
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if (SeenStore.path(of: home) + "/").hasPrefix(SeenStore.path(of: root) + (root.path == "/" ? "" : "/")) { root = home }
        let items = items(wrote: written(by: Set(agents.map(\.writer.session))), root: root, now: Date())
        guard !items.isEmpty else {
            return ["say": "No Markdown files in \(root.lastPathComponent)", "hint": "Try again once your agent has written one."]
        }
        return ["plain": Bundle.main.executablePath ?? CommandLine.arguments[0], "folder": folder, "below": below, "open": open, "items": items]
    }

    /// The folder of the program in front in a pane, and its file when that is a Plain pane.
    private static func front(of pane: String, session: String) -> (folder: String?, file: String?) {
        guard let front = Rex.method("process", block: pane, session: session)?["foreground"] as? [String: Any],
              let pid = (front["pid"] as? NSNumber)?.int32Value else { return (nil, nil) }
        // Rex starts a command of the person's own Lua through `login`, which is then the one in front.
        let program = front["name"] as? String == "login" ? child(of: pid) ?? pid : pid
        let folder = front["cwd"] as? String ?? workingFolder(of: program)
        let words = Sessions.processWords(program).arguments
        guard words.count > 2, words[0].hasSuffix("Plain"), words[1] == "--pane" else { return (folder, nil) }
        return (folder, SeenStore.path(of: URL(fileURLWithPath: words[2], relativeTo: folder.map { URL(fileURLWithPath: $0, isDirectory: true) })))
    }

    private static func child(of pid: Int32) -> Int32? {
        var children = [Int32](repeating: 0, count: 8)
        return proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<Int32>.size)) > 0 ? children[0] : nil
    }

    private static func workingFolder(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The Markdown files these conversations wrote, as the agents' hook recorded them.
    private static func written(by sessions: Set<String>) -> Set<String> {
        Set(Writers.all().filter { !$0.session.isEmpty && sessions.contains($0.session) }.map(\.path)
            .filter { MentionScan.isMarkdown(URL(fileURLWithPath: $0)) })
    }

    /// The rows: the files an agent wrote, wherever they are, then the others under `root`.
    static func items(wrote: Set<String>, root: URL, now: Date) -> [[String: String]] {
        let home = SeenStore.path(of: URL(fileURLWithPath: NSHomeDirectory())), top = SeenStore.path(of: root)
        func newest(_ files: [(path: String, date: Date)]) -> [(path: String, date: Date)] { files.sorted { $0.date > $1.date } }
        let first = newest(wrote.compactMap { path in
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate].flatMap { $0 as? Date }.map { (path, $0) }
        })
        let others = scan(root).filter { !wrote.contains($0.path) }
        let ignored = ignored(others.map(\.path), root: top)
        return (first + newest(others.filter { !ignored.contains($0.path) })).prefix(most).map { path, date in
            let folder = (path as NSString).deletingLastPathComponent
            // "plain/docs" under the folder listed, "~/.claude/plans" elsewhere.
            let base = top != home && (folder + "/").hasPrefix(top + "/") ? top : (folder + "/").hasPrefix(home + "/") ? home : ""
            let start = base.isEmpty ? "" : base == home ? "~" : (top as NSString).lastPathComponent
            return ["id": path, "title": (path as NSString).lastPathComponent, "icon": "document", "detail": ago(date, now),
                    "subtitle": start + folder.dropFirst(base.count)]
        }
    }

    private static func scan(_ root: URL) -> [(path: String, date: Date)] {
        func files(_ folder: URL, _ entries: Int) -> [(path: String, date: Date)] {
            MentionScan.scan(folder, maxEntries: entries).files.map { (SeenStore.path(of: $0.url), $0.modified) }
        }
        guard SeenStore.path(of: root) == SeenStore.path(of: URL(fileURLWithPath: NSHomeDirectory())) else { return files(root, entries) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        let inside = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let loose = inside.filter(MentionScan.isMarkdown).compactMap { url in
            (try? url.resourceValues(forKeys: keys))?.contentModificationDate.map { (path: SeenStore.path(of: url), date: $0) }
        }
        let folders = inside.filter {
            !guarded.contains($0.lastPathComponent) && (try? $0.resourceValues(forKeys: keys))?.isDirectory == true
        }
        return loose + folders.flatMap { files($0, entries / folders.count) }
    }

    /// Those git ignores: by the repository each is in, or because `root`'s own ignores the folder that one is in.
    private static func ignored(_ paths: [String], root: String) -> Set<String> {
        func isRepository(_ folder: String) -> Bool { FileManager.default.fileExists(atPath: folder + "/.git") }
        let inside = Dictionary(grouping: paths) { Document.projectFolder(of: $0) }.filter { isRepository($0.key) }
        var asked = inside.map { (repository: $0.key, paths: $0.value) }
        if isRepository(root) {
            let nested = inside.keys.filter { $0.hasPrefix(root + "/") }
            asked.removeAll { $0.repository == root }
            asked.append((root, (inside[root] ?? []) + nested))
        }
        var found = Set<String>()
        let lock = NSLock()
        // Eight at a time: each waits on threads of the same pool.
        let lanes = min(8, asked.count)
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            for index in stride(from: lane, to: asked.count, by: lanes) {
                let (repository, paths) = asked[index]
                let names = paths.map { String($0.dropFirst(repository.count + 1)) }
                // Without fsmonitor: a repository's own settings can name a program there, and git would run it.
                // `Command` keeps it from fetching, for the same reason.
                let answer = Command(tool: "git", arguments: ["-c", "core.fsmonitor=false", "-C", repository, "check-ignore", "-z", "--stdin"],
                                     input: Data(names.joined(separator: "\0").utf8)).run(timeout: 3)
                let ignored = answer.output.split(separator: "\0").map { repository + "/" + $0 }
                lock.withLock { found.formUnion(ignored) }
            }
        }
        // A whole repository in an ignored folder.
        for (repository, files) in inside where found.contains(repository) { found.formUnion(files) }
        return found
    }

    static func ago(_ date: Date, _ now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3_600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3_600) h ago"
        case ..<172_800: return "1 day ago"
        case ..<2_592_000: return "\(seconds / 86_400) days ago"
        default: return date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "en_GB")))
        }
    }
}
