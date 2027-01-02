import CryptoKit
import Foundation

/// Plain's two hooks in each Claude Code and Codex account of this Mac: what state they are in, putting them in, taking
/// them out. Settings > Agents and `Plain --agents` come here. Off the main thread: it reads and writes files.
///
/// The file is the person's, and agents write it too. Plain's entry goes into the text as it is: every other byte stays.
enum AgentHooks {
    enum Agent: String {
        case claude, codex
        var name: String { self == .claude ? "Claude Code" : "Codex" }
        /// Where this agent reads its hooks, in the account's folder.
        var file: String { self == .claude ? "settings.json" : "hooks.json" }
    }

    enum State: Equatable {
        case ready
        /// In place, with what the person still has to do.
        case almost(String)
        /// A hook is missing, is there twice, or runs a Plain that is gone. `add` puts that right.
        case notSetUp
        case needsRex
        case unreadable(String)
    }

    struct Account: Equatable {
        var agent: Agent
        /// `~/.claude`, `~/.claude-work`, `~/.codex`…
        var folder: URL
        var state: State
    }

    struct Answer {
        var done: Bool
        var title: String
        var words: String
    }

    private struct Stop: Error { var title: String?; var words: String }
    /// The file is there and is not what the agent reads. In a few words, for the account's line.
    fileprivate struct Unreadable: Error { var why: String }

    private struct Hook { var event: String; var flag: String; var matcher: String? }

    /// As in docs/manual.md, "Send to Agent: the hook".
    private static func hooks(of agent: Agent) -> [Hook] {
        [Hook(event: "PostToolUse", flag: "--record-write", matcher: agent == .claude ? "Edit|Write|MultiEdit|Bash" : "^apply_patch$"),
         Hook(event: "Stop", flag: "--record-stop", matcher: nil)]
    }

    // MARK: The accounts

    static func accounts() -> [Account] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []).sorted()
        return [Agent.claude, .codex].flatMap { agent in
            names.map { home.appendingPathComponent($0, isDirectory: true) }.filter { isAccount($0, of: agent) }
                .map { Account(agent: agent, folder: $0, state: state(of: agent, in: $0)) }
        }
    }

    /// Named as an account, and used by that agent: what it keeps there from its first session on. Other programs have
    /// folders with such names, some with a settings.json of their own.
    private static func isAccount(_ folder: URL, of agent: Agent) -> Bool {
        let named = WriterRecord(path: "", agent: agent.rawValue, session: "", cwd: "", home: folder.path, time: 0)
        return Accounts.label(of: named) != nil && (agent == .claude ? ["projects", ".claude.json"] : ["sessions", "auth.json"])
            .contains { FileManager.default.fileExists(atPath: folder.path + "/" + $0) }
    }

    private static func state(of agent: Agent, in folder: URL) -> State {
        do {
            let file = folder.appendingPathComponent(agent.file)
            let json = try JSONText(read(file), name: agent.file)
            let found = try hooks(of: agent).map { ($0, try entries($0, in: json)) }
            guard found.allSatisfy({ $1.count == 1 && $1[0].runs && $1[0].covers }) else { return .notSetUp }
            if agent == .codex {
                return found.allSatisfy { isTrusted($1[0], $0, in: folder) } ? .ready : .almost("Type /hooks in Codex to finish")
            }
            if let off = try json.member("disableAllHooks", of: json.root), json.string(off.value) == "true" {
                return .almost("Claude Code's hooks are turned off")
            }
            return Rex.executable() == nil ? .needsRex : .ready
        } catch {
            return .unreadable((error as? Unreadable)?.why ?? "Plain cannot read \(agent.file)")
        }
    }

    // MARK: In and out

    static func add(to account: Account) -> Answer {
        change(account) { json in
            guard let app = Bundle.main.executablePath, !app.contains("/AppTranslocation/") else {
                throw Stop(title: "Plain is not installed yet", words: "Move Plain to your Applications folder, open it from there, then set it up again.")
            }
            let plain = app.range(of: "^[A-Za-z0-9/._+-]+$", options: .regularExpression) != nil
                ? app : "'" + app.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
            for hook in hooks(of: account.agent) {
                json = try adding(hook, command: "\(plain) \(hook.flag) \(account.agent.rawValue)", agent: account.agent, to: json)
            }
        } answer: { changed in
            let state = state(of: account.agent, in: account.folder)
            let next = switch state {
            case .almost where account.agent == .codex: "Type /hooks in Codex, on this account, and trust Plain's two hooks. Codex skips them until then."
            case .almost(let why): why + ". Turn them on and Plain is ready."
            case .needsRex: "Sending to Claude Code also needs Rex, which is not on this Mac."
            default: changed ? "Sessions you start from now on tell Plain which files they write." : "Nothing was changed."
            }
            return Answer(done: true, title: "Plain is \(changed ? "" : "already ")set up in \(shown(account.folder))", words: next)
        }
    }

    static func remove(from account: Account) -> Answer {
        change(account) { json in
            for hook in hooks(of: account.agent) {
                while let last = try entries(hook, in: json).last { json = try removing(last, of: account.agent, from: json) }
            }
        } answer: { changed in
            changed ? Answer(done: true, title: "Plain is out of \(shown(account.folder))", words: "Your other settings there are as they were.")
                : Answer(done: true, title: "Plain is not in \(shown(account.folder))", words: "Nothing was changed.")
        }
    }

    /// Reads the account's file, changes its text, and writes it when it is not the same.
    private static func change(_ account: Account, _ edit: (inout JSONText) throws -> Void, answer: (Bool) -> Answer) -> Answer {
        let file = account.folder.appendingPathComponent(account.agent.file)
        let nothing = "Nothing was changed in \(shown(account.folder))"
        do {
            try guardChecks(file)
            let before = try read(file)
            var json = try JSONText(before, name: account.agent.file)
            let old = json.text
            try edit(&json)
            guard json.text != old else { return answer(false) }
            if let before { try keepCopy(before, of: account) }
            guard try replace(file, before, with: Data(json.text)) else {
                return Answer(done: false, title: nothing, words: "\(account.agent.file) changed meanwhile. Try again.")
            }
            return answer(true)
        } catch let stop as Stop {
            return Answer(done: false, title: stop.title ?? nothing, words: stop.words)
        } catch let error as Unreadable {
            return Answer(done: false, title: nothing, words: "\(error.why). Fix it, then try again.")
        } catch {
            return Answer(done: false, title: nothing, words: "Plain could not write \(account.agent.file): \(error.localizedDescription)")
        }
    }

    /// One whole entry, whatever was there. One that runs on every write is left as it is. One whose Plain is gone is given
    /// this one, in its place. The others go: a second one, and those that run on some writes only.
    private static func adding(_ hook: Hook, command: String, agent: Agent, to json: JSONText) throws -> JSONText {
        let found = try entries(hook, in: json)
        let keep = found.firstIndex { $0.runs && $0.covers } ?? found.firstIndex { $0.covers }
        if let extra = found.indices.last(where: { $0 != keep }) {
            return try adding(hook, command: command, agent: agent, to: removing(found[extra], of: agent, from: json))
        }
        guard !found.isEmpty else {
            let matcher = hook.matcher.map { "  \"matcher\": \"\($0)\",\n" } ?? ""
            let entry = "{\n\(matcher)  \"hooks\": [\n    {\n      \"type\": \"command\",\n      \"command\": \(JSONText.quoted(command)),\n"
                + "      \"timeout\": 5\n    }\n  ]\n}"
            func inside(_ text: String) -> String { "\n  " + text.replacingOccurrences(of: "\n", with: "\n  ") + "\n" }
            let list = "\"\(hook.event)\": [\(inside(entry))]"
            guard let hooks = try json.member("hooks", of: json.root) else { return try json.inserting("\"hooks\": {\(inside(list))}", in: json.root) }
            guard let event = try json.member(hook.event, of: hooks.value) else { return try json.inserting(list, in: hooks.value) }
            return try json.inserting(entry, in: event.value)
        }
        return found[0].runs ? json : try json.replacing(found[0].place, with: JSONText.quoted(command))
    }

    /// Codex knows each hook it trusts by its place. A group with others after it can stay, empty, to keep theirs. An entry
    /// with others after it in its own group cannot go without moving them.
    private static func removing(_ entry: Entry, of agent: Agent, from json: JSONText) throws -> JSONText {
        guard agent == .claude || entry.isLast else {
            throw Stop(title: nil, words: "In \(agent.file), another hook comes after Plain's in the same group. Codex would stop "
                + "running it until you trust it again in /hooks. Take Plain's out by hand, or move it to the end of its group.")
        }
        return try json.removing(entry.path, keepingPlaces: agent == .codex)
    }

    // MARK: Plain's entries

    private struct Entry {
        /// From the root: "hooks", the event, the group, its "hooks", the entry.
        var path: [Int]
        var command: String
        var place: Range<Int>
        var matcher: String?
        var values: [String: Any]
        /// Nothing comes after it in its group.
        var isLast: Bool
        /// It starts a Plain that is on this Mac, for this agent. Another copy than this one is fine.
        var runs: Bool
        /// It runs on every write the manual's entry runs on.
        var covers: Bool
    }

    private static func entries(_ hook: Hook, in json: JSONText) throws -> [Entry] {
        let agent: Agent = json.name == Agent.claude.file ? .claude : .codex
        guard let hooks = try json.member("hooks", of: json.root), let event = try json.member(hook.event, of: hooks.value) else { return [] }
        var found: [Entry] = []
        for (group, item) in try json.list(event.value).enumerated() {
            guard let inner = try json.member("hooks", of: item.value) else { continue }
            let group = (index: group, matcher: try json.member("matcher", of: item.value).flatMap { json.string($0.value) })
            let list = try json.list(inner.value)
            for (index, entry) in list.enumerated() {
                guard let command = try json.member("command", of: entry.value), let words = json.string(command.value),
                      words.range(of: #"(?is)plain.*\s\#(hook.flag)(?![\w-])"#, options: .regularExpression) != nil else { continue }
                found.append(Entry(path: [hooks.index, event.index, group.index, inner.index, index], command: words, place: command.value.place,
                                   matcher: group.matcher, values: json.object(entry.value), isLast: index == list.count - 1,
                                   runs: runs(words, hook, agent), covers: hook.event == "Stop" || covers(group.matcher, agent)))
            }
        }
        return found
    }

    private static func runs(_ command: String, _ hook: Hook, _ agent: Agent) -> Bool {
        let pattern = try! NSRegularExpression(pattern: #"(?:"([^"]+)"|'([^']+)'|((?:\\.|[^\s"'\\])+))\s+\#(hook.flag)\s+\#(agent.rawValue)(?![\w-])"#)
        guard let match = pattern.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) else { return false }
        var path = (1...3).compactMap { Range(match.range(at: $0), in: command) }.map { String(command[$0]) }[0]
        if match.range(at: 3).location != NSNotFound { path = path.replacingOccurrences(of: "\\", with: "") }
        for home in ["~/", "$HOME/", "${HOME}/"] where path.hasPrefix(home) { path = NSHomeDirectory() + "/" + path.dropFirst(home.count) }
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path)
    }

    /// As both agents read a matcher: nothing or a star is every tool, plain names are those tools, the rest is a pattern.
    private static func covers(_ matcher: String?, _ agent: Agent) -> Bool {
        guard let matcher, !matcher.isEmpty, matcher != "*" else { return true }
        let names = matcher.range(of: #"^[\w|]+$"#, options: .regularExpression) != nil ? matcher.split(separator: "|").map(String.init) : nil
        func runs(on tool: String) -> Bool { names?.contains(tool) ?? (tool.range(of: matcher, options: .regularExpression) != nil) }
        // Codex gives apply_patch these two other names.
        return agent == .claude ? ["Edit", "Write", "Bash"].allSatisfy(runs) : ["apply_patch", "Edit", "Write"].contains(where: runs)
    }

    /// Codex runs a hook only once the person trusted it in /hooks. It keeps that yes in `config.toml`, under the hook's
    /// place in `hooks.json`, with a hash of what the hook is: one that moved or changed has to be trusted again. This is
    /// Codex 0.177's own count (codex-rs/hooks/src/engine/discovery.rs). If a later Codex counts otherwise, a trusted
    /// hook shows as not trusted, never the other way. Only these tables are looked at.
    private static func isTrusted(_ entry: Entry, _ hook: Hook, in folder: URL) -> Bool {
        var handler: [String: Any] = ["type": "command", "command": entry.command, "async": entry.values["async"] as? Bool ?? false,
                                      "timeout": max(1, entry.values["timeout"] as? Int ?? 600)]
        handler["statusMessage"] = entry.values["statusMessage"] as? String
        let event = hook.event == "Stop" ? "stop" : "post_tool_use"
        var identity: [String: Any] = ["event_name": event, "hooks": [handler]]
        // Codex gives Stop no matcher, whatever the file says.
        if hook.event != "Stop" { identity["matcher"] = entry.matcher }
        guard let data = try? JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys, .withoutEscapingSlashes]),
              let config = try? String(contentsOf: folder.appendingPathComponent("config.toml"), encoding: .utf8) else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let lines = config.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // Codex names its folder by its real path, except ~/.codex when nothing set CODEX_HOME.
        return [SeenStore.path(of: folder), folder.path].contains { path in
            guard let header = lines.firstIndex(of: "[hooks.state.\"\(path)/hooks.json:\(event):\(entry.path[2]):\(entry.path[4])\"]") else { return false }
            let table = lines[(header + 1)...].prefix { !$0.hasPrefix("[") }
            // Turned off there, or anything else than plainly on.
            let off = table.contains { !$0.hasPrefix("#") && $0.contains("enabled")
                && $0.range(of: #"^enabled\s*=\s*true\s*(#.*)?$"#, options: .regularExpression) == nil }
            return table.contains("trusted_hash = \"sha256:\(hash)\"") && !off
        }
    }

    // MARK: The files

    /// Nil when there is no file.
    private static func read(_ file: URL) throws -> Data? {
        if let data = try? Data(contentsOf: file) { return data }
        var info = stat()
        guard lstat(file.path, &info) != 0, errno == ENOENT else { throw Unreadable(why: "Plain cannot read \(file.lastPathComponent)") }
        return nil
    }

    private static func shown(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    /// In one move, with the mode the file had. A link stays a link: the file it leads to is written. False when an agent
    /// or an editor wrote the file meanwhile: the move hands back what was there, and that goes back the same way.
    private static func replace(_ url: URL, _ before: Data?, with data: Data) throws -> Bool {
        let path = SeenStore.path(of: url)
        var info = stat()
        let mode = stat(path, &info) == 0 ? info.st_mode & 0o7777 : 0o644
        let draft = path + ".plain-\(getpid())"
        func failed() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // These files can hold keys: nobody else reads the draft either.
        guard FileManager.default.createFile(atPath: draft, contents: data, attributes: [.posixPermissions: 0o600]), chmod(draft, mode) == 0,
              renamex_np(draft, path, UInt32(before == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
            let error = failed()
            unlink(draft)
            if error.code == .EEXIST || error.code == .ENOENT { return false }
            throw error
        }
        guard before != nil else { return true }
        // What went in, and what it should have taken the place of. The last one written by others ends up in place.
        var put: Data? = data, expected = before
        while true {
            let out = try? Data(contentsOf: URL(fileURLWithPath: draft))
            if out == expected { break }
            guard renamex_np(draft, path, UInt32(RENAME_SWAP)) == 0 else { throw failed() }
            (put, expected) = (out, put)
        }
        unlink(draft)
        return put == data
    }

    /// The account's file as it was before Plain last wrote in it, in Plain's own folder.
    private static func keepCopy(_ data: Data, of account: Account) throws {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Plain").appendingPathComponent("Agents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "\(account.folder.lastPathComponent.dropFirst()) \(account.agent.file) before Plain's last change"
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// The checks run Plain Dev: it only writes in accounts that are outside the real home folder.
    private static func guardChecks(_ file: URL) throws {
        guard Bundle.main.bundleIdentifier != "com.clementrog.plain" else { return }
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir) + "/"
        guard !file.path.hasPrefix(home), !SeenStore.path(of: file).hasPrefix(home) else {
            throw Stop(title: "Plain Dev leaves your own accounts alone", words: "Use Plain, or a made-up home.")
        }
    }

    // MARK: In a terminal

    /// `Plain --agents`, `Plain --add-to-agent <folder>` and `Plain --remove-from-agent <folder>`.
    static func run(_ arguments: [String]) -> Int32 {
        let accounts = accounts()
        if arguments[0] == "--agents" {
            if accounts.isEmpty { print("No Claude Code or Codex account in your home folder.") }
            for account in accounts {
                let words = switch account.state {
                case .ready: "Ready"
                case .almost(let why): "Almost ready. \(why)"
                case .notSetUp: "Not set up"
                case .needsRex: "Needs Rex"
                case .unreadable(let why): "Cannot be set up. \(why)"
                }
                print("\(shown(account.folder))  \(account.agent.name)  \(words)")
            }
            return 0
        }
        guard arguments.count == 2 else {
            print("usage: Plain \(arguments[0]) <folder>, such as ~/.claude. Plain --agents lists them.")
            return 2
        }
        let path = URL(fileURLWithPath: (arguments[1] as NSString).expandingTildeInPath).standardizedFileURL.path
        guard let account = accounts.first(where: { $0.folder.path == path }) else {
            print("\(arguments[1]) is not a Claude Code or Codex account. Plain --agents lists them.")
            return 1
        }
        let answer = arguments[0] == "--add-to-agent" ? add(to: account) : remove(from: account)
        print("\(answer.title). \(answer.words)")
        return answer.done ? 0 : 1
    }
}

// MARK: The text of a JSON file

/// A JSON text and where each thing is in it, so that an entry goes in or out and every other byte stays.
private struct JSONText {
    struct Node {
        /// Its first byte: { [ " or that of a number or a word.
        var kind: UInt8
        var place: Range<Int>
        /// Of an object or a list.
        var items: [Item] = []
    }

    struct Item {
        var key: String?
        /// Where it starts, with its key.
        var start: Int
        var value: Node
    }

    let text: [UInt8]
    let name: String
    private(set) var root = Node(kind: 0, place: 0..<0)

    /// No file, or nothing in it, is an empty object.
    init(_ data: Data?, name: String) throws {
        let given = [UInt8](data ?? Data())
        text = given.allSatisfy(Self.isSpace) ? [UInt8]("{}\n".utf8) : given
        self.name = name
        guard (try? JSONSerialization.jsonObject(with: Data(text))) != nil else { throw AgentHooks.Unreadable(why: "\(name) is not valid JSON") }
        var at = 0
        root = try value(&at)
        guard root.kind == UInt8(ascii: "{") else { throw unexpected }
    }

    private var unexpected: AgentHooks.Unreadable { .init(why: "The hooks in \(name) are not as expected") }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 10 || byte == 13 || byte == 9 }

    // MARK: Reading

    /// The text is known to be JSON. What is still not as expected (another encoding) is refused.
    private func value(_ at: inout Int) throws -> Node {
        skipSpace(&at)
        guard at < text.count else { throw unexpected }
        var node = Node(kind: text[at], place: at..<at)
        let start = at
        switch text[at] {
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            let close = text[at] + 2
            at += 1
            skipSpace(&at)
            while at < text.count, text[at] != close {
                var item = Item(key: nil, start: at, value: node)
                if node.kind == UInt8(ascii: "{") {
                    item.key = string(try value(&at))
                    skipSpace(&at)
                    guard item.key != nil, at < text.count, text[at] == UInt8(ascii: ":") else { throw unexpected }
                    at += 1
                }
                item.value = try value(&at)
                node.items.append(item)
                skipSpace(&at)
                if at < text.count, text[at] == UInt8(ascii: ",") { at += 1 }
                skipSpace(&at)
            }
            at += 1
        case UInt8(ascii: "\""):
            at += 1
            while at < text.count, text[at] != UInt8(ascii: "\"") { at += text[at] == UInt8(ascii: "\\") ? 2 : 1 }
            at += 1
        default:
            while at < text.count, !Self.isSpace(text[at]), !",:]}".utf8.contains(text[at]) { at += 1 }
        }
        guard at > start, at <= text.count else { throw unexpected }
        node.place = start..<at
        return node
    }

    private func skipSpace(_ at: inout Int) {
        while at < text.count, Self.isSpace(text[at]) { at += 1 }
    }

    /// The words of a string, or a number or a word as typed. Nil for an object or a list.
    func string(_ node: Node) -> String? {
        guard node.items.isEmpty, node.kind != UInt8(ascii: "{"), node.kind != UInt8(ascii: "[") else { return nil }
        let typed = text[node.place]
        guard node.kind == UInt8(ascii: "\"") else { return String(decoding: typed, as: UTF8.self) }
        guard typed.contains(UInt8(ascii: "\\")) else { return String(decoding: typed.dropFirst().dropLast(), as: UTF8.self) }
        return (try? JSONSerialization.jsonObject(with: Data(typed), options: .fragmentsAllowed)) as? String
    }

    func object(_ node: Node) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text[node.place]))) as? [String: Any] ?? [:]
    }

    func list(_ node: Node) throws -> [Item] {
        guard node.kind == UInt8(ascii: "[") else { throw unexpected }
        return node.items
    }

    /// An object that has the key twice is refused: agents do not agree on which one counts.
    func member(_ key: String, of node: Node) throws -> (index: Int, value: Node)? {
        guard node.kind == UInt8(ascii: "{") else { throw unexpected }
        let found = node.items.indices.filter { node.items[$0].key == key }
        guard found.count < 2 else { throw unexpected }
        return found.first.map { ($0, node.items[$0].value) }
    }

    // MARK: Changing

    static func quoted(_ words: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: words, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    func replacing(_ place: Range<Int>, with new: String) throws -> JSONText {
        try JSONText(Data(text[..<place.lowerBound] + Array(new.utf8) + text[place.upperBound...]), name: name)
    }

    /// Puts an item last in an object or a list, laid out as what is around it. The item comes with two spaces a level.
    func inserting(_ item: String, in box: Node) throws -> JSONText {
        let lines = item.split(separator: "\n").map { (depth: $0.prefix { $0 == " " }.count / 2, words: $0.drop { $0 == " " }) }
        func laidOut(_ pad: String?) -> String {
            guard let pad else { return lines.map { String($0.words) }.joined() }
            return lines.map { pad + String(repeating: unit, count: $0.depth) + $0.words }.joined(separator: newline)
        }
        if let last = box.items.last {
            let gap = spaceBefore(last.start)
            let item = laidOut(gap.contains(where: \.isNewline) ? indent(gap) : nil)
            return try replacing(last.value.place.upperBound..<last.value.place.upperBound,
                                 with: "," + (gap.contains(where: \.isNewline) ? upToIndent(gap) : gap) + item)
        }
        let inside = (box.place.lowerBound + 1)..<(box.place.upperBound - 1)
        // A file on one line stays on one line. One with nothing in it is laid out.
        guard box.place == root.place || text[root.place].contains(10) else { return try replacing(inside, with: laidOut(nil)) }
        let line = text[..<box.place.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? 0
        let pad = String(decoding: text[line...].prefix { $0 == 32 || $0 == 9 }, as: UTF8.self)
        return try replacing(inside, with: newline + laidOut(pad + unit) + newline + pad)
    }

    /// Takes out an entry by its path from the root: "hooks", the event, the group, its "hooks", the entry. A group, an event
    /// and a "hooks" with nothing else in them go too. `keepingPlaces`: a group with others after it stays, with no entry,
    /// since Codex knows each hook it trusts by its group's place.
    func removing(_ path: [Int], keepingPlaces: Bool) throws -> JSONText {
        var boxes = [root]
        for index in path.dropLast() { boxes.append(boxes[boxes.count - 1].items[index].value) }
        var depth = 4
        if boxes[4].items.count == 1, !keepingPlaces || path[2] == boxes[2].items.count - 1 {
            depth = 2
            while depth > 0, boxes[depth].items.count == 1 { depth -= 1 }
        }
        let box = boxes[depth], index = path[depth]
        if box.items.count == 1 { return try replacing((box.place.lowerBound + 1)..<(box.place.upperBound - 1), with: "") }
        if index > 0 { return try replacing(box.items[index - 1].value.place.upperBound..<box.items[index].value.place.upperBound, with: "") }
        return try replacing(box.items[0].start..<box.items[1].start, with: "")
    }

    private var newline: String { text.contains(13) ? "\r\n" : "\n" }

    /// What one more level adds at the start of a line.
    private var unit: String {
        let pad = root.items.first.map { indent(spaceBefore($0.start)) } ?? ""
        return pad.isEmpty ? "  " : pad
    }

    private func spaceBefore(_ place: Int) -> String {
        String(decoding: text[..<place].reversed().prefix(while: Self.isSpace).reversed(), as: UTF8.self)
    }

    private func indent(_ gap: String) -> String {
        gap.contains(where: \.isNewline) ? String(gap.reversed().prefix { !$0.isNewline }.reversed()) : ""
    }

    private func upToIndent(_ gap: String) -> String { String(gap.dropLast(indent(gap).count)) }
}
