import Foundation

/// The sessions a file belongs to, beyond the writes the hook saw. An agent that writes through its
/// shell (`sed`, a script) leaves no write record, so two more links are kept, in `links.jsonl`:
/// - "sent" and "opened": a send of this file went to that session (opened: in a tab Plain started);
/// - "named": that session ended a turn with a link to the file, in its own project, with the text the
///   file had then. Used only when no write and no send is known: naming a file is not writing it, and a session of one client
///   that links to another client's file must not get it.
/// Kept apart from `writers.jsonl`, whose every line is a write: a write ends a send's "at work" sign.
enum Links {
    static var file: URL { (Handoff.paneRecords ?? Handoff.folder).appendingPathComponent("links.jsonl") }
    /// What a terminal pane notes, for as long as it is open: it only reads the file.
    nonisolated(unsafe) private static var ofPane: [WriterRecord] = []

    static func append(_ records: [WriterRecord]) {
        guard Handoff.paneRecords == nil else { return ofPane += records }
        Writers.append(lines: records.compactMap { try? JSONEncoder.sorted.encode($0) }.map { $0 + Data("\n".utf8) },
                       to: file, lock: "links.lock")
    }

    /// The file now belongs to the session a send of it went to.
    static func sent(_ writer: WriterRecord, opened: Bool = false, now: Date = Date()) {
        var record = writer
        record.kind = opened ? "opened" : "sent"
        record.time = now.timeIntervalSince1970
        record.fingerprint = nil
        append([record])
    }

    /// Plain opened that conversation in a tab less than a minute ago: it may not show as open yet.
    static func openedJustNow(_ session: String, now: Date = Date()) -> Bool {
        all().contains { $0.kind == "opened" && $0.session == session && now.timeIntervalSince1970 - $0.time < 60 }
    }

    static func all() -> [WriterRecord] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return ofPane }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(WriterRecord.self, from: Data($0.utf8)) } + ofPane
    }

    /// The Markdown and YAML files of this Mac a message links to, each once, at most 20: `file://` links,
    /// and what Codex writes, absolute paths as a Markdown link's target or in a code span, with or
    /// without a line number.
    static func named(in message: String) -> [String] {
        let shapes = #"file://(/[^\s)>\]"'`]+)|\]\(<?(/[^)>\n]+)>?\)|`(/[^`\n]+)`"#
        guard let regex = try? NSRegularExpression(pattern: shapes) else { return [] }
        let text = message as NSString
        var paths: [String] = []
        for match in regex.matches(in: message, range: NSRange(location: 0, length: text.length)) {
            guard let range = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
            let written = text.substring(with: range).replacingOccurrences(of: #"(:\d+)+$"#, with: "", options: .regularExpression)
            // A link's target may be percent-encoded; a path in a code span is as it is.
            let path = match.range(at: 3).location == NSNotFound ? written.removingPercentEncoding ?? written : written
            guard paths.count < 20, Handoff.isTracked(path), FileManager.default.fileExists(atPath: path) else { continue }
            let real = SeenStore.path(of: URL(fileURLWithPath: path))
            if !paths.contains(real) { paths.append(real) }
        }
        return paths
    }

    /// The "named" links of one Stop hook call.
    static func parse(_ data: Data, agent named: String?, environment: [String: String], now: Date) -> [WriterRecord] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let session = object["session_id"] as? String, !session.isEmpty,
              let cwd = object["cwd"] as? String, cwd.hasPrefix("/"),
              let message = object["last_assistant_message"] as? String else { return [] }
        let project = Document.projectFolder(of: SeenStore.path(of: URL(fileURLWithPath: cwd)) + "/.")
        // A repository: a session in the home folder, or in a folder of projects, is in no one's project.
        guard FileManager.default.fileExists(atPath: project + "/.git") else { return [] }
        return Self.named(in: message).filter { $0.hasPrefix(project + "/") }.map { path in
            var record = WriterRecord(path: path, agent: named == "codex" ? "codex" : "claude", session: session, cwd: cwd,
                                      time: now.timeIntervalSince1970)
            record.kind = "named"
            record.fingerprint = Handoff.fingerprint(ofFile: path)
            record.place(environment)
            return record
        }
    }
}

extension WriterRecord {
    /// Where the hook ran: the account's home and, for Claude, its pane and process.
    mutating func place(_ environment: [String: String]) {
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        guard agent == "claude" else { home = value("CODEX_HOME"); return }
        home = value("CLAUDE_CONFIG_DIR")
        // Only Claude runs in its pane: Codex hooks run in its shared daemon, whose Rex
        // variables, if any, are those of wherever the daemon was started.
        rexSession = value("REX_SESSION")
        rexBlock = value("REX_BLOCK")
        pid = value("CLAUDE_PID").flatMap { Int32($0) }
    }
}

/// Where a Claude conversation is now, from its id alone. A record's pane and process are those of the
/// write: the conversation may have been resumed in another tab, or on another account, since.
enum Sessions {
    struct Live: Equatable {
        var pid: Int32
        var home: String
        var rexSession: String?
        var rexBlock: String?
    }

    /// Claude's config directories on this Mac: `~/.claude` and `~/.claude-<account>`. The checks give their own.
    nonisolated(unsafe) static var homes: () -> [String] = {
        let home = NSHomeDirectory()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted().map { "\(home)/\($0)" }
    }
    /// Whether the process that wrote a session file still runs. `startedAt`: in seconds since 1970; a
    /// process started at another time is another program with the same number.
    nonisolated(unsafe) static var isRunning: (_ pid: Int32, _ startedAt: Double?) -> Bool = { pid, startedAt in
        guard let start = startTime(of: pid) else { return false }
        return startedAt.map { abs($0 - start) < 120 } ?? true
    }
    nonisolated(unsafe) static var environment: (Int32) -> [String: String] = { processWords($0).environment }

    private static func candidates(_ writer: WriterRecord) -> [String] {
        let known = writer.home.map { [$0] } ?? []
        return known + homes().filter { !known.contains($0) }
    }

    /// The running Claude whose conversation is this one, or nil. Claude keeps the conversation each
    /// of its processes is on in `<config>/sessions/<pid>.json`.
    static func live(_ writer: WriterRecord) -> Live? {
        for home in candidates(writer) {
            let folder = (home as NSString).appendingPathComponent("sessions")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted() ?? [] where name.hasSuffix(".json") {
                guard let data = FileManager.default.contents(atPath: "\(folder)/\(name)"),
                      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      object["sessionId"] as? String == writer.session,
                      let pid = (object["pid"] as? NSNumber)?.int32Value, name == "\(pid).json",
                      isRunning(pid, (object["startedAt"] as? NSNumber).map { $0.doubleValue / 1000 }) else { continue }
                let its = environment(pid)
                return Live(pid: pid, home: home, rexSession: its["REX_SESSION"], rexBlock: its["REX_BLOCK"])
            }
        }
        return nil
    }

    /// A closed conversation that can be resumed: the account it is kept in, and the folder it was
    /// started in. Claude finds a conversation only from that folder, and a session's hooks may have
    /// seen another one (after a `cd`).
    static func stored(_ writer: WriterRecord) -> (home: String, folder: String)? {
        guard !writer.session.contains("/") else { return nil }
        for home in candidates(writer) {
            let projects = (home as NSString).appendingPathComponent("projects")
            for project in (try? FileManager.default.contentsOfDirectory(atPath: projects))?.sorted() ?? [] {
                let file = "\(projects)/\(project)/\(writer.session).jsonl"
                guard FileManager.default.fileExists(atPath: file), let folder = firstFolder(file) else { continue }
                return (home, folder)
            }
        }
        return nil
    }

    /// The first folder a transcript names, when it still exists.
    private static func firstFolder(_ file: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_000_000) else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let folder = object["cwd"] as? String, folder.hasPrefix("/") else { continue }
            return isFolder(folder) ? folder : nil
        }
        return nil
    }

    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    /// When a process started, in seconds since 1970, or nil when it is gone.
    private static func startTime(of pid: Int32) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// A process's arguments and environment, as it was started with: the kernel gives them for the user's own ones.
    static func processWords(_ pid: Int32) -> (arguments: [String], environment: [String: String]) {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return ([], [:]) }
        // The number of arguments, the program's path, zeros, the arguments, then the environment.
        let count = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
        var at = 4
        while at < size, bytes[at] != 0 { at += 1 }
        while at < size, bytes[at] == 0 { at += 1 }
        func next() -> String? {
            guard at < size else { return nil }
            let start = at
            while at < size, bytes[at] != 0 { at += 1 }
            defer { at += 1 }
            return String(decoding: bytes[start..<at], as: UTF8.self)
        }
        var arguments: [String] = []
        for _ in 0..<max(0, count) {
            guard let word = next() else { return ([], [:]) }
            arguments.append(word)
        }
        var environment: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        return (arguments, environment)
    }
}
