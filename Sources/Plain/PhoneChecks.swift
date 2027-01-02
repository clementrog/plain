import Foundation

/// A Mac with a home made for a check, and answers for launchctl, Tailscale and the bridge in place of its own. The token is
/// made by the real helper, in that home. Nothing listens, and nothing of this Mac is read or changed.
final class MadeUpBridge: @unchecked Sendable {
    static let host = "studio.example.ts.net", login = "someone@example.test"
    /// Something else this Mac serves, on another port.
    static let other: [String: Any] = ["TCP": ["443": ["HTTPS": true]],
                                       "Web": ["\(host):443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:3000"]]]]]
    let home: URL
    var hasTailscale = true
    /// As Tailscale names it. Nil: Tailscale does not run, and gives no answer.
    var backend: String? = "Running"
    var serves = other
    /// This network has not said yes yet.
    var wantsYes = false
    var hasAgent = false
    /// The agent that takes the line out, once the other is off.
    var hasCloser = false
    var agentAnswers = true
    /// launchd does not let go of it.
    var agentStays = false
    /// Tailscale says what it serves in a way Plain does not know.
    var isGarbled = false
    private(set) var commands: [Command] = []
    private let gate = NSLock(), realTailscale = PhoneBridge.tailscale
    /// Held: Tailscale gives no answer until it is let go.
    func hold() { gate.lock() }
    func letGo() { gate.unlock() }

    init(_ home: URL) {
        self.home = home
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("CFFIXED_USER_HOME", home.path, 1)
        PhoneBridge.tailscale = { [unowned self] in self.hasTailscale ? "/Tailscale" : nil }
        PhoneBridge.standIn = { [unowned self] in self.answer($0) }
    }

    func putBack() {
        PhoneBridge.standIn = nil
        PhoneBridge.tailscale = realTailscale
        unsetenv("CFFIXED_USER_HOME")
    }

    func file(_ name: String) -> URL { home.appending(path: name) }

    /// Three folders in the list, as if added before. None is made.
    func chooseFolders() {
        try? Data(#"{"folders":["~/projects","~/clients","~/.claude/plans"]}"#.utf8).write(to: support.appending(path: "folders.json"))
    }
    var support: URL { file("Library/Application Support/PlainBridge") }
    var plist: URL { file("Library/LaunchAgents/com.clementrog.plain-bridge.plist") }
    var token: String { ((try? String(contentsOf: support.appending(path: "phone-token"), encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines) }

    private func answer(_ command: Command) -> Result {
        commands.append(command)
        let (words, fine) = (command.arguments, Result(status: 0, output: "", error: ""))
        switch command.tool {
        case "/bin/launchctl" where words.contains { $0.contains(".off") }:
            hasCloser = words[0] == "bootstrap" && FileManager.default.fileExists(atPath: words[2])
            return fine
        case "/bin/launchctl":
            switch words[0] {
            case "bootstrap": hasAgent = FileManager.default.fileExists(atPath: words[2])
            case "bootout": hasAgent = agentStays
            default: break
            }
            return words[0] == "bootstrap" || hasAgent ? fine : Result(status: 113, output: "", error: "Could not find service")
        case "/usr/bin/env":
            return gate.withLock { tailscale(Array(words.dropFirst(2))) }
        case "/usr/bin/curl":
            let asked = String(decoding: command.input ?? Data(), as: UTF8.self)
            let isRight = ["Host: \(Self.host)", "Tailscale-User-Login: \(Self.login)", "Authorization: Bearer \(token)"].allSatisfy(asked.contains)
            return Result(status: 0, output: !hasAgent || !agentAnswers ? "000" : isRight ? "200" : "401", error: "")
        default:
            return command.run()
        }
    }

    private func tailscale(_ words: [String]) -> Result {
        func json(_ object: Any) -> Result {
            Result(status: 0, output: String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self), error: "")
        }
        guard let backend else { return Result(status: 1, output: "", error: "failed to connect to local Tailscale service; is Tailscale running?") }
        if words == ["status", "--json"] {
            return json(["BackendState": backend, "Self": ["DNSName": Self.host + ".", "UserID": 7], "User": ["7": ["LoginName": Self.login]]])
        }
        if words == ["serve", "status", "--json"], isGarbled { return Result(status: 0, output: "{ not json", error: "") }
        if words == ["serve", "status", "--json"] { return serves.isEmpty ? Result(status: 0, output: "null\n", error: "") : json(serves) }
        guard backend == "Running" else { return Result(status: 1, output: "", error: "Tailscale is stopped.") }
        var (ports, sites) = (serves["TCP"] as? [String: Any] ?? [:], serves["Web"] as? [String: Any] ?? [:])
        switch words {
        case ["serve", "--bg", "--https=7492", "http://127.0.0.1:7493"]:
            if wantsYes { return Result(status: 15, output: "\nServe is not enabled on your tailnet.\n\n         https://login.tailscale.com/f/serve?node=made-up\n\n", error: "") }
            ports["7492"] = ["HTTPS": true]
            sites["\(Self.host):7492"] = ["Handlers": ["/": ["Proxy": "http://127.0.0.1:7493"]]]
        case ["serve", "--https=7492", "--set-path=/", "off"]:
            ports["7492"] = nil
            sites["\(Self.host):7492"] = nil
        default: return Result(status: 1, output: "", error: "error: invalid argument format")
        }
        serves = ports.isEmpty ? [:] : ["TCP": ports, "Web": sites]
        return Result(status: 0, output: "Serve started and running in the background.\n", error: "")
    }

    var servesOnlyTheOther: Bool { NSDictionary(dictionary: serves).isEqual(to: Self.other) }
}

/// `Plain --check-phone`: turning the iPhone's way to this Mac's files on and off, with no window, in made-up homes.
enum PhoneChecks {
    private static var passed = 0
    private static var failures: [String] = []

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok {
            passed += 1
            print("PASS  \(name)")
        } else {
            failures.append(name)
            print("FAIL  \(name)  -- \(detail())")
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        let folder = FileCodec.resolve(FileManager.default.temporaryDirectory.appendingPathComponent("plain-phone-\(UUID().uuidString.prefix(8))"))
        func mac(_ name: String, _ work: (MadeUpBridge) -> Void) {
            let mac = MadeUpBridge(folder.appendingPathComponent(name))
            work(mac)
            check("\(name): the token is in no command line", mac.token.isEmpty || !mac.commands.contains { $0.arguments.contains { $0.contains(mac.token) } })
            mac.putBack()
        }
        check("Plain Dev does nothing in the real home", Bundle.main.bundleIdentifier != "com.clementrog.plain.dev"
              || PhoneBridge.refusal != nil && PhoneBridge.turnOn() == nil && PhoneBridge.read().code == nil)
        mac("on and off", onAndOff)
        mac("installed by the script", installedByScript)
        mac("folders", folders)
        mac("Tailscale", tailscale)
        mac("not possible", notPossible)
        try? FileManager.default.removeItem(at: folder)
        print("PHONE: \(passed) passed, \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    private static func mode(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?.intValue ?? 0 }
    private static let bundled = try? Data(contentsOf: Bundle.main.bundleURL.appending(path: "Contents/Helpers/plain-bridge"))

    private static func onAndOff(_ mac: MadeUpBridge) {
        var state = PhoneBridge.read()
        check("at first it is off, and nothing was made", !state.isOn && state.code == nil && state.folders.isEmpty
              && (try? FileManager.default.contentsOfDirectory(atPath: mac.home.path))?.isEmpty == true)
        let said = PhoneBridge.turnOn()
        state = PhoneBridge.read()
        check("turned on, with a code and no folder until one is added", said == nil && state.isOn && state.trouble == nil && state.code != nil
              && state.folders.isEmpty, "\(said?.words ?? "") \(state.trouble ?? "")")
        let parts = URLComponents(string: state.code ?? "")
        let values = Dictionary(uniqueKeysWithValues: (parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        check("the code says which Mac, where and the token", state.code?.hasPrefix("plain://pair?v=1&name=") == true && values.count == 5
              && values["host"] == MadeUpBridge.host && values["port"] == "7492" && values["token"] == mac.token && values["name"]?.isEmpty == false)
        let agent = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: mac.plist), format: nil)) as? [String: Any]
        let program = mac.support.appending(path: "plain-bridge")
        check("the agent starts with the Mac, and runs Plain's own copy of the helper",
              agent?["RunAtLoad"] as? Bool == true && agent?["KeepAlive"] as? Bool == true && (agent?["ProgramArguments"] as? [String])?.map { FileCodec.resolve(URL(fileURLWithPath: $0)).path } == [program.path]
                && bundled != nil && (try? Data(contentsOf: program)) == bundled && mode(program) == 0o700,
              "\(agent ?? [:]) \(program.path) \(mode(program))")
        check("the token is for this account only", mode(mac.support) == 0o700 && mode(mac.support.appending(path: "phone-token")) == 0o600)
        let sites = mac.serves["Web"] as? [String: Any]
        check("Tailscale passes it on, and the other service too", sites?.count == 2, "\(mac.serves)")

        let old = state.code
        check("a new code", PhoneBridge.makeNewCode() != nil && PhoneBridge.read().code != old && PhoneBridge.read().code?.hasSuffix(mac.token) == true)
        let new = PhoneBridge.read().code
        check("turned off", PhoneBridge.turnOff() == nil && !PhoneBridge.read().isOn)
        check("off: no agent, no helper, and Tailscale as it was before", !mac.hasAgent && !FileManager.default.fileExists(atPath: mac.plist.path)
              && !FileManager.default.fileExists(atPath: program.path) && mac.servesOnlyTheOther, "\(mac.serves)")
        check("on again with the same code", PhoneBridge.turnOn() == nil && PhoneBridge.read().code == new)
    }

    /// As an older Plain left a Mac: an older helper, its agent, a token, and the folders chosen there.
    private static func installedByScript(_ mac: MadeUpBridge) {
        let program = mac.support.appending(path: "plain-bridge"), token = String(repeating: "t", count: 43)
        let list = mac.support.appending(path: "folders.json"), chosen = Data(#"{"folders":["~/work","~/notes"]}"#.utf8)
        for folder in [mac.support, mac.plist.deletingLastPathComponent()] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try? Data("an older helper".utf8).write(to: program)
        try? Data((token + "\n").utf8).write(to: mac.support.appending(path: "phone-token"))
        chmod(mac.support.appending(path: "phone-token").path, 0o600)
        try? chosen.write(to: list)
        let agent = Data("<plist><dict><key>Label</key><string>com.clementrog.plain-bridge</string></dict></plist>".utf8)
        try? agent.write(to: mac.plist)
        mac.hasAgent = true
        mac.serves = ["TCP": ["7492": ["HTTPS": true]], "Web": ["\(MadeUpBridge.host):7492": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:7493"]]]]]

        func restarts() -> Int { mac.commands.filter { $0.arguments.first == "kickstart" }.count }
        PhoneBridge.update()
        check("Plain's start brings the new helper, once", (try? Data(contentsOf: program)) == bundled && restarts() == 1)
        let state = PhoneBridge.read()
        check("the tab shows On, with the same token and the same folders", state.isOn && state.trouble == nil && state.code?.hasSuffix("token=" + token) == true
              && state.folders.map(\.name) == ["~/work", "~/notes"] && (try? Data(contentsOf: list)) == chosen, "\(state.trouble ?? "")")
        check("the agent's file is as it was, and nothing is started twice", (try? Data(contentsOf: mac.plist)) == agent && restarts() == 1)
        check("Tailscale was asked to change nothing", !mac.commands.contains { $0.arguments.contains { $0.hasPrefix("--https") } })
    }

    private static func folders(_ mac: MadeUpBridge) {
        _ = PhoneBridge.turnOn()
        let list = mac.support.appending(path: "folders.json"), notes = mac.file("notes")
        try? FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        mac.chooseFolders()
        _ = PhoneBridge.add(notes)
        _ = PhoneBridge.add(notes)
        _ = PhoneBridge.add(URL(fileURLWithPath: "/Library", isDirectory: true))
        _ = PhoneBridge.remove("~/clients")
        var found = PhoneBridge.read().folders
        check("added once, at the end, and removed", found.map(\.name) == ["~/projects", "~/.claude/plans", "~/notes", "/Library"], "\(found.map(\.name))")
        check("a folder that is not there is said to be", found.map(\.isThere) == [false, false, true, true])
        let written = (try? JSONSerialization.jsonObject(with: Data(contentsOf: list))) as? [String: [String]]
        check("the bridge reads the same list", written == ["folders": found.map(\.name)])
        check("the helper was not started again for it", !mac.commands.contains { $0.arguments.first == "kickstart" })
        for name in found.map(\.name) { _ = PhoneBridge.remove(name) }
        check("all can go", PhoneBridge.read().folders.isEmpty && PhoneBridge.read().code != nil)
        try? Data("{ not a list".utf8).write(to: list)
        found = PhoneBridge.read().folders
        check("a list that cannot be read gives no folder", found.isEmpty)
        try? FileManager.default.removeItem(at: list)
        try? Data("an older helper".utf8).write(to: mac.support.appending(path: "plain-bridge"))
        PhoneBridge.update()
        let updated = PhoneBridge.read()
        _ = PhoneBridge.turnOff()
        _ = PhoneBridge.turnOn()
        check("a list that was lost stays empty, after an update and after off and on", updated.isOn && updated.folders.isEmpty
              && PhoneBridge.read().folders.isEmpty && !FileManager.default.fileExists(atPath: list.path))
    }

    private static func tailscale(_ mac: MadeUpBridge) {
        mac.hasTailscale = false
        check("not on this Mac", PhoneBridge.read().tailscale == .missing)
        mac.hasTailscale = true
        for (backend, state) in [("NeedsLogin", PhoneBridge.Tailscale.signedOut), ("NeedsMachineAuth", .waiting), ("Stopped", .off), (nil, .off)] {
            mac.backend = backend
            check("\(backend ?? "no answer"): said, and nothing turned on", PhoneBridge.read().tailscale == state && PhoneBridge.turnOn() == nil && !PhoneBridge.read().isOn)
        }
        check("without Tailscale nothing was made", (try? FileManager.default.contentsOfDirectory(atPath: mac.home.path))?.isEmpty == true)

        mac.backend = "Running"
        _ = PhoneBridge.turnOn()
        mac.backend = "Stopped"
        check("on, then Tailscale off: no code, still On", PhoneBridge.read().isOn && PhoneBridge.read().code == nil)
        let said = PhoneBridge.turnOff(), closer = mac.plist.deletingPathExtension().appendingPathExtension("off.plist")
        check("turned off without Tailscale: the helper is gone, and the port left is said", said == nil && !mac.hasAgent && !PhoneBridge.isOn
              && PhoneBridge.read().portIsLeft)
        let agent = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: closer), format: nil)) as? [String: Any]
        check("an agent sees to it, with Plain closed too", mac.hasCloser && agent?["StartInterval"] as? Int == 60
              && agent?["ProgramArguments"] as? [String] == [Bundle.main.executablePath ?? "", "--close-port"])
        PhoneBridge.finishOff()
        check("while Tailscale is off the port and the agent stay", !mac.servesOnlyTheOther && mac.hasCloser)
        mac.backend = "Running"
        PhoneBridge.finishOff()
        check("with it on, the port goes, then the agent", mac.servesOnlyTheOther && !mac.hasCloser && !FileManager.default.fileExists(atPath: closer.path)
              && !PhoneBridge.read().portIsLeft, "\(mac.serves)")
        _ = PhoneBridge.turnOn()
        mac.backend = "Stopped"
        _ = PhoneBridge.turnOff()
        mac.backend = "Running"
        _ = PhoneBridge.turnOn()
        check("turned on again before that: the agent is gone, and the code is back", !mac.hasCloser && PhoneBridge.read().code != nil)
        mac.serves = MadeUpBridge.other
        check("on, but Tailscale's line gone: said, and no code", PhoneBridge.read().trouble != nil && PhoneBridge.read().code == nil)
    }

    private static func notPossible(_ mac: MadeUpBridge) {
        let taken: [String: Any] = ["TCP": ["7492": ["HTTPS": true]], "Web": ["\(MadeUpBridge.host):7492": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:5000"]]]]]
        func nothing() -> Bool { !PhoneBridge.isOn && !mac.hasAgent && !FileManager.default.fileExists(atPath: mac.support.appending(path: "plain-bridge").path) }
        for serves in [taken, ["TCP": ["7492": ["TCPForward": "127.0.0.1:22"]]]] {
            mac.serves = serves
            check("another service on the port: refused, and left alone", PhoneBridge.turnOn() != nil && nothing()
                  && NSDictionary(dictionary: mac.serves).isEqual(to: serves))
        }
        mac.isGarbled = true
        check("what Tailscale serves cannot be read: refused, and nothing asked of it", PhoneBridge.turnOn() != nil && nothing()
              && !mac.commands.contains { $0.arguments.contains("--bg") || $0.arguments.contains("off") })
        mac.isGarbled = false
        mac.serves = [:]
        mac.wantsYes = true
        let said = PhoneBridge.turnOn()
        check("a network that has to say yes first: its page, and nothing on", said?.page?.absoluteString == "https://login.tailscale.com/f/serve?node=made-up" && nothing())
        mac.wantsYes = false
        check("after the yes, it turns on", PhoneBridge.turnOn() == nil && PhoneBridge.read().code != nil && PhoneBridge.turnOff() == nil && mac.serves.isEmpty)
        mac.agentAnswers = false
        let why = PhoneBridge.turnOn()
        check("a helper that does not start: said, and all of it taken back", why != nil && nothing() && mac.serves.isEmpty, "\(mac.serves)")
        mac.agentAnswers = true
        _ = PhoneBridge.turnOn()
        mac.agentStays = true
        check("a helper that does not stop: said, and Tailscale no longer leads to it", PhoneBridge.turnOff() != nil && mac.serves.isEmpty, "\(mac.serves)")
    }
}
