import Foundation
import SystemConfiguration

/// The iPhone's way to this Mac's files. Settings > iPhone turns it on and off. Off the main thread, on `queue`.
///
/// `plain-bridge` serves the files: a program of its own, so the iPhone goes on with Plain closed. It travels in the app.
/// Turned on, a copy of it runs as a LaunchAgent, in the place, under the name and with the token that
/// `scripts/install-bridge.sh` used before this tab: an iPhone paired then stays paired. It listens on this Mac only, on
/// 7493. Tailscale Serve passes port 7492 of the person's own network on to it.
enum PhoneBridge {
    struct State {
        var tailscale = Tailscale.off
        var isOn = false
        /// On, and why the iPhone gets nothing all the same.
        var trouble: String?
        /// What the iPhone scans: only while it would work.
        var code: String?
        var folders: [Folder] = []
        /// Off, and Tailscale still has Plain's line.
        var portIsLeft = false
    }

    struct Folder: Identifiable {
        /// As the list has it, the home folder written `~`.
        var name: String
        var isThere: Bool
        var id: String { name }
    }

    /// What a click did not do, or what is next. `page`: where the person goes on.
    struct Answer {
        var words: String
        var page: URL?
    }

    enum Tailscale: Equatable {
        case missing, signedOut, waiting, off
        case on(login: String, host: String)
    }

    static let queue = DispatchQueue(label: "Settings > iPhone", qos: .userInitiated)

    private static let agent = "com.clementrog.plain-bridge", port = "7492", target = "http://127.0.0.1:7493"
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var support: URL { home.appending(path: "Library/Application Support/PlainBridge") }
    private static var program: URL { support.appending(path: "plain-bridge") }
    private static var list: URL { support.appending(path: "folders.json") }
    private static var plist: URL { home.appending(path: "Library/LaunchAgents/\(agent).plist") }
    /// Turned off while Tailscale is off, this agent takes Plain's line out once it can. It is there as long as the line is.
    private static var closer: URL { home.appending(path: "Library/LaunchAgents/\(agent).off.plist") }
    private static var bundled: URL { Bundle.main.bundleURL.appending(path: "Contents/Helpers/plain-bridge") }

    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }

    // MARK: What it starts

    /// Set by the checks: answers for launchctl, Tailscale and the bridge. Plain Dev starts none of them without it.
    nonisolated(unsafe) static var standIn: ((Command) -> Result)?
    nonisolated(unsafe) static var tailscale: () -> String? = {
        ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Plain Dev never touches the bridge of the Mac it is on: the agent's name and the ports are the same in every home.
    static var refusal: String? {
        guard Bundle.main.bundleIdentifier != "com.clementrog.plain" else { return nil }
        return standIn != nil && home.path != String(cString: getpwuid(getuid()).pointee.pw_dir)
            ? nil : "Plain Dev leaves this Mac's iPhone connection alone. Use Plain for it."
    }

    private static func run(_ tool: String, _ arguments: [String], input: Data? = nil) -> Result {
        guard refusal == nil else { return Result(status: -1, output: "", error: "") }
        let command = Command(tool: tool, arguments: arguments, input: input)
        return standIn?(command) ?? command.run(timeout: 8)
    }

    private static func launchctl(_ arguments: String...) -> Result { run("/bin/launchctl", arguments) }

    private static func tailscale(_ arguments: String...) -> Result {
        guard let tool = tailscale() else { return Result(status: -1, output: "", error: "") }
        // Without it, the app's own program opens a window instead of answering.
        return run("/usr/bin/env", ["TAILSCALE_BE_CLI=1", tool] + arguments)
    }

    // MARK: Tailscale

    private static func readTailscale() -> Tailscale {
        guard tailscale() != nil else { return .missing }
        guard let status = tailscale("status", "--json").json else { return .off }
        switch status["BackendState"] as? String {
        case "NeedsLogin": return .signedOut
        case "NeedsMachineAuth": return .waiting
        case "Running": break
        default: return .off
        }
        guard let mac = status["Self"] as? [String: Any], let name = mac["DNSName"] as? String, let id = mac["UserID"] as? NSNumber,
              let login = (status["User"] as? [String: [String: Any]])?[id.stringValue]?["LoginName"] as? String, !name.isEmpty else { return .off }
        return .on(login: login, host: name.hasSuffix(".") ? String(name.dropLast()) : name)
    }

    /// What Tailscale passes on from the iPhone's port.
    private enum Passes { case nothing, plain, other, unknown }

    private static func passes(at host: String) -> Passes {
        let said = tailscale("serve", "status", "--json")
        guard said.status == 0 else { return .unknown }
        guard let all = said.json else { return said.output.trimmingCharacters(in: .whitespacesAndNewlines) == "null" ? .nothing : .unknown }
        let sites = (all["Web"] as? [String: [String: Any]] ?? [:]).filter { $0.key.hasSuffix(":\(port)") }
        func isPlain(_ site: [String: Any]) -> Bool {
            (site["Handlers"] as? [String: [String: Any]])?["/"]?["Proxy"] as? String == target
        }
        if sites["\(host):\(port)"].map(isPlain) == true { return .plain }
        // Plain's own line under the name this Mac had before is not another service.
        let isTaken = (all["TCP"] as? [String: Any])?[port] != nil && (sites.isEmpty || !sites.values.allSatisfy(isPlain))
        return isTaken ? .other : .nothing
    }

    /// Takes out Plain's line and no other: with the path, only that one goes. False when it may still be there: Tailscale
    /// keeps its lines while it is off, and lets no one change them.
    private static func closePort() -> Bool {
        let tailscale = readTailscale()
        guard case .on(_, let host) = tailscale else { return tailscale == .missing }
        if passes(at: host) == .plain { _ = self.tailscale("serve", "--https=\(port)", "--set-path=/", "off") }
        return [.nothing, .other].contains(passes(at: host))
    }

    // MARK: How it stands

    static func read() -> State {
        guard refusal == nil else { return State() }
        var state = State(tailscale: readTailscale(), isOn: isOn)
        guard state.isOn else {
            finishOff()
            state.portIsLeft = FileManager.default.fileExists(atPath: closer.path)
            return state
        }
        update()
        state.folders = folders().map { name in
            var isFolder: ObjCBool = false
            let path = name.hasPrefix("~") ? home.path + name.dropFirst() : name
            return Folder(name: name, isThere: FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue)
        }
        guard case .on(let login, let host) = state.tailscale else { return state }
        guard passes(at: host) == .plain else {
            state.trouble = "Tailscale does not pass your iPhone on to Plain. Turn this off and on again."
            return state
        }
        guard let token = token() else {
            state.trouble = "Plain cannot read this Mac's code. Turn this off and on again."
            return state
        }
        if !answers(login, host, token, within: 1) {
            // It reads who it answers to when it starts: this Mac may have another name or account in Tailscale since.
            _ = launchctl("kickstart", "-k", service)
            guard answers(login, host, token, within: 8) else {
                state.trouble = notRunning
                return state
            }
        }
        state.code = code(host: host, token: token)
        return state
    }

    static let portWords = "Your iPhone can no longer open files here. Tailscale still has Plain's port \(port), which now leads nowhere. "
        + "Plain takes it out within a minute of Tailscale being on."
    private static let notRunning = "Plain's helper does not answer. Look for it in System Settings > General > Login Items & Extensions, "
        + "then turn this off and on again."

    /// Whether the bridge answers the iPhone, asked as Tailscale asks it. The token goes on stdin: any program can read a command line.
    private static func answers(_ login: String, _ host: String, _ token: String, within seconds: TimeInterval) -> Bool {
        func quoted(_ words: String) -> String {
            "\"" + words.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let lines = ["Host: \(host)", "Tailscale-User-Login: \(login)", "Authorization: Bearer \(token)"].map { "header = " + quoted($0) }
            + ["url = \(quoted(target + "/v1/folders"))", "output = \"/dev/null\"", "write-out = \"%{http_code}\""]
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let said = run("/usr/bin/curl", ["--disable", "--silent", "--noproxy", "*", "--max-time", "3", "--config", "-"],
                           input: Data(lines.joined(separator: "\n").utf8))
            if said.output == "200" { return true }
            usleep(200_000)
        } while Date() < end
        return false
    }

    /// The bridge's own commands make the token, and keep it in a file only this account can read.
    private static func token(new: Bool = false) -> String? {
        let said = run(bundled.path, [new ? "--new-token" : "--token"])
        let token = said.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return said.status == 0 && !token.isEmpty ? token : nil
    }

    /// The one line the iPhone scans, or gets pasted.
    static func code(host: String, token: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? host
        return "plain://pair?" + [("v", "1"), ("name", name), ("host", host), ("port", port), ("token", token)]
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }

    // MARK: On and off

    static func turnOn() -> Answer? {
        // With any other, the tab says what is missing.
        guard refusal == nil, case .on(let login, let host) = readTailscale() else { return nil }
        let before = passes(at: host)
        if before == .other { return Answer(words: "Nothing was turned on. Tailscale already uses port \(port) on this Mac for something else.") }
        // What is there is not known: it may be another service's.
        if before == .unknown { return Answer(words: "Nothing was turned on. Plain could not read what Tailscale already shares from this Mac.") }
        guard let token = token() ?? token(new: true) else { return Answer(words: "Nothing was turned on. Plain could not make a code for this Mac.") }
        endCloser()
        if before != .plain {
            let said = tailscale("serve", "--bg", "--https=\(port)", target)
            guard passes(at: host) == .plain else {
                // Once per network, Tailscale wants a yes on its site. It gives the page, then waits for it.
                if let page = said.output.firstMatch(of: #/https://login\.tailscale\.com/\S+/#) {
                    return Answer(words: "Tailscale asks you once before a Mac can share with your other devices. "
                        + "Say yes on its page, then turn this on again.", page: URL(string: String(page.output)))
                }
                return Answer(words: "Nothing was turned on. Tailscale said: " + (said.firstError ?? "nothing Plain can read."))
            }
        }
        do {
            try copyProgram()
            try writeAgent()
        } catch {
            _ = turnOff()
            return Answer(words: "Nothing was turned on. \(error.localizedDescription)")
        }
        _ = stop()
        _ = launchctl("bootstrap", "gui/\(getuid())", plist.path)
        guard answers(login, host, token, within: 10) else {
            _ = turnOff()
            return Answer(words: "Nothing was turned on. " + notRunning)
        }
        return nil
    }

    static func turnOff() -> Answer? {
        guard refusal == nil else { return nil }
        try? FileManager.default.removeItem(at: plist)
        let isStopped = stop()
        try? FileManager.default.removeItem(at: program)
        if !closePort() {
            do { try startCloser() } catch {
                return Answer(words: "Tailscale still has Plain's port \(port). Turn Tailscale on, then turn this on and off again.")
            }
        }
        return isOn || !isStopped ? Answer(words: "Plain could not stop its helper. Restart this Mac, then look here again.") : nil
    }

    /// `Plain --close-port`, once a minute with Plain closed too. It listens to nothing, and ends with the line.
    private static func startCloser() throws {
        try write(["Label": agent + ".off", "ProgramArguments": [Bundle.main.executableURL?.path ?? "", "--close-port"],
                   "RunAtLoad": true, "StartInterval": 60, "AssociatedBundleIdentifiers": ["com.clementrog.plain"]], to: closer)
        _ = launchctl("bootstrap", "gui/\(getuid())", closer.path)
    }

    private static func endCloser() {
        guard FileManager.default.fileExists(atPath: closer.path) else { return }
        try? FileManager.default.removeItem(at: closer)
        // Last: this may be the agent itself.
        _ = launchctl("bootout", service + ".off")
    }

    static func finishOff() {
        guard refusal == nil, !isOn, FileManager.default.fileExists(atPath: closer.path), closePort() else { return }
        endCloser()
    }

    private static var service: String { "gui/\(getuid())/\(agent)" }

    /// Ends the agent, and waits: launchd takes a moment, and refuses the next one until then.
    private static func stop() -> Bool {
        _ = launchctl("bootout", service)
        for _ in 0..<50 {
            if launchctl("print", service).status != 0 { return true }
            usleep(200_000)
        }
        return false
    }

    /// The bridge of this Plain in place of an older one, when Plain starts and when the tab is read. The agent's file, the
    /// token and the folders stay.
    static func update() {
        guard refusal == nil, isOn, let new = try? Data(contentsOf: bundled), new != (try? Data(contentsOf: program)) else { return }
        do { try copyProgram() } catch { return }
        _ = launchctl("kickstart", "-k", service)
    }

    private static func copyProgram() throws {
        try makeSupport()
        let draft = support.appending(path: "plain-bridge.new")
        // Its bytes only: a copy of the file could keep the mark of a download, which macOS stops at.
        try Data(contentsOf: bundled).write(to: draft)
        guard chmod(draft.path, 0o700) == 0, rename(draft.path, program.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func makeSupport() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        guard chmod(support.path, 0o700) == 0 else { throw POSIXError(.EACCES) }
    }

    private static func writeAgent() throws {
        let log = support.appending(path: "bridge.log").path
        // The last one gives it Plain's name and icon in Login Items.
        try write(["Label": agent, "ProgramArguments": [program.path], "RunAtLoad": true, "KeepAlive": true,
                   "StandardOutPath": log, "StandardErrorPath": log, "AssociatedBundleIdentifiers": ["com.clementrog.plain"]], to: plist)
    }

    private static func write(_ agent: [String: Any], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: file, options: .atomic)
    }

    static func makeNewCode() -> Answer? {
        guard refusal == nil else { return nil }
        // The bridge reads the token for each request.
        return token(new: true) == nil ? Answer(words: "Plain could not make a new code. The one from before still works.")
            : Answer(words: "The old code no longer works. Scan this one on each iPhone.")
    }

    // MARK: The folders

    /// As the bridge reads them, for each request: none until one is added, and none when the list cannot be read.
    private struct Shared: Codable { var folders: [String] }

    private static func folders() -> [String] {
        (try? JSONDecoder().decode(Shared.self, from: Data(contentsOf: list)))?.folders ?? []
    }

    private static func write(_ folders: [String]) throws {
        try makeSupport()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(Shared(folders: folders)).write(to: list, options: .atomic)
    }

    static func add(_ folder: URL) -> Answer? {
        let path = folder.standardizedFileURL.path
        let name = path == home.path || path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
        return change { $0.contains(name) ? $0 : $0 + [name] }
    }

    static func remove(_ name: String) -> Answer? { change { $0.filter { $0 != name } } }

    private static func change(_ change: ([String]) -> [String]) -> Answer? {
        guard refusal == nil else { return nil }
        do { try write(change(folders())) } catch { return Answer(words: "The folders are as they were. \(error.localizedDescription)") }
        return nil
    }
}
