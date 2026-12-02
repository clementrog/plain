import AppKit

/// The end of an agent's turn, as its Stop hook saw it. A send is done when the turn that took its
/// line ended: the turn's transcript, as it was then, holds the handoff file's path in what the agent
/// was given. The path is unique (its name holds the time), so no session id or folder is needed,
/// and a session the sheet opened is found the same way.
struct StopRecord: Codable, Equatable {
    /// "claude" or "codex".
    var agent: String
    var session: String
    /// The agent's transcript: Claude's conversation file, Codex's rollout.
    var transcript: String
    /// Its size in bytes when the turn ended: only what was there then counts. A line queued while the
    /// turn ran and taken up after it is written later, so an earlier turn's stop never counts for it.
    var size: Int64
    var cwd: String?
    /// When, in seconds since 1970.
    var time: Double
}

enum Turns {
    static var file: URL { Handoff.folder.appendingPathComponent("stops.jsonl") }
    /// How far back from the turn's end the path is looked for.
    static let window: Int64 = 2_000_000

    // MARK: The hook

    /// `Plain --record-stop [claude|codex]`, run by the agent at the end of each turn (its Stop hook),
    /// with the hook's JSON on stdin. Prints nothing and always succeeds, as `--record-write`.
    static func runHook(_ arguments: [String]) -> Int32 {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if let record = parse(input, agent: arguments.first, now: Date()),
           let line = try? JSONEncoder.sorted.encode(record) {
            Writers.append(lines: [line + Data("\n".utf8)], to: file, lock: "stops.lock")
        }
        // The files the turn's last message links to: see `Links`.
        Links.append(Links.parse(input, agent: arguments.first, environment: ProcessInfo.processInfo.environment, now: Date()))
        return 0
    }

    /// The stop in one hook call: both agents give `session_id`, `transcript_path` and `cwd`.
    static func parse(_ data: Data, agent named: String?, now: Date) -> StopRecord? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let session = object["session_id"] as? String, !session.isEmpty,
              let transcript = object["transcript_path"] as? String, transcript.hasPrefix("/") else { return nil }
        var info = stat()
        let size = stat(transcript, &info) == 0 ? Int64(info.st_size) : 0
        return StopRecord(agent: named == "codex" ? "codex" : "claude", session: session, transcript: transcript, size: size,
                          cwd: object["cwd"] as? String, time: now.timeIntervalSince1970)
    }

    // MARK: Which send a turn took

    /// The turn that ended took this handoff: its path is in what the agent was given, in the
    /// transcript up to the turn's end.
    static func took(_ handoff: String, _ stop: StopRecord) -> Bool {
        guard stop.size > 0, let handle = FileHandle(forReadingAtPath: stop.transcript) else { return false }
        defer { try? handle.close() }
        let start = max(0, stop.size - window)
        guard (try? handle.seek(toOffset: UInt64(start))) != nil,
              let data = try? handle.read(upToCount: Int(stop.size - start)) else { return false }
        // Only lines holding the file's name are decoded; the path itself is then looked for in what was given.
        let name = Data((handoff as NSString).lastPathComponent.utf8)
        var took = false
        data.split(separator: UInt8(ascii: "\n")).forEach { line in
            guard !took, line.range(of: name) != nil,
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { return }
            took = given(object).contains { $0.contains(handoff) }
        }
        return took
    }

    /// What the agent was given, in one line of its transcript. Claude: a user message's text (never
    /// a tool's result), or a queued line a turn took up (`remove` because `absorbed_mid_turn`; one
    /// only queued, `enqueue`, was not given yet). Codex: a user message.
    static func given(_ object: [String: Any]) -> [String] {
        switch object["type"] as? String {
        case "user":
            guard let message = object["message"] as? [String: Any] else { return [] }
            if let text = message["content"] as? String { return [text] }
            return (message["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        case "queue-operation":
            guard object["operation"] as? String == "remove", object["reason"] as? String == "absorbed_mid_turn" else { return [] }
            return (object["content"] as? String).map { [$0] } ?? []
        case "response_item":
            guard let payload = object["payload"] as? [String: Any], payload["type"] as? String == "message",
                  payload["role"] as? String == "user" else { return [] }
            return (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        default:
            return []
        }
    }

    /// Where a read of a record is: the file (its inode) and the offset in it.
    struct Place: Equatable {
        var file: UInt64 = 0
        var offset: UInt64 = 0
    }

    /// Where a record ends now: a place from which nothing already there is read.
    static func end(of url: URL) -> Place {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return Place() }
        return Place(file: UInt64(info.st_ino), offset: UInt64(info.st_size))
    }

    /// The whole lines of a record from `place` on, and where the next read starts: after the last
    /// line break. A record replaced by another file (its older half dropped, or deleted and made
    /// again) is read from its start.
    static func lines(of url: URL, from place: inout Place) -> [Data] {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return [] }
        let size = UInt64(info.st_size)
        if UInt64(info.st_ino) != place.file || size < place.offset { place = Place(file: UInt64(info.st_ino), offset: 0) }
        var offset = place.offset
        defer { place.offset = offset }
        guard size > offset, let handle = FileHandle(forReadingAtPath: url.path) else { return [] }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: Int(size - offset)),
              let last = data.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        offset += UInt64(last - data.startIndex + 1)
        return data[data.startIndex...last].split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    static func stops(_ lines: [Data]) -> [StopRecord] {
        lines.compactMap { try? JSONDecoder().decode(StopRecord.self, from: $0) }
    }

    // MARK: Waiting on the other Mac

    /// `Plain --wait-turn <handoff> [<file>]`, which the other Mac's Plain runs over ssh after a send
    /// that went from there: waits until the turn that took that handoff ended, or the agent wrote the
    /// file, here, and prints `{"ended":"stop"}` or `{"ended":"write"}`. Only then exit 0. Records made
    /// since the handoff file was written count, already there or still to come; Plain's own clock
    /// on this Mac, so the two Macs' clocks never meet. Gives up after `limit`, exit 3.
    static func runWait(_ arguments: [String], limit: TimeInterval = 30 * 60, every: TimeInterval = 1) -> Int32 {
        guard let handoff = arguments.first, handoff.hasPrefix("/") else { return 2 }
        let since = ((try? FileManager.default.attributesOfItem(atPath: handoff))?[.modificationDate] as? Date)?.timeIntervalSince1970
            ?? Date().timeIntervalSince1970
        let path = arguments.dropFirst().first.map { SeenStore.path(of: URL(fileURLWithPath: $0)) }
        var stopsAt = Place(), writesAt = Place()
        let end = Date().addingTimeInterval(limit)
        while true {
            if stops(lines(of: file, from: &stopsAt)).contains(where: { $0.time >= since - 1 && took(handoff, $0) }) {
                print(#"{"ended":"stop"}"#)
                return 0
            }
            if let path {
                let writes = lines(of: Writers.file, from: &writesAt).compactMap { try? JSONDecoder().decode(WriterRecord.self, from: $0) }
                if writes.contains(where: { $0.path == path && $0.time > since }) {
                    print(#"{"ended":"write"}"#)
                    return 0
                }
            }
            guard Date() < end else { return 3 }
            Thread.sleep(forTimeInterval: every)
        }
    }
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

/// While a send is pending or at work, Plain reads the record of stops once a second and ends the
/// sends whose turn ended. Nothing runs while no send waits.
@MainActor enum TurnWatch {
    private static var timer: Timer?
    private static var place = Turns.Place()
    private static var reading = false
    static var interval: TimeInterval = 1

    /// The handoffs waited on, and their documents.
    private static func waiting() -> [(Document, String)] {
        NSDocumentController.shared.documents.compactMap { $0 as? Document }.flatMap { document in
            [document.pendingWork?.handoff, document.agentWork?.handoff].compactMap { $0 }.map { (document, $0) }
        }
    }

    /// Called whenever a send begins, goes, or ends.
    static func update() {
        let any = NSDocumentController.shared.documents.contains { ($0 as? Document).map { $0.pendingWork != nil || $0.agentWork != nil } ?? false }
        if any, timer == nil {
            // Stops recorded before this are not this send's.
            place = Turns.end(of: Turns.file)
            timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { poll() } }
        } else if !any {
            timer?.invalidate()
            timer = nil
        }
    }

    static func poll() {
        guard !reading else { return }
        let waits = waiting()
        guard !waits.isEmpty else { return update() }
        reading = true
        var at = place
        let handoffs = Set(waits.map(\.1))
        DispatchQueue.global(qos: .utility).async {
            let stops = Turns.stops(Turns.lines(of: Turns.file, from: &at))
            let ended = handoffs.filter { handoff in stops.contains { Turns.took(handoff, $0) } }
            DispatchQueue.main.async {
                place = at
                reading = false
                for (document, handoff) in waiting() where ended.contains(handoff) { document.agentTurnEnded(handoff: handoff) }
            }
        }
    }
}

/// After a send that went from the other Mac: `ssh <that Mac> 'Plain --wait-turn <handoff> <file>'`,
/// in a process of its own (not the 20 s ssh of the send), until that Mac's Plain says the turn ended.
/// Anything else (ssh lost, an older Plain there, no answer) is not an end: one more try 30 s later,
/// then the sign stays until the synced write comes in or 30 minutes pass.
@MainActor final class RemoteTurn {
    private static var running: [String: RemoteTurn] = [:]
    /// For the checks: the command a wait runs, in place of ssh.
    static var launch: (String, String, String) -> Process = { host, handoff, file in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=30", host,
                             Remote.script(["--wait-turn", handoff, file])]
        return process
    }
    static var retryAfter: TimeInterval = 30
    static var cap: TimeInterval = 30 * 60

    private weak var document: Document?
    private let handoff: String, host: String, file: String
    private var process: Process?
    private var tries = 0
    private var stopped = false
    private var capTimer: Timer?

    /// Whether a wait runs for this handoff, for the checks.
    static func isWaiting(_ handoff: String) -> Bool { running[handoff] != nil }

    static func start(for document: Document, handoff: String, origin: RemoteOrigin) {
        running[handoff]?.stop()
        let turn = RemoteTurn(document: document, handoff: handoff, host: origin.host, file: origin.path)
        running[handoff] = turn
        turn.capTimer = Timer.scheduledTimer(withTimeInterval: cap, repeats: false) { [weak turn] _ in
            MainActor.assumeIsolated { turn?.finish() }
        }
        turn.run()
    }

    /// The send ended otherwise, the tab closed, or a new send took its place.
    static func stop(_ handoff: String) { running[handoff]?.stop() }

    private init(document: Document, handoff: String, host: String, file: String) {
        self.document = document
        self.handoff = handoff
        self.host = host
        self.file = file
    }

    /// The only answer that ends the wait: exit 0 and `{"ended":…}`.
    nonisolated static func confirmed(_ output: Data, status: Int32) -> Bool {
        guard status == 0, let object = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] else { return false }
        return object["ended"] as? String == "stop" || object["ended"] as? String == "write"
    }

    private func run() {
        guard !stopped else { return }
        tries += 1
        let process = Self.launch(host, handoff, file)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let ok = Self.confirmed(data, status: ended.terminationStatus)
            DispatchQueue.main.async { self?.answered(ok) }
        }
        self.process = process
        do { try process.run() } catch { answered(false) }
    }

    /// Confirmed: the send ends. Not: one more try, then only the synced write or the cap ends it.
    private func answered(_ ok: Bool) {
        guard !stopped else { return }
        if ok { return finish() }
        guard tries < 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryAfter) { [weak self] in self?.run() }
    }

    private func finish() {
        let document = self.document
        stop()
        document?.agentTurnEnded(handoff: handoff)
    }

    private func stop() {
        stopped = true
        capTimer?.invalidate()
        if process?.isRunning == true { process?.terminate() }
        if Self.running[handoff] === self { Self.running[handoff] = nil }
    }
}
