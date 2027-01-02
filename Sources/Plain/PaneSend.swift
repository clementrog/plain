import Foundation

/// Send from a terminal pane (PaneSession.swift): to the agent in the same Rex tab, else, and in any other
/// terminal, to the session Plain knows for the file, by the app's rule. A pane has no sheet: what is not
/// sent is said in words.
/// Everything here runs off the main thread: it starts `rex` and `codex`.
enum PaneSend {
    /// A Claude or a Codex that is the program in front in a pane of this tab.
    struct Agent {
        /// The conversation it is on now. Its `session` is empty for a Codex nothing was said to yet.
        var writer: WriterRecord
        /// It waits on a question in its pane.
        var asks: Bool
        /// What its pane is called, to tell two of a kind apart.
        var title: String
    }

    /// The agents beside this pane, in the order Rex has their panes. `REX_BLOCK` names this one.
    static func agents(file: String) -> [Agent] {
        ProcessInfo.processInfo.environment["REX_BLOCK"].map { agents(beside: $0, file: file) } ?? []
    }

    static func agents(beside pane: String, file: String) -> [Agent] {
        guard let tab = Rex.tab(of: pane) else { return [] }
        return tab.panes.filter { $0 != tab.pane }.compactMap { agent(in: $0, session: tab.session, file: file) }
    }

    /// The agent in front in a pane, by the status that very program reported, or nil.
    static func agent(in block: String, session: String, file: String) -> Agent? {
        func owner(_ record: [String: Any]) -> Int32? { ((record["owner"] as? [String: Any])?["pid"] as? NSNumber)?.int32Value }
        func records(_ name: String) -> [[String: Any]] { Rex.method(name, block: block, session: session)?["records"] as? [[String: Any]] ?? [] }
        guard let front = Rex.method("process", block: block, session: session)?["foreground"] as? [String: Any],
              let pid = (front["pid"] as? NSNumber)?.int32Value else { return nil }
        let reports = records("program_status").filter { owner($0) == pid }
        let apps = reports.map { $0["effective_app"] as? String ?? $0["app"] as? String }
        var writer = WriterRecord(path: file, agent: "claude", session: "", cwd: front["cwd"] as? String ?? "/", time: Date().timeIntervalSince1970)
        writer.kind = "beside"
        (writer.rexSession, writer.rexBlock, writer.pid) = (session, block, pid)
        let environment = Sessions.environment(pid)
        if apps.contains("claude-code") {
            guard let found = conversation(of: pid, home: environment["CLAUDE_CONFIG_DIR"]) else { return nil }
            (writer.pid, writer.session, writer.home) = found
        } else if apps.contains("codex") {
            writer.agent = "codex"
            writer.home = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            // Codex tells its terminal how to come back to the conversation it shows: `codex resume <id>`, with
            // its own process. It takes that back at /new, until something is said.
            if let resume = records("program_resume_records").first(where: { owner($0) == pid && $0["program"] as? String == "codex" }),
               let words = resume["reported_command"] as? [String] ?? resume["command"] as? [String],
               let at = words.firstIndex(of: "resume"), at + 1 < words.count, UUID(uuidString: words[at + 1]) != nil {
                writer.session = words[at + 1]
            }
        } else {
            return nil
        }
        let title = Rex.method("title", block: block, session: session)?["title"] as? String ?? ""
        return Agent(writer: writer, asks: reports.contains { $0["state"] as? String == "blocked" }, title: title)
    }

    /// The conversation of the Claude in front, or of its child when a wrapper is in front: its process, its
    /// id, and its account's home when that is not the default one.
    private static func conversation(of front: Int32, home: String?) -> (Int32, String, String?)? {
        let usual = NSHomeDirectory() + "/.claude"
        for home in (home.map { [$0] } ?? []) + Sessions.homes() {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: home + "/sessions")) ?? []
            let pids = names.filter { $0.hasSuffix(".json") }.compactMap { Int32($0.dropLast(5)) }
            guard let pid = pids.first(where: { $0 == front }) ?? pids.first(where: { Rex.parent(of: $0) == front }),
                  let id = Accounts.claudeConversation(pid: pid, home: home) else { continue }
            return (pid, id, home == usual ? nil : home)
        }
        return nil
    }

    /// Sends the saved text's changes and notes to `agent`, or by the app's rule when there is none beside.
    /// Gives the words for the status line, what matters first: a narrow pane shows only their start.
    static func send(path: String, text: String, yaml: Bool, to agent: Agent?) -> String {
        if let agent {
            let name = agent.writer.agentName
            if agent.writer.session.isEmpty { return "\(name) has no conversation yet: say something to it first. Nothing sent." }
            // On the store's queue, so what the save noted is there.
            let prepared = SeenStore.queue.sync { Document.prepare(path: path, text: text, yaml: yaml, date: Date(), to: agent.writer) }
            guard case .ready(let line, _, let sent, _) = prepared else { return stopped(prepared) }
            return words(deliver(line, to: agent), name, sent, beside: true)
        }
        let origin = RemoteOrigin.of(path)
        if let origin, origin.oneWay { return "Nothing sent: this is a one-way copy from the \(origin.mac), your saves never reach it." }
        let prepared = SeenStore.queue.sync { Document.prepare(path: path, text: text, yaml: yaml, date: Date(), remote: origin) }
        switch prepared {
        case .stop: return stopped(prepared)
        case .remote(let handoff, let base, let sent):
            guard let origin else { return stopped(prepared) }
            let reply = Remote.deliver(handoff, origin: origin, base: base)
            return words(reply.outcome, reply.writer?.agentName ?? "the agent", sent)
        case .ready(let line, let writer, let sent, let base):
            // As `Document.handOff`: a session of the other Mac that made this text first, else the writer here.
            if let away = Remote.deliverAway(line: line, path: path, base: base, chosen: writer) {
                return words(away.outcome, away.writer?.agentName ?? "the agent", sent)
            }
            guard let writer, writer.mac == nil else {
                return words(.needsSession("Plain does not know which session wrote this file."), "", sent)
            }
            if writer.agent == "claude", Rex.executable() == nil { return "Nothing sent: Plain reaches a Claude through Rex, which is not on this Mac." }
            return words(Delivery.deliver(line, to: writer), writer.agentName, sent)
        }
    }

    private static func deliver(_ line: String, to agent: Agent) -> Delivery.Outcome {
        let writer = agent.writer
        guard let block = writer.rexBlock, let session = writer.rexSession else { return .needsSession("Its pane is gone.") }
        if writer.agent == "claude" { return Delivery.type(line, in: block, writer) }
        // Looked at again right before: the same Codex, on the same conversation, with no question open.
        guard let now = self.agent(in: block, session: session, file: writer.path), now.writer.pid == writer.pid,
              now.writer.session == writer.session, CodexThreads.isOpen(writer.session, home: writer.home) else {
            return .needsSession("The Codex in that pane is on another conversation now.")
        }
        guard !now.asks else { return .held("Codex is waiting on a question in its pane. Nothing sent: answer it, then press again.") }
        return Delivery.toCodex(line, writer)
    }

    private static func stopped(_ prepared: Document.Prepared) -> String {
        if case .stop(let why) = prepared { return why }
        return "Nothing sent: Plain could not send this file."
    }

    private static func words(_ outcome: Delivery.Outcome, _ name: String, _ sent: String, beside: Bool = false) -> String {
        switch outcome {
        case .sent(Delivery.reopened): return "\(Delivery.reopened): \(sent)"
        case .sent: return "Sent to \(name): \(sent)"
        case .held(let why): return why.hasPrefix("The line is typed") ? "Not sent, look there: \(why)" : why
        case .needsSession(let why):
            // Only Rex has tabs Plain can look in.
            let looked = !beside && ProcessInfo.processInfo.environment["REX_BLOCK"] != nil
            return "Nothing sent: \(looked ? "no agent in this tab. " : "")\(why)"
        }
    }
}
