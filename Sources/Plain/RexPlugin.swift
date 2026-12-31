import Foundation

/// Plain's plugin for Rex, `Resources/rex/init.lua`: puts it in this account's Rex settings and takes it out.
/// Plain > Add Plain to Rex, ⌘K and `Plain --add-to-rex` all come here. Off the main thread: it starts `rex`.
///
/// Rex has no plugin folder of its own: `init.lua` loads each plugin by a line. Rex drops every key of a
/// person whose `init.lua` it cannot read, so the new text is checked beside it before it takes its place.
enum RexPlugin {
    struct Answer {
        var done: Bool
        var title: String
        var words: String
    }

    private struct Stop: Error { var title: String; var words: String }

    /// The two lines Plain adds. With `pcall`, a plugin that is gone or broken costs the person nothing.
    static let comment = #"-- Plain: "Open in Plain..." in the palette, and shift+cmd+m. Plain --remove-from-rex takes these two lines out."#
    static let line = #"pcall(function() require("plugins.plain").setup() end)"#
    /// Plain's line, with the key the person may have chosen in it, and its comment.
    private static let added = try! NSRegularExpression(pattern: "(?md)^(?:" + NSRegularExpression.escapedPattern(for: comment) + #"\r?\n)?"#
        + #"pcall\(function\(\) require\("plugins\.plain"\)\.setup(?:\(\)|\(?[ \t]*\{[^{}\n]*\}[ \t]*\)?) end\)[ \t\r]*$"#)
    /// How the plugin's file starts: any other file at its place is not Plain's.
    private static let mark = "-- Plain in Rex:"

    /// The settings file, as Rex finds it. When it is a link, Rex looks for plugins beside the link.
    static var settings: URL {
        let environment = ProcessInfo.processInfo.environment
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        return URL(fileURLWithPath: value("REX_CONFIG") ?? (value("XDG_CONFIG_HOME") ?? NSHomeDirectory() + "/.config") + "/rex/init.lua")
    }
    private static var plugin: URL { settings.deletingLastPathComponent().appendingPathComponent("plugins/plain/init.lua") }

    static var isAdded: Bool { read(settings).map { range(in: $0) != nil } ?? false }

    /// `Plain --add-to-rex` and `Plain --remove-from-rex`.
    static func run(adding: Bool) -> Int32 {
        let answer = adding ? add() : remove()
        print("\(answer.title). \(answer.words)")
        return answer.done ? 0 : 1
    }

    static func add() -> Answer { attempt(adding) }
    static func remove() -> Answer { attempt(removing) }

    private static func attempt(_ change: () throws -> Answer) -> Answer {
        do { return try change() } catch let stop as Stop {
            return Answer(done: false, title: stop.title, words: stop.words)
        } catch {
            return Answer(done: false, title: "Nothing was changed", words: "Plain could not write in Rex's settings: \(error.localizedDescription)")
        }
    }

    // MARK: Adding

    private static func adding() throws -> Answer {
        try guardChecks()
        guard Rex.executable() != nil else {
            throw Stop(title: "Rex is not on this Mac", words: "Put Rex in your Applications folder, then add Plain again.")
        }
        // The first Rex whose palette can show a list.
        guard Rex.call(["version", "--json"]).json?["api_revision"] as? Int ?? 0 >= 17 else {
            throw Stop(title: "This Rex is too old for Plain", words: "Update Rex, then add Plain again. Nothing was changed.")
        }
        guard let app = Bundle.main.executablePath, !app.contains("/AppTranslocation/") else {
            throw Stop(title: "Plain is not installed yet", words: "Move Plain to your Applications folder, open it from there, then add it again.")
        }
        guard let shipped = Bundle.main.url(forResource: "init", withExtension: "lua", subdirectory: "rex"),
              let source = try? String(contentsOf: shipped, encoding: .utf8) else {
            throw Stop(title: "Plain is incomplete", words: "Its Rex plugin is missing. Download Plain again.")
        }
        let quoted = app.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let lua = Data(source.replacingOccurrences(of: "@PLAIN@", with: quoted).utf8)

        let before = read(settings)
        guard before != nil || !exists(settings) else {
            throw Stop(title: "Nothing was changed", words: "Plain cannot read \(shown(settings)).")
        }
        let old = read(plugin)
        guard old.map({ $0.hasPrefix(mark) }) ?? !exists(plugin) else {
            throw Stop(title: "Nothing was changed", words: "Another plugin is at \(shown(plugin)).")
        }
        let text = before ?? ""
        let there = range(in: text) != nil
        if there, old.map(bytes) == lua {
            return Answer(done: true, title: "Plain is already in Rex", words: "Press ⇧⌘M beside your agent, or choose Open in Plain… in Rex's palette (⇧⌘P).")
        }

        let folder = settings.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: plugin.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bare = try check(there ? without(text) : text, in: folder)
        if let error = bare.error {
            if old == nil { removePlugin() }
            throw Stop(title: "Nothing was changed", words: "Rex already finds an error in \(shown(settings)): \(error). Fix it, then add Plain again.")
        }
        try replace(plugin, with: lua)
        // Nothing at the end of the file but these lines, so that taking them out gives back the very bytes.
        let full = there ? text : text.isEmpty || text.utf16.last == 10 ? text + comment + "\n" + line + "\n" : text + "\n" + comment + "\n" + line
        do {
            let whole = try check(full, in: folder)
            guard whole.error == nil, whole.actions.contains("plain_open") else {
                throw Stop(title: "Nothing was changed", words: "Rex does not run what comes last in \(shown(settings)). "
                    + "A `return` near the end does that: take it out, then add Plain again.")
            }
            if !there {
                try keepCopy(before)
                // Not over what an editor saved meanwhile.
                guard read(settings) == before else { throw Stop(title: "Nothing was changed", words: "Your Rex settings changed meanwhile. Try again.") }
                try replace(settings, with: bytes(full))
            }
            let reloaded = reload()
            let open = "choose Open in Plain… in Rex's palette (⇧⌘P)"
            let how = whole.bindings > bare.bindings
                ? (full.contains(line) ? "Beside your agent, press ⇧⌘M, or \(open)." : "Beside your agent, press the key you chose, or \(open).")
                : "Beside your agent, \(open). ⇧⌘M is already yours in Rex, so Plain left it alone. "
                    + "To give Plain another key, end its line in \(shown(settings)) with: .setup{ key = \"alt+cmd+m\" } end)"
            return Answer(done: true, title: there ? "Plain's Rex plugin is up to date" : "Plain is in Rex", words: reloaded + how)
        } catch {
            if let old { try? replace(plugin, with: bytes(old)) } else { removePlugin() }
            throw error
        }
    }

    // MARK: Removing

    private static func removing() throws -> Answer {
        try guardChecks()
        let text = read(settings) ?? ""
        if range(in: text) != nil {
            let left = without(text)
            try keepCopy(text)
            // A file with nothing else in it is the one Plain made.
            if left.isEmpty, (try? FileManager.default.destinationOfSymbolicLink(atPath: settings.path)) == nil {
                try FileManager.default.removeItem(at: settings)
            } else {
                try replace(settings, with: bytes(left))
            }
        } else if text.contains("plugins.plain") {
            throw Stop(title: "Nothing was changed", words: "The line that loads Plain in \(shown(settings)) is not as Plain wrote it. Take it out, then try again.")
        } else if !exists(plugin) {
            return Answer(done: true, title: "Plain is not in Rex", words: "Nothing was changed.")
        }
        removePlugin()
        return Answer(done: true, title: "Plain is out of Rex", words: reload() + "Your other Rex settings are as they were.")
    }

    /// Its file, then its folders when nothing else is in them. A plugin folder that is a link: the link only.
    private static func removePlugin() {
        let folder = plugin.deletingLastPathComponent()
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) != nil {
            unlink(folder.path)
        } else if read(plugin)?.hasPrefix(mark) ?? true {
            unlink(plugin.path)
            rmdir(folder.path)
        }
        rmdir(folder.deletingLastPathComponent().path)
    }

    // MARK: Rex

    /// What Rex says of settings with this text: the first error, the actions, how many keys.
    private static func check(_ text: String, in folder: URL) throws -> (error: String?, actions: [String], bindings: Int) {
        // Beside the real one: that is where Rex looks for the plugins it loads.
        let draft = folder.appendingPathComponent(".plain-check-\(getpid()).lua")
        defer { unlink(draft.path) }
        try bytes(text).write(to: draft)
        let result = Rex.call(["config", "check", draft.path, "--json"])
        guard let report = result.json else {
            throw Stop(title: "Nothing was changed", words: "Rex could not check its settings: \(result.firstError ?? "no answer").")
        }
        let problems = report["diagnostics"] as? [[String: Any]] ?? []
        let error = problems.first { $0["severity"] as? String == "error" }?["message"] as? String
        return (result.status == 0 ? nil : (error ?? "unknown").replacingOccurrences(of: draft.lastPathComponent, with: settings.lastPathComponent),
                (report["actions"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }, report["bindings"] as? Int ?? 0)
    }

    /// A Rex that runs reads its settings again. One that does not run (4) reads them when it starts.
    private static func reload() -> String {
        [0, 4].contains(Rex.call(["config", "reload", "--json"]).status) ? "" : "Rex did not read its settings again: run `rex config reload`. "
    }

    // MARK: The files

    /// Byte for byte, whatever the encoding: one character per byte.
    private static func read(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .isoLatin1) }
    }

    private static func bytes(_ text: String) -> Data { text.data(using: .isoLatin1) ?? Data(text.utf8) }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func shown(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private static func range(in text: String) -> NSRange? {
        added.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))?.range
    }

    /// The text without Plain's lines: with the line break after them, or the one before when they end the file.
    private static func without(_ text: String) -> String {
        guard var range = range(in: text) else { return text }
        let string = text as NSString
        if NSMaxRange(range) < string.length { range.length += 1 } else if range.location > 0 { range = NSRange(location: range.location - 1, length: range.length + 1) }
        return string.replacingCharacters(in: range, with: "")
    }

    /// In one move, with the mode the file had. A link stays a link: the file it leads to is written.
    private static func replace(_ url: URL, with data: Data) throws {
        let path = SeenStore.path(of: url)
        var info = stat()
        let mode = stat(path, &info) == 0 ? info.st_mode & 0o7777 : 0o644
        let draft = path + ".plain-\(getpid())"
        defer { unlink(draft) }
        try data.write(to: URL(fileURLWithPath: draft))
        guard chmod(draft, mode) == 0, rename(draft, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// The settings as they were before Plain last wrote in them, in Plain's own folder.
    private static func keepCopy(_ text: String?) throws {
        guard let text else { return }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Plain").appendingPathComponent("Rex")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try bytes(text).write(to: folder.appendingPathComponent("init.lua before Plain's last change"), options: .atomic)
    }

    /// The checks run Plain Dev: it only writes settings, and only talks to a Rex, that are outside the real
    /// home folder and both named to it.
    private static func guardChecks() throws {
        guard Bundle.main.bundleIdentifier != "com.clementrog.plain" else { return }
        let environment = ProcessInfo.processInfo.environment
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir) + "/"
        let server = environment["REX_SERVER"] ?? "", file = environment["REX_CONFIG"] ?? ""
        guard server.hasPrefix("unix:///"), !server.hasPrefix("unix://" + home), file.hasPrefix("/"),
              !SeenStore.path(of: URL(fileURLWithPath: file)).hasPrefix(home), !file.hasPrefix(home) else {
            throw Stop(title: "Plain Dev leaves your Rex settings alone", words: "Name a test one with REX_CONFIG and REX_SERVER, or use Plain.")
        }
    }
}
