import Foundation

/// How the line reaches the session that wrote the file. Everything here runs off the main thread:
/// it starts `rex` and `codex`, which may take a moment.
/// - Codex: `codex queue`, on the session's own account, once Codex shows the conversation is open.
/// - Claude: typed into its Rex pane, only when Rex shows that very Claude there, on that very
///   conversation, and not waiting on a question. Sending intentionally submits any half-typed
///   draft in that pane along with the handoff. The pane is the one the conversation is in now
///   (`Sessions.live`), which may not be the one it wrote the file from.
/// - A closed conversation is resumed in a new Rex tab, with the line. It gets the sheet only when
///   Plain cannot resume it.
enum Delivery {
    enum Outcome: Equatable {
        /// Handed over. The words say how, for the line Plain shows.
        case sent(String)
        /// Not sent, and why, for the line Plain shows. Nothing to choose: pressing again later works.
        case held(String)
        /// No live session can take it: the sheet offers to start one. The words say why.
        case needsSession(String)
    }

    /// What starts processes. The checks put their own in its place.
    nonisolated(unsafe) static var runner: (Command) -> Result = { $0.run() }

    static func deliver(_ line: String, to writer: WriterRecord) -> Outcome {
        let outcome = writer.agent == "codex" ? toCodex(line, writer) : toClaude(line, writer)
        if case .sent(let words) = outcome, words != reopened { Links.sent(writer) }
        return outcome
    }

    static let reopened = "Reopened in a new Rex tab"

    /// Resumes a closed conversation in a new Rex tab, with the line as its next message. Nil when
    /// Plain cannot: the conversation is not on this Mac, its folder is gone, its account has no name.
    static func reopen(_ line: String, _ writer: WriterRecord) -> Outcome? {
        guard Rex.executable() != nil else { return nil }
        var writer = writer
        var folder = writer.cwd
        if writer.agent == "claude" {
            guard let stored = Sessions.stored(writer) else { return nil }
            writer.home = stored.home
            folder = stored.folder
        }
        guard Sessions.isFolder(folder), !Accounts.usesScript() || Accounts.label(of: writer) != nil else { return nil }
        if Links.openedJustNow(writer.session) {
            return .held("\(writer.agentName) is still opening that conversation. Nothing sent: press again in a moment.")
        }
        guard Rex.openTab(HandoffChoice.command(.resume, writer: writer, line: line), label: writer.agent,
                          folder: folder, writer: writer) != nil else { return nil }
        Links.sent(writer, opened: true)
        return .sent(reopened)
    }

    // MARK: Codex

    static func toCodex(_ line: String, _ writer: WriterRecord) -> Outcome {
        guard CodexThreads.isOpen(writer.session, home: writer.home) else {
            return reopen(line, writer) ?? .needsSession("The Codex session that wrote this file is not open.")
        }
        let usesAccounts = Accounts.usesScript()
        let account = usesAccounts ? Accounts.label(of: writer) : nil
        // The session's account may differ from the folder's account.
        if usesAccounts && account == nil {
            return .needsSession("Plain cannot tell which Codex account that session runs on.")
        }
        let queued = runner(Command(tool: "codex", arguments: ["queue", "--thread", writer.session, "--message", line],
                                    folder: writer.cwd, account: account, agentHome: usesAccounts ? nil : writer.home))
        guard queued.status == 0 else {
            return .needsSession("Codex did not take the message: \(queued.firstError ?? "exit \(queued.status)").")
        }
        return .sent("Queued in Codex")
    }

    // MARK: Claude

    static func toClaude(_ line: String, _ writer: WriterRecord) -> Outcome {
        guard Rex.executable() != nil else { return .needsSession("Rex is not installed.") }
        let live = Sessions.live(writer)
        var writer = writer
        if let live {
            writer.pid = live.pid
            writer.home = live.home
            writer.rexSession = live.rexSession ?? writer.rexSession
            writer.rexBlock = live.rexBlock ?? writer.rexBlock
        }
        // Never a second Claude on a conversation that is open somewhere.
        func closed(_ why: String) -> Outcome { (live == nil ? reopen(line, writer) : nil) ?? .needsSession(why) }
        guard let block = writer.rexBlock else {
            return closed("The Claude session that wrote this file did not run in Rex.")
        }
        return type(line, in: block, writer, closed: closed)
    }

    /// Types the line in a Claude's pane, and Return. `closed`: what to do when that Claude is not there.
    static func type(_ line: String, in block: String, _ writer: WriterRecord,
                     closed: (String) -> Outcome = { .needsSession($0) }) -> Outcome {
        switch Rex.claudePane(block, writer: writer) {
        case .gone(let why):
            return closed(why)
        case .blocked:
            return .held("Claude is waiting on a question in its pane. Nothing sent: answer it, then press again.")
        case .other(let state):
            return .needsSession("Claude's pane says \(state).")
        case .ready(let session):
            // The text, then Return a moment later: arriving together, Return could join the text
            // as a typed line break instead of sending it.
            guard Rex.write(line, block: block, session: session) else {
                return .needsSession("Rex did not take the text.")
            }
            usleep(150_000)
            // A question may have come up meanwhile: Return would answer it.
            guard case .ready = Rex.claudePane(block, writer: writer) else {
                return .held("The line is typed in Claude's pane but not sent: Claude changed meanwhile. Look at its pane.")
            }
            guard Rex.write("\r", block: block, session: session) else {
                return .held("The line is typed in Claude's pane but Return did not go through. Press Return there.")
            }
            return .sent("Sent to Claude")
        }
    }
}

// MARK: Starting programs

/// A program Plain starts: `rex`, `ssh` to the other Mac, `git`, or an agent. An agent on a named account
/// goes through the account library's `ai_run`, when installed. Otherwise Plain runs the agent
/// directly, looking in `~/bin` first for wrappers. Arguments are passed as separate words.
struct Command: Equatable {
    /// "rex", "ssh", "git", "codex" or "claude", or the whole path of another.
    var tool: String
    var arguments: [String]
    var folder: String?
    /// The account label ("personal", "work"…): see `Accounts`.
    var account: String?
    /// The writer's config directory when starting an agent directly.
    var agentHome: String?
    /// What the program reads on stdin: the handoff text, for the other Mac's Plain.
    var input: Data?

    static let accountScript = #". "${XDG_CONFIG_HOME:-$HOME/.config}/ai-accounts/lib.sh" && AI_RUN_EXEC=1 ai_run "$@""#

    private var directExecutable: String {
        if tool.hasPrefix("/") { return tool }
        if tool == "ssh" { return "/usr/bin/ssh" }
        if tool == "rex" { return Rex.executable() ?? Rex.app }
        // Not /usr/bin/git: with no developer tools it opens a window that offers to install them.
        if tool == "git" {
            let paths = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                         "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
            return paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? paths[0]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["\(home)/bin", "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].map { "\($0)/\(tool)" }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/\(tool)"
    }

    var executable: String { line[0] }
    var argv: [String] { Array(line.dropFirst()) }

    /// The whole command line, for a new Rex tab.
    var line: [String] {
        if let account { return ["/bin/sh", "-c", Self.accountScript, "sh", tool, account] + arguments }
        let executable = directExecutable
        if let agentHome, (agentHome as NSString).standardizingPath != "\(NSHomeDirectory())/.\(tool)" {
            let key = tool == "codex" ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
            return ["/usr/bin/env", "\(key)=\(agentHome)", executable] + arguments
        }
        return [executable] + arguments
    }

    /// Plain's environment without what an agent's shell left in it: Plain opened from an agent's pane
    /// keeps that pane's variables. With REX_SESSION, `rex` sees only that session's panes, so every other
    /// pane looks closed; the account's variables would pick the wrong account.
    static func clean(_ environment: [String: String]) -> [String: String] {
        environment.filter { name, _ in
            !["REX_SESSION", "REX_BLOCK", "CODEX_HOME", "AI_ROUTING_DONE"].contains(name) && !name.hasPrefix("CLAUDE")
        }
    }

    func run(timeout: TimeInterval = 20) -> Result {
        let process = Process()
        let invocation = line
        process.executableURL = URL(fileURLWithPath: invocation[0])
        process.arguments = Array(invocation.dropFirst())
        if let folder { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
        var environment = Self.clean(ProcessInfo.processInfo.environment)
        // Opened from the Finder, Plain has a short PATH. The wrappers find their programs there.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(home)/bin:\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // Reading a repository must not fetch: its own settings can name the program that does it.
        // The second is for a git from before the first, which came in 2.45.
        if tool == "git" { environment["GIT_NO_LAZY_FETCH"] = "1"; environment["GIT_ALLOW_PROTOCOL"] = "" }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        // `waitUntilExit` looks only every 70 ms or so.
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return Result(status: -1, output: "", error: "\(error.localizedDescription)") }
        if let stdin, let input {
            // Written on its own: a program that reads only after it writes would stop on a full pipe.
            DispatchQueue.global().async {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // Read before waiting: a full pipe would stop the program.
        var output = Data(), errors = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { errors = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        output = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        ended.wait()
        timer.cancel()
        return Result(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self),
                      error: String(decoding: errors, as: UTF8.self))
    }
}

struct Result: Equatable {
    var status: Int32
    var output: String
    var error: String

    var json: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any]
    }

    /// The first line of the error output that is not the wrapper's account banner.
    var firstError: String? {
        error.split(separator: "\n").map(String.init).first { !$0.hasPrefix("▶") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

// MARK: Rex

enum Rex {
    static let app = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
    nonisolated(unsafe) static var executable: () -> String? = {
        let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin/rex").path
        return [bin, app].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `rex` with these arguments. Never starts a Rex server that is not running.
    static func call(_ arguments: [String]) -> Result {
        guard executable() != nil else { return Result(status: 127, output: "", error: "Rex is not installed.") }
        return Delivery.runner(Command(tool: "rex", arguments: ["--autostart=false"] + arguments))
    }

    static func method(_ name: String, block: String, session: String, args: [String: Any] = [:]) -> [String: Any]? {
        let request: [String: Any] = ["session_id": session, "block_id": block, "method": name, "args": args]
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
        let result = call(["api", "call", "block.method", String(decoding: data, as: UTF8.self)])
        return result.status == 0 ? result.json : nil
    }

    /// The tab a pane is in: the pane's full id, its session, and every pane of the tab in Rex's order.
    static func tab(of block: String) -> (pane: String, session: String, panes: [String])? {
        guard let found = call(["block", "inspect", block, "--json"]).json, let session = found["session_id"] as? String,
              let here = found["block"] as? [String: Any], let tab = here["window_id"] as? String, let pane = here["block_id"] as? String,
              let blocks = call(["block", "ls", "-s", session, "--json"]).json?["blocks"] as? [[String: Any]] else { return nil }
        return (pane, session, blocks.filter { $0["window_id"] as? String == tab }.compactMap { $0["block_id"] as? String })
    }

    static func write(_ text: String, block: String, session: String) -> Bool {
        method("write", block: block, session: session, args: ["data": text]) != nil
    }

    enum Pane: Equatable {
        case ready(session: String)
        case blocked
        /// Another state Claude reported ("error"…).
        case other(String)
        case gone(String)
    }

    /// Whether the pane still runs the Claude that wrote the file, on the same conversation, and what
    /// that Claude is doing. Rex tells the pane's foreground program and the status the program
    /// reported, with the program that reported it; Claude reports itself as "claude-code". Claude
    /// keeps the conversation each of its processes is on in `<config>/sessions/<pid>.json`: /clear
    /// and /resume change it in the same process.
    static func claudePane(_ block: String, writer: WriterRecord) -> Pane {
        guard let pid = writer.pid else {
            return .gone("Plain cannot tell that Claude's pane still runs that conversation.")
        }
        let inspected = call(["block", "inspect", block, "--json"])
        guard inspected.status == 0, let session = inspected.json?["session_id"] as? String else {
            return .gone("The Rex pane of the Claude session that wrote this file is closed.")
        }
        guard let process = method("process", block: block, session: session),
              let foreground = process["foreground"] as? [String: Any],
              let foregroundPID = (foreground["pid"] as? NSNumber)?.int32Value else {
            return .gone("Plain could not tell what runs in Claude's Rex pane.")
        }
        let status = method("program_status", block: block, session: session)
        let records = status?["records"] as? [[String: Any]] ?? []
        // The root record: the reports that give no id. Its owner must be the program in front now.
        guard let root = records.first(where: { $0["id"] == nil }),
              (root["effective_app"] as? String ?? root["app"] as? String) == "claude-code",
              let owner = root["owner"] as? [String: Any], (owner["pid"] as? NSNumber)?.int32Value == foregroundPID else {
            return .gone("Claude no longer runs in the Rex pane that wrote this file.")
        }
        // The very Claude that wrote: its process is the one in front, or a child of it (a wrapper).
        if pid != foregroundPID, parent(of: pid) != foregroundPID {
            return .gone("The Rex pane that wrote this file now runs another Claude session.")
        }
        guard Accounts.claudeConversation(pid: pid, home: writer.home) == writer.session else {
            return .gone("The Claude in that pane is on another conversation now.")
        }
        switch root["state"] as? String {
        case "idle", "working", "done": return .ready(session: session)
        case "blocked": return .blocked
        case let state: return .other(state ?? "nothing")
        }
    }

    /// The parent of a process, or nil when it is gone.
    static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// The live Rex sessions' ids.
    static func sessions() -> [String]? {
        let listed = call(["ls", "--json"])
        guard listed.status == 0, let sessions = listed.json?["sessions"] as? [[String: Any]] else { return nil }
        return sessions.compactMap { $0["session_id"] as? String }
    }

    /// The session a new tab goes to: the writer's, else the one rex-lead keeps for the folder (or the
    /// nearest folder above it). Nil: a new session.
    static func session(for folder: String, writer: WriterRecord?) -> String? {
        guard let live = sessions() else { return nil }
        if let wanted = writer?.rexSession, let found = live.first(where: { $0 == wanted || $0 == "session:\(wanted)" }) {
            return found
        }
        let mapPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/rex-lead/sessions.json")
        guard let data = try? Data(contentsOf: mapPath),
              let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return nil }
        let real = SeenStore.path(of: URL(fileURLWithPath: folder))
        let matches = map.filter { key, session in
            let root = SeenStore.path(of: URL(fileURLWithPath: key))
            return live.contains(session) && (real == root || real.hasPrefix(root + "/"))
        }
        return matches.max { $0.key.count < $1.key.count }?.value
    }

    /// Opens a new tab running the command in the folder, without taking the focus. Returns where, for
    /// the line Plain shows, or nil when Rex refused.
    static func openTab(_ command: [String], label: String, folder: String, writer: WriterRecord?) -> String? {
        guard executable() != nil else { return nil }
        if let session = session(for: folder, writer: writer) {
            let opened = call(["window", "new", "-s", session, label, "-c", folder, "--focus=false", "--json", "--"] + command)
            return opened.status == 0 ? "Opened in a new Rex tab" : nil
        }
        // No Rex session holds that folder: a new one, named after it.
        let name = (folder as NSString).lastPathComponent
        let opened = call(["new", name, "-c", folder, "--window", label, "--json", "--"] + command)
        return opened.status == 0 ? "Opened in a new Rex session, \(name)" : nil
    }
}

// MARK: Accounts

/// Which account a session runs on, from the home its hook saw: `~/.claude` and `~/.codex` are
/// "personal", `~/.claude-<label>` and `~/.codex-<label>` are <label> (ai-accounts' rule).
enum Accounts {
    nonisolated(unsafe) static var usesScript: () -> Bool = {
        let environment = ProcessInfo.processInfo.environment
        let configured = environment["XDG_CONFIG_HOME"] ?? ""
        let home = environment["HOME"] ?? NSHomeDirectory()
        let config = configured.isEmpty ? home + "/.config" : configured
        return FileManager.default.fileExists(atPath: config + "/ai-accounts/lib.sh")
    }

    static func label(of writer: WriterRecord) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let base = "\(home)/.\(writer.agent == "codex" ? "codex" : "claude")"
        // Claude on the personal account runs with no CLAUDE_CONFIG_DIR.
        guard var path = writer.home else { return "personal" }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == base { return "personal" }
        guard path.hasPrefix(base + "-") else { return nil }
        let label = String(path.dropFirst(base.count + 1))
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_-")
        return !label.isEmpty && label.allSatisfy { allowed.contains($0) } ? label : nil
    }

    /// The conversation a Claude process is on now, or nil.
    static func claudeConversation(pid: Int32, home: String?) -> String? {
        let config = home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        let file = URL(fileURLWithPath: config).appendingPathComponent("sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (object["pid"] as? NSNumber)?.int32Value == pid else { return nil }
        return object["sessionId"] as? String
    }
}

// MARK: Codex threads

/// Whether a Codex conversation is open right now. The Codex that runs a thread, a TUI in a pane or
/// an exec, holds `<CODEX_HOME>/thread-writer-locks/<thread>.lock` locked while it runs (Codex 0.166).
/// An open TUI takes `codex queue` messages as they come. The account's daemon
/// does not list a TUI's thread among its loaded ones, so it cannot tell.
enum CodexThreads {
    /// The checks answer for Codex.
    nonisolated(unsafe) static var isOpen: (_ thread: String, _ home: String) -> Bool = { probe($0, home: $1) }

    static func isOpen(_ thread: String, home: String?) -> Bool {
        isOpen(thread, home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path)
    }

    /// Held by another process: open. Missing, or free: not. A free lock is let go of at once.
    static func probe(_ thread: String, home: String) -> Bool {
        guard !thread.contains("/"), !thread.contains("..") else { return false }
        let path = (home as NSString).appendingPathComponent("thread-writer-locks/\(thread).lock")
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }
}
