import Foundation

/// Send to Agent for a copy of a file that lives on the configured other Mac. A file an agent there
/// wrote reaches the local Mac as a copy, at another path:
/// - rex-float's Files pane keeps a synced copy in `~/.cache/rex-remote/<that Mac>/<real path>`, both
///   ways, every 2 s;
/// - a link clicked in a Rex pane downloads a one-way copy to `~/Downloads/Rex/…`, tagged with
///   `com.superlogical.rex.remote-file` (its source path and host). Saves there never go back.
/// The record of who wrote the file, the agent's process and its Rex pane are all on that Mac, so the
/// send runs there. This Mac writes a handoff with the user's diff and notes and sends it over ssh to
/// that Mac's Plain (`Plain --deliver`), which delivers it as it would its own. When no session there
/// can take it, the sheet's choice runs there too (`Plain --open-session`). Nothing starts on this Mac
/// for a copy.
struct RemoteOrigin: Equatable {
    /// The other Mac's ssh name, and its name for the words Plain shows.
    var host: String
    var mac: String
    /// The real path of the file on that Mac.
    var path: String
    /// A Rex download: saves in this copy never reach the other Mac.
    var oneWay: Bool

    static let tag = "com.superlogical.rex.remote-file"

    /// The ssh host, display name and Rex folder name. The checks supply their own configuration.
    nonisolated(unsafe) static var otherMac: () -> (host: String, mac: String, rex: String)? = {
        guard !Checks.running, let setting = UserDefaults.standard.dictionary(forKey: "OtherMac"),
              let host = setting["host"] as? String, !host.isEmpty,
              let name = setting["name"] as? String, !name.isEmpty,
              let rex = setting["rex"] as? String, !rex.isEmpty else { return nil }
        return (host, name, rex)
    }

    /// Settings > Agents > Your other Mac. Nil takes it out. A check run stores nothing.
    static func setOtherMac(_ new: (host: String, mac: String, rex: String)?) {
        if Checks.running {
            otherMac = { new }
        } else if let new {
            UserDefaults.standard.set(["host": new.host, "name": new.mac, "rex": new.rex], forKey: "OtherMac")
        } else {
            UserDefaults.standard.removeObject(forKey: "OtherMac")
        }
    }

    /// The Rex folder name of a Mac with this name: rex-float writes a dash for what it keeps out of a folder's name.
    static func rexFolder(forName name: String) -> String {
        name.replacingOccurrences(of: #"[^\w.-]"#, with: "-", options: .regularExpression)
    }

    /// rex-float's folder of synced copies on this Mac.
    nonisolated(unsafe) static var mirror = NSHomeDirectory() + "/.cache/rex-remote/"
    /// Where Rex puts the files it downloads. A tag is trusted only there: a file from elsewhere with
    /// the same tag must not make Plain reach into the other Mac.
    nonisolated(unsafe) static var downloads = NSHomeDirectory() + "/Downloads/Rex/"

    /// Where the file at this (real) path comes from, when it is a copy of the other Mac's.
    static func of(_ path: String) -> RemoteOrigin? {
        guard let other = otherMac() else { return nil }
        if path.hasPrefix(mirror) {
            let rest = path.dropFirst(mirror.count)
            guard let slash = rest.firstIndex(of: "/"), rest[..<slash] == other.rex,
                  rest.index(after: slash) < rest.endIndex else { return nil }
            return RemoteOrigin(host: other.host, mac: other.mac, path: String(rest[slash...]), oneWay: false)
        }
        if path.hasPrefix(downloads) {
            let rest = path.dropFirst(downloads.count)
            guard let slash = rest.firstIndex(of: "/"), rest[..<slash] == "rex-\(other.rex)",
                  let source = downloadSource(path) else { return nil }
            return RemoteOrigin(host: other.host, mac: other.mac, path: source, oneWay: true)
        }
        return nil
    }

    /// The source path Rex tagged a download with, or nil.
    private static func downloadSource(_ path: String) -> String? {
        let size = getxattr(path, tag, nil, 0, 0, 0)
        guard size > 0, size < 65_536 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, tag, $0.baseAddress, size, 0, 0) }
        guard read == size, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let source = object["source"] as? [String: Any], let real = source["path"] as? String,
              real.hasPrefix("/"), Handoff.fitsInLine(real) else { return nil }
        return real
    }
}

/// The calls to the other Mac's Plain, and what that Plain does with them.
enum Remote {
    /// The installed Plain. The checks put another executable in its place.
    nonisolated(unsafe) static var plains = ["/Applications/Plain.app/Contents/MacOS/Plain"]

    /// One word for the remote shell, quoted.
    static func quote(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The command line the other Mac's shell runs: the first Plain there, with these arguments.
    static func script(_ arguments: [String]) -> String {
        let args = arguments.map(quote).joined(separator: " ")
        return "for p in \(plains.joined(separator: " ")); do if [ -x \"$p\" ]; then exec \"$p\" \(args); fi; done; "
            + "echo 'no Plain' >&2; exit 127"
    }

    static func ssh(_ host: String, _ script: String, input: Data? = nil, connectTimeout: Int = 8) -> Result {
        Delivery.runner(Command(tool: "ssh", arguments: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=\(connectTimeout)", host, script], input: input))
    }

    /// Whether ssh gets in, within seconds and without a question. Off the main thread.
    static func isReachable(_ host: String) -> Bool { ssh(host, "true", connectTimeout: 4).status == 0 }

    /// What the other Mac's Plain answered.
    struct Reply {
        var outcome: Delivery.Outcome
        /// The line it typed, or would: it points at the handoff file there.
        var line: String?
        var writer: WriterRecord?
        /// Where a new session starts by default: the writer's folder, else the file's repository there.
        var folder: String?
    }

    /// Hands the handoff text to the other Mac's Plain, which delivers it there. `base`: the
    /// fingerprint of the version the user started editing from (the agent's last write, as synced here),
    /// so the Plain there picks the session that wrote that version, not the one it last showed.
    static func deliver(_ handoff: String, origin: RemoteOrigin, base: String?) -> Reply {
        reply(ssh(origin.host, script(["--deliver", origin.path] + (base.map { [$0] } ?? [])), input: Data(handoff.utf8)), origin)
    }

    private static func reply(_ result: Result, _ origin: RemoteOrigin) -> Reply {
        if let refusal = refusal(result, origin) { return Reply(outcome: .held(refusal)) }
        guard let object = result.json, let outcome = object["outcome"] as? String, let words = object["words"] as? String else {
            return Reply(outcome: .held("The \(origin.mac)'s Plain gave no answer Plain can read. Nothing sent."))
        }
        let writer = (object["writer"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode(WriterRecord.self, from: $0) }
        let on = " on the \(origin.mac)"
        let parsed: Delivery.Outcome = switch outcome {
        // Its session may run on the Mac that asked: its words already say where.
        case "sent": .sent(writer?.mac == nil ? words + on : words)
        case "needsSession": .needsSession(words)
        default: .held(words)
        }
        let line = object["line"] as? String
        // No line, no session to start: the sheet would have nothing to give it.
        if case .needsSession = parsed, line == nil { return Reply(outcome: .held(words + " Nothing sent.")) }
        return Reply(outcome: parsed, line: line, writer: writer, folder: object["folder"] as? String)
    }

    /// A file of this Mac whose text no session here is known to have made: the other Mac's Plain is asked
    /// first, with the path and the text's fingerprint only, whether a session there made that very text
    /// at the same path (a project kept on both Macs). Only then the handoff goes there, with a line that
    /// says the file to work on is on this Mac. Nil: no such session, or no answer, and nothing was sent.
    /// A session there that took the file is remembered here, with its Mac: the text it makes next, over
    /// ssh, is recorded on neither Mac. `chosen`: the session this Mac's records pick, here or there; a
    /// send of the file that went to it since decides.
    struct Away {
        var outcome: Delivery.Outcome
        var writer: WriterRecord?
        /// The handoff file there.
        var handoff: String?
        var origin: RemoteOrigin
    }

    static func deliverAway(line: String, path: String, base: String?, chosen: WriterRecord?) -> Away? {
        // Only in the home folder, where a path names the same project on both Macs: /tmp does not.
        guard path.hasPrefix(NSHomeDirectory() + "/"), let other = RemoteOrigin.otherMac(), let file = Handoff.handoffPath(inLine: line),
              let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        let origin = RemoteOrigin(host: other.host, mac: other.mac, path: path, oneWay: false)
        let there = chosen?.mac == other.host ? chosen : nil
        var session = there?.session
        if let base, Writers.matched(path, base: base) == nil {
            let asked = ssh(other.host, script(["--owner", path, base]), connectTimeout: 2)
            if there != nil, asked.status == 255 {
                return Away(outcome: .held("Couldn't reach the \(other.mac). Nothing sent."), origin: origin)
            }
            if asked.status == 0, let time = asked.json?["time"] as? Double, !(chosen?.isSend == true && chosen!.time > time) { session = "" }
        }
        // "": the one that made the text.
        guard let session else { return nil }
        let result = ssh(other.host, script(["--deliver", path, base ?? "", "away"] + (session.isEmpty ? [] : [session])), input: Data(text.utf8))
        // No answer: the line may have reached the session there before the connection dropped. A
        // session started here then would do the same work twice.
        guard result.status == 0, result.json?["outcome"] is String else {
            return Away(outcome: .held("The \(other.mac) gave no answer: the session there may have got it. Look there before you press again."),
                        origin: origin)
        }
        let reply = self.reply(result, origin)
        if case .sent = reply.outcome, var writer = reply.writer {
            writer.path = path
            writer.mac = other.host
            Links.sent(writer)
        }
        return Away(outcome: reply.outcome, writer: reply.writer, handoff: reply.line.flatMap(Handoff.handoffPath(inLine:)), origin: origin)
    }

    /// `Plain --owner <file> <fingerprint>`: whether a session here made that text of the file, and when.
    static func runOwner(_ arguments: [String]) -> Int32 {
        guard arguments.count == 2, arguments[0].hasPrefix("/"), !arguments[1].isEmpty else { return 2 }
        print(ownerHere(path: arguments[0], base: arguments[1]))
        return 0
    }

    static func ownerHere(path: String, base: String) -> String {
        guard RemoteOrigin.otherMac() != nil,
              let writer = Writers.matched(SeenStore.path(of: URL(fileURLWithPath: path)), base: base) else { return "{}" }
        return encode(["time": writer.time])
    }

    /// The sheet's choice, run on the other Mac. The words Plain shows, or why nothing opened.
    static func openSession(_ kind: HandoffChoice.Kind, folder: String, line: String, origin: RemoteOrigin,
                            base: String?) -> (opened: Bool, words: String) {
        let word = kind == .resume ? "resume" : kind == .newCodex ? "codex" : "claude"
        let result = ssh(origin.host, script(["--open-session", word, folder, origin.path, line] + (base.map { [$0] } ?? [])))
        if let refusal = refusal(result, origin) { return (false, refusal) }
        if result.json?["rexMissing"] as? Bool == true {
            return (false, "Rex is not installed on the \(origin.mac). Nothing sent. The handoff file is kept.")
        }
        guard let opened = result.json?["opened"] as? String else { return (false, "Rex did not open the tab on the \(origin.mac). Nothing sent.") }
        return (true, opened + " on the \(origin.mac)")
    }

    /// Why the call did not reach a Plain that understood it, or nil when it did.
    private static func refusal(_ result: Result, _ origin: RemoteOrigin) -> String? {
        switch result.status {
        case 0: return nil
        case 255: return "Couldn't reach the \(origin.mac). Nothing sent."
        case 127: return "Plain isn't installed on the \(origin.mac). Nothing sent."
        case 2 where result.output.contains("unknown command"):
            return "The \(origin.mac)'s Plain is older than this one: install the new Plain there. Nothing sent."
        default: return "The \(origin.mac)'s Plain failed (\(result.firstError ?? "exit \(result.status)")). Nothing sent."
        }
    }

    /// Asks the other Mac to sync the file a download was made of: rex-float copies it to this Mac's
    /// mirror and opens that copy here, then keeps both in step. It runs on there, detached.
    static func startSync(_ origin: RemoteOrigin) -> Result {
        let path = quote(origin.path)
        return ssh(origin.host, "[ -f \(path) ] || exit 3; [ -x \"$HOME/bin/rex-float\" ] || exit 127; "
                   + "REX_FLOAT_QUIET_OPEN=1 nohup \"$HOME/bin/rex-float\" sync \(path) >/dev/null 2>&1 </dev/null &")
    }

    // MARK: On the Mac that owns the file

    /// `Plain --deliver <path> [<base>]`, the handoff text on stdin: saves it here, picks the session
    /// that wrote the version the user started editing from (`base`, its fingerprint), else the last to write
    /// the file, delivers the line, and prints what happened as JSON. Runs no app.
    static func runDeliver(_ arguments: [String]) -> Int32 {
        guard (1...2).contains(arguments.count) || (3...4).contains(arguments.count) && arguments[2] == "away", arguments[0].hasPrefix("/") else {
            print("usage: Plain --deliver <file> [<base fingerprint> [away [<session>]]]  (the handoff text on stdin)")
            return 2
        }
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        print(deliverHere(path: arguments[0], handoff: text, base: arguments.count > 1 ? arguments[1] : nil,
                          away: arguments.count > 2, session: arguments.count > 3 ? arguments[3] : nil, date: Date()))
        return 0
    }

    /// Pick the writer of the version the user started editing from. This Mac may have last shown
    /// an older version from another session.
    static func writer(of path: String, base: String?) -> WriterRecord? {
        Writers.choose(Writers.candidates(of: path, here: true), base: base)
    }

    static func deliverHere(path given: String, handoff: String, base: String?, away isAway: Bool = false, session: String? = nil, date: Date) -> String {
        let path = SeenStore.path(of: URL(fileURLWithPath: given))
        // Away: the file is on the other Mac, and only a session that made that very text may take it, or
        // the one named, which the file was sent to before.
        let away = isAway ? RemoteOrigin.otherMac() : nil
        let chosen = isAway ? nil : Writers.choose(Writers.candidates(of: path), base: base)
        // One on the other Mac is never started here.
        let writer = !isAway ? (chosen?.mac == nil ? chosen : nil)
            : session.map { id in Writers.candidates(of: path, here: true).last { $0.session == id } } ?? Writers.matched(path, base: base ?? "")
        if isAway, away == nil || writer == nil {
            return encode(["outcome": "held", "words": "No session here wrote that file."])
        }
        let handoff = away.map { Handoff.elsewhere(handoff, host: $0.host, mac: $0.mac) } ?? handoff
        var answer: [String: Any] = ["folder": writer?.cwd ?? Document.projectFolder(of: path)]
        if let writer, let data = try? JSONEncoder().encode(writer), let object = try? JSONSerialization.jsonObject(with: data) {
            answer["writer"] = object
        }
        guard Handoff.fitsInLine(path), let saved = try? Handoff.save(handoff, for: path, date: date), Handoff.fitsInLine(saved) else {
            answer["outcome"] = "held"
            answer["words"] = "Plain could not write the handoff file on this Mac."
            return encode(answer)
        }
        let line = Handoff.line(file: path, handoff: saved, on: away.map { "\($0.mac) (ssh \($0.host))" })
        answer["line"] = line
        // A copy of this Mac's file opened on the other Mac goes where the file itself would from here:
        // the session may be on that Mac.
        let there = isAway ? nil : deliverAway(line: line, path: path, base: base, chosen: chosen)
        if let there {
            answer["writer"] = nil
            if case .sent = there.outcome, var writer = there.writer {
                writer.mac = there.origin.host
                answer["writer"] = (try? JSONEncoder().encode(writer)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
                answer["line"] = there.handoff.map { Handoff.line(file: path, handoff: $0) }
            }
        }
        let outcome = there.map { away -> Delivery.Outcome in
            guard case .needsSession(let why) = away.outcome else { return away.outcome }
            return .needsSession("On the \(away.origin.mac): \(why)")
        } ?? writer.map { Delivery.deliver(line, to: $0) } ?? .needsSession("Plain does not know which session wrote this file.")
        switch outcome {
        case .sent(let words): answer["outcome"] = "sent"; answer["words"] = words
        case .held(let words): answer["outcome"] = "held"; answer["words"] = words
        case .needsSession(let words):
            let available = Rex.executable() != nil
            answer["outcome"] = available ? "needsSession" : "held"
            answer["words"] = available ? words : "Rex is not installed on the Mac that owns this file. Nothing sent. The handoff file is kept."
        }
        return encode(answer)
    }

    /// `Plain --open-session <resume|claude|codex> <folder> <file> <line>`: the sheet's choice, here.
    static func runOpenSession(_ arguments: [String]) -> Int32 {
        guard (4...5).contains(arguments.count), ["resume", "claude", "codex"].contains(arguments[0]), arguments[1].hasPrefix("/") else {
            print("usage: Plain --open-session <resume|claude|codex> <folder> <file> <line> [<base fingerprint>]")
            return 2
        }
        print(openHere(kind: arguments[0], folder: arguments[1], path: arguments[2], line: arguments[3],
                       base: arguments.count > 4 ? arguments[4] : nil))
        return 0
    }

    static func openHere(kind word: String, folder: String, path given: String, line: String, base: String? = nil) -> String {
        guard Rex.executable() != nil else { return encode(["rexMissing": true]) }
        let path = SeenStore.path(of: URL(fileURLWithPath: given))
        let writer = writer(of: path, base: base)
        let kind: HandoffChoice.Kind = word == "resume" ? .resume : word == "codex" ? .newCodex : .newClaude
        let opened = HandoffChoice(kind: kind, folder: folder).open(writer: writer, line: line, path: path)
        return encode(opened.map { ["opened": $0] } ?? [:])
    }

    private static func encode(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// A Rex download opened here is a one-way copy: Plain asks the other Mac to sync the real file
/// instead (rex-float opens the synced copy here), and closes the download's tab once that copy is
/// open, unless the download was edited in the meantime. When the sync cannot start, the tab stays and says so.
@MainActor enum RemoteCopy {
    private final class Waiting {
        weak var document: Document?
        /// Its text when it opened: a save since leaves no edit mark, but the text differs.
        let text: String
        init(_ document: Document) { self.document = document; text = document.content.snapshot() }
    }
    /// The downloads waiting for their synced copy, by the real path there.
    private static var waiting: [String: Waiting] = [:]
    /// The checks run it, with ssh answered by them.
    static var inChecks = false

    /// Every open, a tab already open too: rex-float opens the synced copy again when it is.
    static func opened(_ document: Document, wasOpen: Bool) {
        guard !Checks.running || inChecks, let url = document.fileURL,
              let origin = RemoteOrigin.of(SeenStore.path(of: url)) else { return }
        guard origin.oneWay else {
            guard let entry = waiting.removeValue(forKey: origin.path), let download = entry.document, download !== document else { return }
            if !download.isDocumentEdited && download.content.snapshot() == entry.text {
                download.close()
            } else {
                download.showHandoff("Your edits in this copy stay on this Mac: the \(origin.mac)'s file is in its own tab now.", .warning)
            }
            return
        }
        guard !wasOpen else { return }
        waiting[origin.path] = Waiting(document)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Remote.startSync(origin)
            guard result.status != 0 else { return }
            let why = switch result.status {
            case 3: "the file is gone from the \(origin.mac)"
            case 127: "rex-float isn't on the \(origin.mac)"
            case 255: "couldn't reach the \(origin.mac)"
            default: "the sync didn't start"
            }
            DispatchQueue.main.async {
                waiting.removeValue(forKey: origin.path)
                document.showHandoff("A one-way copy from the \(origin.mac): your saves stay on this Mac (\(why)).", .warning)
            }
        }
    }
}
